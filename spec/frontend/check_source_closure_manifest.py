#!/usr/bin/env python3
"""Offline falsifiers for the current frozen source-closure manifest consumer."""
from __future__ import annotations

import argparse
import copy
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import sys
import tempfile
from typing import Any


MAX_REPORT_BYTES = 16 * 1024


class HarnessFailure(Exception):
    pass


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _load_module(path: Path):
    if not path.is_file() or path.is_symlink():
        return None
    spec = importlib.util.spec_from_file_location("adamas_source_closure_manifest_under_test", path)
    if spec is None or spec.loader is None:
        return None
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    try:
        spec.loader.exec_module(module)
    except (ImportError, OSError, SyntaxError):
        sys.modules.pop(spec.name, None)
        return None
    return module


def _dump_document(document: dict[str, Any]) -> bytes:
    return json.dumps(
        document,
        ensure_ascii=False,
        sort_keys=True,
        separators=(",", ":"),
    ).encode("utf-8")


def _closure_sha256(document: dict[str, Any]) -> str:
    closure = {
        "root": document["scope"]["root"],
        "members": document["members"],
        "edges": document["edges"],
        "counts": document["counts"],
    }
    return sha256(_dump_document(closure))


def _repair_prior_comparison(document: dict[str, Any]) -> None:
    current = document["counts"]
    prior = document["comparison_to_prior_scratch"]["prior"]["reported_counts"]
    keys = ("external_edges", "external_names", "local_edges", "members", "source_bytes")
    document["comparison_to_prior_scratch"]["current_counts"] = dict(current)
    document["comparison_to_prior_scratch"]["count_deltas_current_minus_prior"] = {
        key: current[key] - prior[key] for key in keys
    }


def _expect_manifest_rejection(
    module: Any,
    name: str,
    raw: bytes,
    *,
    repo_root: Path,
    expected_closure_sha256: str | None = None,
    expected_head: str,
    expected_pin: tuple[str, str, str],
) -> None:
    if expected_closure_sha256 is None:
        try:
            document = json.loads(raw.decode("utf-8"))
            expected_closure_sha256 = _closure_sha256(document)
        except (UnicodeDecodeError, json.JSONDecodeError, KeyError, TypeError):
            expected_closure_sha256 = "0" * 64
    try:
        module.verify_manifest_bytes(
            raw,
            expected_manifest_sha256=sha256(raw),
            expected_closure_sha256=expected_closure_sha256,
            repo_root=repo_root,
            expected_head=expected_head,
            expected_pin=expected_pin,
        )
    except module.ManifestError:
        return
    raise HarnessFailure(f"falsifier was accepted: {name}")


def _run_contract(args: argparse.Namespace) -> dict[str, Any]:
    module_path = args.implementation_module or (
        Path(__file__).resolve().parents[2] / "tools/candidate/source_closure_manifest.py"
    )
    module = _load_module(module_path)
    if module is None:
        return {
            "assertions": [{
                "name": "loader_api_available",
                "status": "RED",
                "detail": "source_closure_manifest.py is absent or cannot be loaded",
            }],
            "status": "RED",
        }

    api = ["ManifestError", "load_verified_manifest", "verify_manifest_bytes", "read_regular_beneath"]
    missing = [name for name in api if not hasattr(module, name)]
    if missing:
        return {
            "assertions": [{
                "name": "loader_api_contract",
                "status": "RED",
                "detail": "missing required API: " + ",".join(missing),
            }],
            "status": "RED",
        }

    raw = args.manifest.read_bytes()
    if sha256(raw) != args.manifest_sha256:
        raise HarnessFailure("frozen manifest input hash differs from the preflight binding")
    repo_root = args.repo_root.resolve(strict=True)
    pin = (args.pin_version, args.pin_commit, args.pin_tree)
    expected = {
        "expected_manifest_sha256": args.manifest_sha256,
        "expected_closure_sha256": args.expected_closure_sha256,
        "expected_head": args.head,
        "expected_pin": pin,
    }
    assertions: list[dict[str, str]] = []

    def pass_assertion(name: str) -> None:
        assertions.append({"name": name, "status": "PASS"})

    verified = module.load_verified_manifest(args.manifest, repo_root, **expected)
    view = verified.verified_view()
    view_bytes = _dump_document(view)
    if len(view_bytes) > 128 * 1024:
        raise HarnessFailure("verified view exceeds the declared 128 KiB output cap")
    if verified.closure_sha256 != args.expected_closure_sha256:
        raise HarnessFailure("positive closure fingerprint differs from caller-bound value")
    if len(verified.members) != args.expected_members or len(verified.edges) != args.expected_edges:
        raise HarnessFailure("positive caller-bound member/edge denominator changed")
    if verified.members[0].path != "src/adamas_v2.cr":
        raise HarnessFailure("positive root is not the exact source aggregator")
    if [member.order for member in verified.members] != list(range(args.expected_members)):
        raise HarnessFailure("member first-seen order is not preserved")
    if [edge.walk_order for edge in verified.edges] != list(range(args.expected_edges)):
        raise HarnessFailure("global edge order is not preserved")
    pass_assertion("positive_frozen_roster_and_order")

    helper_suffix, helper_filename = module._HELPER_FILES[0]
    helper_module_name = module._HELPER_PREFIX + helper_suffix
    cached_helper = sys.modules.get(helper_module_name)
    original_facade_path = module.__file__
    if cached_helper is None or not getattr(cached_helper, "__file__", None):
        raise HarnessFailure("source-closure helper cache is not inspectable")
    if module._load_sibling_helper(helper_suffix, helper_filename) is not cached_helper:
        raise HarnessFailure("unchanged helper bytes did not reuse their exact cached module")
    pass_assertion("helper_cache_reuse_requires_exact_loaded_byte_digest")
    with tempfile.TemporaryDirectory(prefix="source-closure-helper-cache-", dir=args.test_tmp) as temp_name:
        helper_root = Path(temp_name)
        helper_path = helper_root / helper_filename
        helper_path.write_bytes(Path(cached_helper.__file__).read_bytes())
        module.__file__ = str(helper_root / "source_closure_manifest.py")
        sys.modules.pop(helper_module_name, None)
        try:
            first_helper = module._load_sibling_helper(helper_suffix, helper_filename)
            helper_path.write_bytes(helper_path.read_bytes() + b"\n# digest-change probe\n")
            try:
                module._load_sibling_helper(helper_suffix, helper_filename)
            except ImportError as exc:
                if "helper bytes changed during interpreter lifetime" not in str(exc):
                    raise HarnessFailure(f"helper drift failed for an unexpected reason: {exc}") from exc
            else:
                raise HarnessFailure("helper loader accepted changed sibling bytes under a live cache")
        finally:
            module.__file__ = original_facade_path
            sys.modules[helper_module_name] = cached_helper
    pass_assertion("helper_cache_drift_is_rejected_by_loaded_byte_digest")

    document = json.loads(raw.decode("utf-8"))

    mutated = copy.deepcopy(document)
    external_counts: dict[str, int] = {}
    for row in mutated["edges"]:
        if row["classification"] == "external":
            external_counts[row["literal"]] = external_counts.get(row["literal"], 0) + 1
    redundant_edge_index = next(
        index for index, row in enumerate(mutated["edges"])
        if row["classification"] == "external" and external_counts[row["literal"]] > 1
    )
    mutated["edges"].pop(redundant_edge_index)
    for index, row in enumerate(mutated["edges"]):
        row["walk_order"] = index
    mutated["counts"]["external_edges"] -= 1
    _repair_prior_comparison(mutated)
    _expect_manifest_rejection(
        module, "omitted_edge", _dump_document(mutated), repo_root=repo_root,
        expected_head=args.head, expected_pin=pin,
    )
    pass_assertion("metadata_repaired_omitted_redundant_edge_rejected_by_header_replay")

    def trust_supplied_rosters(**kwargs: Any):
        # Deliberately defective mutant: trust caller-supplied rows and derive
        # all returned observations from them, bypassing source/header replay.
        members = copy.deepcopy(kwargs["expected_members"])
        edges = copy.deepcopy(kwargs["expected_edges"])
        external_names = {
            row["literal"] for row in edges if row["classification"] == "external"
        }
        pinned_paths = {
            row["pinned_source"]["path"]
            for row in edges if row["classification"] == "external"
        }
        return (
            members,
            edges,
            sum(row["bytes"] for row in members),
            len(external_names),
            len(pinned_paths),
            external_names,
        )

    original_walk = module._source_walk
    module._source_walk = trust_supplied_rosters
    try:
        try:
            _expect_manifest_rejection(
                module,
                "metadata-repaired omission under trust-roster mutant",
                _dump_document(mutated),
                repo_root=repo_root,
                expected_head=args.head,
                expected_pin=pin,
            )
        except HarnessFailure as exc:
            if str(exc) != (
                "falsifier was accepted: metadata-repaired omission under trust-roster mutant"
            ):
                raise
        else:
            raise HarnessFailure("omission falsifier did not expose the trust-roster mutant")
    finally:
        module._source_walk = original_walk
    pass_assertion("metadata_repaired_omission_falsifier_detects_trust_roster_mutant")

    mutated = copy.deepcopy(document)
    owners = {row["owner"] for row in mutated["edges"]}
    leaf_index = next(
        index for index in range(len(mutated["members"]) - 1, 0, -1)
        if mutated["members"][index]["path"] not in owners
    )
    omitted_member = mutated["members"].pop(leaf_index)
    for index, row in enumerate(mutated["members"]):
        row["order"] = index
    mutated["counts"]["members"] -= 1
    mutated["counts"]["source_bytes"] -= omitted_member["bytes"]
    _repair_prior_comparison(mutated)
    _expect_manifest_rejection(
        module, "omitted_member", _dump_document(mutated), repo_root=repo_root,
        expected_head=args.head, expected_pin=pin,
    )
    pass_assertion("omitted_member_rejected")

    mutated = copy.deepcopy(document)
    mutated["edges"][0], mutated["edges"][1] = mutated["edges"][1], mutated["edges"][0]
    for index, row in enumerate(mutated["edges"]):
        row["walk_order"] = index
    _expect_manifest_rejection(
        module, "reordered_edges", _dump_document(mutated), repo_root=repo_root,
        expected_head=args.head, expected_pin=pin,
    )
    pass_assertion("reordered_edges_rejected")

    mutated = copy.deepcopy(document)
    mutated["members"][1], mutated["members"][2] = mutated["members"][2], mutated["members"][1]
    for index, row in enumerate(mutated["members"]):
        row["order"] = index
    _expect_manifest_rejection(
        module, "reordered_members", _dump_document(mutated), repo_root=repo_root,
        expected_head=args.head, expected_pin=pin,
    )
    pass_assertion("reordered_members_rejected")

    mutated = copy.deepcopy(document)
    mutated["edges"][0]["target"] = "src/foreign.cr"
    _expect_manifest_rejection(
        module, "foreign_target", _dump_document(mutated), repo_root=repo_root,
        expected_head=args.head, expected_pin=pin,
    )
    pass_assertion("foreign_target_rejected")

    mutated = copy.deepcopy(document)
    mutated["members"][1]["sha256"] = "0" * 64
    _expect_manifest_rejection(
        module, "source_hash_drift", _dump_document(mutated), repo_root=repo_root,
        expected_head=args.head, expected_pin=pin,
    )
    pass_assertion("source_hash_drift_rejected")

    mutated = copy.deepcopy(document)
    mutated["scanner"]["sha256"] = "0" * 64
    _expect_manifest_rejection(
        module, "scanner_hash_drift", _dump_document(mutated), repo_root=repo_root,
        expected_head=args.head, expected_pin=pin,
    )
    pass_assertion("scanner_hash_drift_rejected")

    mutated = copy.deepcopy(document)
    mutated["repository"]["head"] = "0" * 40
    _expect_manifest_rejection(
        module, "head_drift", _dump_document(mutated), repo_root=repo_root,
        expected_head=args.head, expected_pin=pin,
    )
    pass_assertion("head_drift_rejected")

    mutated = copy.deepcopy(document)
    mutated["pinned_crystal"]["commit"] = "0" * 40
    _expect_manifest_rejection(
        module, "pin_drift", _dump_document(mutated), repo_root=repo_root,
        expected_head=args.head, expected_pin=pin,
    )
    pass_assertion("pin_drift_rejected")

    mutated = copy.deepcopy(document)
    mutated["members"][1]["bytes"] = True
    _expect_manifest_rejection(
        module, "boolean_member_bytes", _dump_document(mutated), repo_root=repo_root,
        expected_head=args.head, expected_pin=pin,
    )
    pass_assertion("boolean_is_not_integer_rejected")

    mutated = copy.deepcopy(document)
    mutated["scope"]["limits"]["members"] = 129
    _expect_manifest_rejection(
        module, "member_limit_drift", _dump_document(mutated), repo_root=repo_root,
        expected_head=args.head, expected_pin=pin,
    )
    pass_assertion("source_limits_are_frozen")

    escape = copy.deepcopy(document)
    escape["members"][1]["path"] = "src/../../etc/passwd"
    _expect_manifest_rejection(
        module, "member_path_escape", _dump_document(escape), repo_root=repo_root,
        expected_head=args.head, expected_pin=pin,
    )
    pass_assertion("member_path_escape_rejected")

    duplicate_key = raw.replace(b'"claim":', b'"claim":"forged", "claim":', 1)
    _expect_manifest_rejection(
        module, "duplicate_json_key", duplicate_key, repo_root=repo_root,
        expected_head=args.head, expected_pin=pin,
    )
    pass_assertion("duplicate_json_key_rejected")

    unknown_field = copy.deepcopy(document)
    unknown_field["unreviewed_field"] = "ignored by a permissive decoder"
    _expect_manifest_rejection(
        module, "unknown_field", _dump_document(unknown_field), repo_root=repo_root,
        expected_head=args.head, expected_pin=pin,
    )
    pass_assertion("unknown_manifest_field_rejected")

    deep_json = copy.deepcopy(document)
    nested: Any = "leaf"
    for _ in range(40):
        nested = [nested]
    deep_json["cycles"] = nested
    _expect_manifest_rejection(
        module, "deep_json", _dump_document(deep_json), repo_root=repo_root,
        expected_head=args.head, expected_pin=pin,
    )
    pass_assertion("excessive_json_nesting_rejected")

    over_cap = copy.deepcopy(document)
    over_cap["members"][1]["bytes"] = 65 * 1024
    over_cap["counts"]["source_bytes"] += 65 * 1024 - document["members"][1]["bytes"]
    _repair_prior_comparison(over_cap)
    _expect_manifest_rejection(
        module, "source_member_over_cap", _dump_document(over_cap), repo_root=repo_root,
        expected_head=args.head, expected_pin=pin,
    )
    pass_assertion("per_source_byte_cap_rejected")

    aggregate_over_cap = copy.deepcopy(document)
    for row in aggregate_over_cap["members"]:
        row["bytes"] = 64 * 1024
    aggregate_over_cap["counts"]["source_bytes"] = sum(row["bytes"] for row in aggregate_over_cap["members"])
    _repair_prior_comparison(aggregate_over_cap)
    _expect_manifest_rejection(
        module, "source_total_over_cap", _dump_document(aggregate_over_cap), repo_root=repo_root,
        expected_head=args.head, expected_pin=pin,
    )
    pass_assertion("aggregate_source_byte_cap_rejected")

    too_large_manifest = raw + (b" " * (1024 * 1024 + 1 - len(raw)))
    _expect_manifest_rejection(
        module, "manifest_over_cap", too_large_manifest, repo_root=repo_root,
        expected_head=args.head, expected_pin=pin,
    )
    pass_assertion("manifest_read_cap_rejected")

    verified_view_original_root = view["root"]
    verified_view_original_member = view["members"][0]["path"]
    view["root"] = "mutated"
    view["members"][0]["path"] = "src/forged.cr"
    if verified.root != verified_view_original_root or verified.members[0].path != verified_view_original_member:
        raise HarnessFailure("caller mutation of verified_view changed immutable snapshot state")
    try:
        verified.members[0].path = "src/forged.cr"
    except (AttributeError, TypeError):
        pass
    else:
        raise HarnessFailure("verified member record allowed direct mutation")
    pass_assertion("verified_result_is_immutable_and_view_is_detached")

    with tempfile.TemporaryDirectory(prefix="source-closure-symlink-", dir=args.test_tmp) as temp_name:
        temp_root = Path(temp_name)
        (temp_root / "src").mkdir()
        external = temp_root / "outside.cr"
        external.write_bytes(b"outside\n")
        symlink = temp_root / "src" / "escape.cr"
        symlink.symlink_to(external)
        try:
            module.read_regular_beneath(temp_root, "src/escape.cr", 1024)
        except module.ManifestError:
            pass
        else:
            raise HarnessFailure("symlink member path was accepted")
        manifest_symlink = temp_root / "manifest.json"
        manifest_symlink.symlink_to(args.manifest)
        try:
            module.load_verified_manifest(
                manifest_symlink,
                repo_root,
                expected_manifest_sha256=args.manifest_sha256,
                expected_closure_sha256=args.expected_closure_sha256,
                expected_head=args.head,
                expected_pin=pin,
            )
        except module.ManifestError:
            pass
        else:
            raise HarnessFailure("symlink manifest path was accepted")
        fifo = temp_root / "src" / "blocked.cr"
        os.mkfifo(fifo, 0o600)
        try:
            module.read_regular_beneath(temp_root, "src/blocked.cr", 1024)
        except module.ManifestError:
            pass
        else:
            raise HarnessFailure("FIFO source was accepted or blocked before regular-file rejection")
    pass_assertion("symlink_manifest_and_fifo_members_rejected")

    return {
        "assertions": assertions,
        "closure_sha256": verified.closure_sha256,
        "manifest_sha256": args.manifest_sha256,
        "members": len(verified.members),
        "edges": len(verified.edges),
        "verified_view_bytes": len(view_bytes),
        "status": "PASS",
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--manifest-sha256", required=True)
    parser.add_argument("--expected-closure-sha256", required=True)
    parser.add_argument("--repo-root", type=Path, required=True)
    parser.add_argument("--head", required=True)
    parser.add_argument("--pin-version", required=True)
    parser.add_argument("--pin-commit", required=True)
    parser.add_argument("--pin-tree", required=True)
    parser.add_argument("--expected-members", type=int, required=True)
    parser.add_argument("--expected-edges", type=int, required=True)
    parser.add_argument(
        "--test-tmp", type=Path, required=True,
    )
    parser.add_argument("--implementation-module", type=Path, required=True)
    args = parser.parse_args()
    try:
        result = _run_contract(args)
    except Exception as exc:
        result = {
            "assertions": [{"name": "falsifier_suite", "status": "FAIL", "detail": f"{type(exc).__name__}: {exc}"}],
            "status": "FAIL",
        }
        exit_code = 1
    else:
        exit_code = 0 if result["status"] == "PASS" else 1
    encoded = json.dumps(result, sort_keys=True, separators=(",", ":")).encode("utf-8")
    if len(encoded) > MAX_REPORT_BYTES:
        print('{"status":"FAIL","reason":"report cap exceeded"}')
        return 1
    print(encoded.decode("utf-8"))
    return exit_code


if __name__ == "__main__":
    raise SystemExit(main())
