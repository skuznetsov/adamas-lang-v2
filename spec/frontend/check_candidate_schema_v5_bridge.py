#!/usr/bin/env python3
"""Compare one caller-bound v4/v5 member pair with its fixed Pin projection.

This is an artifact gate, not a capture runner.  The two schema routes are
selected here by fixed v4/v5 input roles; no artifact field selects its own
validator.  The small synthetic elsif control is guard-only evidence.
"""
from __future__ import annotations

import argparse
import copy
import hashlib
import json
import os
from pathlib import Path
import stat
import sys
import tempfile
import types
from typing import Any

V4_ID = "adamas-v2-candidate-syntax-graph/v4"
V5_ID = "adamas-v2-candidate-syntax-graph/v5"
SOURCE_PATH = "src/adamas_v2/semantic/nominal_index.cr"
SOURCE_BYTES = 1091
SOURCE_SHA256 = "1d270964860d45772a268a222b824770156f5bdc998ba59256b336e8ea94aea4"
PIN_RELATIVE = Path("spec/frontend/fixtures/parser_source_span_full_file/nominal_index.json")
PIN_BYTES = 108701
PIN_SHA256 = "6e23e20d94830bdd5f6f56759bf504b84098bd9757d79c29cc6e236a6ca423df"
PIN_NODES = 66
PIN_COMPILER_SHA256 = "a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6"
PIN_PROJECTION_SHA256 = "4430d993a43ece3c0d441f6ceec4279687f7ed6deaf581a53e243b835b899ebd"
ORACLE_MANIFEST_RELATIVE = Path("tools/oracle/oracle-manifest.json")
ORACLE_MANIFEST_BYTES = 1600
ORACLE_MANIFEST_SHA256 = "daa014fa2f20b10327444b59164c996cee8356267b86aa34572d8d58bf5e1701"
CANDIDATE_REFS = 81
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"
SELECTORS = {
    "profile": "source-span",
    "def_field_schema": DEF_SCHEMA,
    "ast_field_schema": AST_SCHEMA,
    "source_root_require_prefix_schema": "source-root-require-prefix-v1",
    "nominal_if_else_schema": "nominal-if-else-v1",
}
FIXTURE_FAMILY_RELATIVE = Path("spec/frontend/fixtures/parser_source_span_elsif_chain/single_else.json")
FIXTURE_FAMILY_SOURCE_RELATIVE = Path("spec/frontend/fixtures/parser_source_span_elsif_chain/single_else.cr")
FAMILY_GUARD = "source-authored If/elsif keyword has no unique candidate If node"
FAMILY_WIRE_GUARD = f"If/elsif transport is invalid: {FAMILY_GUARD}"
FAMILY_SOURCE_BYTES = 142
FAMILY_SOURCE_SHA256 = "1db8efad6337abf43fd57a66ef52b778bfc92be87b6eecca7ae6f55826401557"
FAMILY_CAPTURE_SHA256 = "91b17c19bb4e9721ee88d4317781f086108863ccae0e80a915e0fc5f823b23f2"
FAMILY_NODE_COUNT = 14
FAMILY_PIN_VERSION = "1.21.1"
FAMILY_PIN_COMMIT = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
FAMILY_PIN_TREE = "730a7bb495489de56f9d9681e2f6fbcf86d64794"


class CheckFailure(RuntimeError):
    """A bound input, selected route, or expected guard did not hold."""


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckFailure(message)


def sha256(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def read_regular(path: Path, cap: int, label: str) -> bytes:
    if not isinstance(path, Path) or not path.is_absolute() or Path(os.path.normpath(str(path))) != path:
        raise CheckFailure(f"{label} path must be canonical and absolute")
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    nonblocking = getattr(os, "O_NONBLOCK", 0)
    if not nofollow or not nonblocking:
        raise CheckFailure("platform lacks no-follow/nonblocking input reads")
    descriptor = -1
    try:
        descriptor = os.open(path, os.O_RDONLY | nofollow | nonblocking | getattr(os, "O_CLOEXEC", 0))
        before = os.fstat(descriptor)
        if not stat.S_ISREG(before.st_mode) or before.st_size < 0 or before.st_size > cap:
            raise CheckFailure(f"{label} is not a bounded regular file")
        chunks: list[bytes] = []
        total = 0
        while True:
            chunk = os.read(descriptor, min(65536, cap + 1 - total))
            if not chunk:
                break
            total += len(chunk)
            if total > cap:
                raise CheckFailure(f"{label} exceeded its byte cap while reading")
            chunks.append(chunk)
        after = os.fstat(descriptor)
        before_key = (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns, before.st_ctime_ns)
        after_key = (after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns, after.st_ctime_ns)
        if before_key != after_key or total != before.st_size:
            raise CheckFailure(f"{label} changed while being read")
        return b"".join(chunks)
    except CheckFailure:
        raise
    except OSError as exc:
        raise CheckFailure(f"cannot read {label}: {exc}") from exc
    finally:
        if descriptor >= 0:
            os.close(descriptor)


def load_module(path: Path, name: str, cap: int = 2 * 1024 * 1024) -> types.ModuleType:
    raw = read_regular(path, cap, f"module {path.name}")
    try:
        source = raw.decode("utf-8", "strict")
        code = compile(source, str(path), "exec", dont_inherit=True)
    except (UnicodeDecodeError, SyntaxError) as exc:
        raise CheckFailure(f"cannot load fixed module {path}: {exc}") from exc
    module = types.ModuleType(name)
    module.__file__ = str(path)
    module.__package__ = ""
    sys.modules[name] = module
    try:
        exec(code, module.__dict__)
    except BaseException:
        sys.modules.pop(name, None)
        raise
    return module


def load_routes(repo: Path) -> tuple[Any, Any, Any, dict[str, tuple[dict[str, Any], str]]]:
    route_module = load_module(
        repo / "tools/candidate/source_closure_candidate_schema_route.py",
        "_v5_bridge_schema_route",
    )
    wire = load_module(
        repo / "tools/candidate/source_closure_candidate_tree/wire.py",
        "_v5_bridge_wire",
    )
    schema_pairs: dict[str, tuple[dict[str, Any], str]] = {}
    for role, schema_id, schema_module_path in (
        ("v4", V4_ID, "tools/candidate/source_closure_candidate_schema.py"),
        ("v5", V5_ID, "tools/candidate/source_closure_candidate_schema_v5.py"),
    ):
        route = route_module.select_candidate_schema(schema_id)
        require(route.schema_id == schema_id, f"{role} route identity changed")
        schema_module = load_module(repo / schema_module_path, f"_v5_bridge_{role}_schema")
        schema, schema_sha256 = route_module.load_verified_schema_binding(
            repo,
            candidate_schema_id=schema_id,
            schema_path=repo / route.map_path,
            schema_module=schema_module,
        )
        require(schema.get("schema_id") == schema_id, f"{role} loader returned the wrong schema identity")
        schema_pairs[role] = (schema, schema_sha256)
    return route_module, wire, load_module(
        repo / "tools/candidate/source_closure_manifest.py",
        "_v5_bridge_source_manifest",
    ), schema_pairs


def expected_pin(args: argparse.Namespace) -> dict[str, str]:
    pin = {"version": args.pin_version, "commit": args.pin_commit, "tree": args.pin_tree}
    if any(type(value) is not str or not value for value in pin.values()):
        raise CheckFailure("Pin identity arguments must be non-empty exact text")
    return pin


def checked_view(
    role: str,
    path: Path,
    expected_sha256: str,
    schema_id: str,
    schema: dict[str, Any],
    schema_sha256: str,
    wire: Any,
    manifest_view: dict[str, Any],
    *,
    manifest_sha256: str,
    closure_sha256: str,
    head: str,
    pin: dict[str, str],
) -> tuple[bytes, dict[str, Any]]:
    raw = read_regular(path, wire.MAX_VIEW_BYTES, f"{role} verified view")
    require(sha256(raw) == expected_sha256, f"{role} verified-view digest differs from its caller binding")
    wrapper = wire.validate_verified_view(
        raw,
        expected_sha256=expected_sha256,
        expected_manifest_sha256=manifest_sha256,
        expected_closure_sha256=closure_sha256,
        expected_head=head,
        expected_pin=pin,
        expected_schema_sha256=schema_sha256,
        candidate_schema_id=schema_id,
    )
    require(wrapper["view"] == manifest_view, f"{role} view roster/edges differ from the independently verified manifest")
    require(wrapper["schema_sha256"] == schema_sha256, f"{role} view is not bound to its source-verified schema map")
    return raw, wrapper


def capture_binding(wrapper: dict[str, Any], schema_id: str) -> dict[str, Any]:
    keys = ("manifest_sha256", "closure_sha256", "head", "pin", "schema_sha256")
    capture = {key: wrapper[key] for key in keys}
    if schema_id == V5_ID:
        capture["candidate_schema_id"] = V5_ID
        capture["candidate_schema_version"] = 5
    return capture


def checked_artifact(
    role: str,
    path: Path,
    expected_sha256: str,
    schema_id: str,
    schema: dict[str, Any],
    wrapper: dict[str, Any],
    wire: Any,
    repo: Path,
) -> tuple[bytes, bytes, dict[str, Any], Any]:
    raw = read_regular(path, wire.MAX_ARTIFACT_BYTES_EACH, f"{role} member artifact")
    require(sha256(raw) == expected_sha256, f"{role} artifact digest differs from its caller binding")
    roster_rows = [row for row in wrapper["view"]["members"] if row["path"] == SOURCE_PATH]
    require(len(roster_rows) == 1, f"{role} verified view does not contain exactly one nominal_index member")
    member = roster_rows[0]
    require(
        member == {"order": member["order"], "path": SOURCE_PATH, "bytes": SOURCE_BYTES, "sha256": SOURCE_SHA256},
        f"{role} nominal_index member differs from its fixed source binding",
    )
    source = wire._read_source_beneath(repo, SOURCE_PATH, wire.MAX_SOURCE_BYTES_EACH)
    require(len(source) == SOURCE_BYTES and sha256(source) == SOURCE_SHA256, "live nominal_index source bytes changed")
    document = wire.validate_artifact_bytes(
        raw,
        expected_sha256=expected_sha256,
        expected_member=member,
        capture=capture_binding(wrapper, schema_id),
        schema=schema,
        source_bytes=source,
        candidate_schema_id=schema_id,
    )
    require(document["parse"] == {"status": "Complete", "issue": None}, f"{role} parse did not complete")
    require(document["projection"] == {"status": "Complete", "issue": None}, f"{role} projection did not complete")
    graph_module = load_module(
        repo / "tools/candidate/source_closure_ast_comparison/candidate_graph.py",
        f"_v5_bridge_{role}_candidate_graph",
    )
    graph = graph_module.build_candidate_graph(document, schema)
    require(len(graph.by_slot) == CANDIDATE_REFS, f"{role} candidate graph does not contain 81 refs")
    require(graph.root.slot == CANDIDATE_REFS - 1, f"{role} candidate graph root is not its final dense slot")
    return raw, source, document, graph


def span_pair(value: Any, label: str) -> list[int]:
    require(
        type(value) is dict
        and set(value) == {"revision_ref", "start_byte", "end_byte"}
        and value["revision_ref"] == "r0"
        and type(value["start_byte"]) is int
        and type(value["end_byte"]) is int,
        f"{label} has an unsupported source-span representation",
    )
    return [value["start_byte"], value["end_byte"]]


def adapt_candidate(document: dict[str, Any]) -> dict[str, Any]:
    """Convert only validated flat candidate nodes; never consult Pin AST data."""
    tree = document["tree"]
    nodes = tree["nodes"]
    visited: set[int] = set()

    def convert(slot: int) -> dict[str, Any]:
        require(type(slot) is int and 0 <= slot < len(nodes), "candidate edge has a dangling slot")
        require(slot not in visited, "candidate graph is cyclic or shared during conversion")
        visited.add(slot)
        row = nodes[slot]
        for field in ("visibility", "integer_literal", "header_span"):
            require(row[field] is None, f"candidate-only adapter does not admit {field} on this fixed member")
        require(row["block_parameters"] == [], "candidate-only adapter does not admit block parameters on this fixed member")
        legacy: dict[str, Any] = {
            "ref": slot,
            "kind": row["kind"],
            "span": span_pair(row["span"], f"candidate node {slot}.span"),
            "path_is_absolute": row["path_is_absolute"],
            "is_struct": row["is_struct"],
            "is_abstract": row["is_abstract"],
            "children": [],
        }
        for field in ("name", "value", "call_form"):
            if row[field] is not None:
                legacy[field] = row[field]
        for field in ("name_span", "end_span"):
            if row[field] is not None:
                legacy[field] = span_pair(row[field], f"candidate node {slot}.{field}")
        legacy["children"] = [
            convert(child["slot"])
            for child in row["children"]
        ]
        return legacy

    root = convert(tree["root"]["slot"])
    require(visited == set(range(len(nodes))), "candidate-only adapter found unreachable graph rows")
    return {
        "schema": 1,
        "candidate": "AdamasV2",
        "cases": [{
            "name": "source-span",
            "status": "Complete",
            "tree": {
                "source_sha256": document["member"]["sha256"],
                "node_count": len(nodes),
                "root": root,
            },
        }],
    }


def compare_pin(
    normalizer: Any,
    candidate: dict[str, Any],
    fixture_path: Path,
    selectors: dict[str, str],
) -> dict[str, Any]:
    with tempfile.TemporaryDirectory(prefix="adamas-v5-bridge-candidate-", dir="/private/tmp") as temporary:
        candidate_path = Path(temporary) / "candidate-legacy-envelope.json"
        encoded = (json.dumps(candidate, sort_keys=True, separators=(",", ":"), ensure_ascii=False) + "\n").encode("utf-8")
        with candidate_path.open("xb") as stream:
            stream.write(encoded)
        result = normalizer.compare_files(candidate_path, fixture_path, **selectors)
    require(result.get("candidate_refs_seen") == CANDIDATE_REFS, "normalizer did not account for all 81 candidate refs")
    require(result.get("candidate_ref_ids") == list(range(CANDIDATE_REFS)), "normalizer candidate refs are not exactly dense 0..80")
    require(result.get("projected_node_count") == PIN_NODES, "normalizer did not project the full 66-node Pin AST")
    return {
        "candidate_refs_seen": result["candidate_refs_seen"],
        "candidate_ref_ids": result["candidate_ref_ids"],
        "projected_node_count": result["projected_node_count"],
    }


def expect_unknown_kind(wire: Any, schema: dict[str, Any], schema_id: str,
                        document: dict[str, Any], source: bytes) -> str:
    mutant = copy.deepcopy(document)
    mutant["tree"]["nodes"][0]["kind"] = "UnknownBridgeControlKind"
    raw = wire.canonical_json(mutant)
    try:
        wire.validate_artifact_bytes(
            raw,
            expected_sha256=wire.sha256(raw),
            expected_member=mutant["member"],
            capture=mutant["capture"],
            schema=schema,
            source_bytes=source,
            candidate_schema_id=schema_id,
        )
    except wire.CandidateWireError as exc:
        require("unknown SyntaxNodeKind" in str(exc), f"unknown-kind control hit the wrong wire guard: {exc}")
        return str(exc)
    raise CheckFailure("unknown SyntaxNodeKind control was accepted")


def expect_cross_route_artifact(
    wire: Any,
    raw: bytes,
    expected_member: dict[str, Any],
    capture: dict[str, Any],
    schema: dict[str, Any],
    source: bytes,
    selected_schema_id: str,
) -> str:
    try:
        wire.validate_artifact_bytes(
            raw,
            expected_sha256=sha256(raw),
            expected_member=expected_member,
            capture=capture,
            schema=schema,
            source_bytes=source,
            candidate_schema_id=selected_schema_id,
        )
    except wire.CandidateWireError as exc:
        text = str(exc)
        require(
            text == "candidate wire identity is unsupported",
            f"cross-route artifact hit the wrong wire guard: {text}",
        )
        return text
    raise CheckFailure(f"artifact crossed into explicitly selected {selected_schema_id} route")


def expect_cross_selector(normalizer: Any, candidate: dict[str, Any], fixture: Path) -> str:
    selectors: dict[str, Any] = dict(SELECTORS)
    selectors["elsif_chain_schema"] = "if-elsif-chain-v1"
    with tempfile.TemporaryDirectory(prefix="adamas-v5-bridge-selector-", dir="/private/tmp") as temporary:
        candidate_path = Path(temporary) / "candidate.json"
        candidate_path.write_text(json.dumps(candidate, sort_keys=True, separators=(",", ":")), encoding="utf-8")
        try:
            normalizer.compare_files(candidate_path, fixture, **selectors)
        except normalizer.ProjectionError as exc:
            text = str(exc)
            require(
                "if-elsif-chain-v1 refuses unrelated projection selectors" in text
                and "nominal_if_else_schema" in text,
                f"cross-selector control hit the wrong public projection guard: {text}",
            )
            return text
    raise CheckFailure("incompatible elsif/nominal selectors were accepted")


def make_guard_only_document(
    schema_id: str,
    schema_sha256: str,
    source: bytes,
    manifest_sha256: str,
    closure_sha256: str,
    head: str,
    pin: dict[str, str],
) -> tuple[dict[str, Any], dict[str, Any]]:
    """Construct only an unauthenticated envelope for the public wire refusal."""
    member = {
        "order": 0,
        "path": "src/guard_only/elsif_counterfeit.cr",
        "bytes": len(source),
        "sha256": sha256(source),
    }
    capture: dict[str, Any] = {
        "manifest_sha256": manifest_sha256,
        "closure_sha256": closure_sha256,
        "head": head,
        "pin": dict(pin),
        "schema_sha256": schema_sha256,
    }
    if schema_id == V5_ID:
        capture["candidate_schema_id"] = V5_ID
        capture["candidate_schema_version"] = 5
    document = {
        "schema": schema_id,
        "candidate": "AdamasV2",
        "capture": capture,
        "member": member,
        "source_unit": {
            "workspace_id": "adamas-v2-source-closure",
            "uri": f"source-closure://{manifest_sha256}/{member['path']}",
            "resolution_root_id": f"closure:{closure_sha256}",
        },
        "parse": {"status": "Complete", "issue": None},
        "projection": {"status": "Complete", "issue": None},
        "tree": {
            "revision_ref": "r0",
            "arena_ref": "a0",
            "root": {"arena_ref": "a0", "slot": 0},
            "allocated_node_count": 1,
            "nodes": [{
                "ref": {"arena_ref": "a0", "slot": 0},
                "kind": "Nop",
                "span": {"revision_ref": "r0", "start_byte": 0, "end_byte": 0},
                "name": None,
                "value": None,
                "call_form": None,
                "name_span": None,
                "path_is_absolute": False,
                "is_struct": False,
                "is_abstract": False,
                "visibility": None,
                "end_span": None,
                "integer_literal": None,
                "header_span": None,
                "children": [],
                "block_parameters": [],
            }],
        },
    }
    return document, capture


def make_family_guard_only_legacy_candidate() -> dict[str, Any]:
    """Build a test-only, source-inconsistent Nop comparator input from no wire document."""
    return {
        "schema": 1,
        "candidate": "AdamasV2",
        "ast_field_schema": "call-block-params-v1",
        "cases": [{
            "name": "source-span",
            "status": "Complete",
            "tree": {
                "source_sha256": FAMILY_SOURCE_SHA256,
                "node_count": 1,
                "root": {
                    "ref": 0,
                    "kind": "Nop",
                    "span": [0, 0],
                    "path_is_absolute": False,
                    "is_struct": False,
                    "is_abstract": False,
                    "children": [],
                },
            },
        }],
    }


def expect_family_guard(
    normalizer: Any,
    wire: Any,
    schema: dict[str, Any],
    schema_id: str,
    schema_sha256: str,
    family_source: bytes,
    family_pin_fixture: dict[str, Any],
    manifest_sha256: str,
    closure_sha256: str,
    head: str,
    pin: dict[str, str],
) -> dict[str, dict[str, str]]:
    document, capture = make_guard_only_document(
        schema_id, schema_sha256, family_source,
        manifest_sha256, closure_sha256, head, pin,
    )
    raw = wire.canonical_json(document)
    try:
        wire.validate_artifact_bytes(
            raw,
            expected_sha256=wire.sha256(raw),
            expected_member=document["member"],
            capture=capture,
            schema=schema,
            source_bytes=family_source,
            candidate_schema_id=schema_id,
        )
    except wire.CandidateWireError as exc:
        wire_text = str(exc)
        require(
            wire_text == FAMILY_WIRE_GUARD,
            f"wire counterfeit hit the wrong guard: {wire_text}",
        )
    else:
        raise CheckFailure("source-counterfeit envelope passed public wire validation")

    candidate = make_family_guard_only_legacy_candidate()
    with tempfile.TemporaryDirectory(prefix="adamas-v5-bridge-family-guard-", dir="/private/tmp") as temporary:
        candidate_path = Path(temporary) / "candidate.json"
        candidate_path.write_text(json.dumps(candidate, sort_keys=True, separators=(",", ":")), encoding="utf-8")
        fixture_path = Path(temporary) / "family-pin-adapter.json"
        fixture_path.write_text(
            json.dumps(family_pin_fixture, sort_keys=True, separators=(",", ":")),
            encoding="utf-8",
        )
        try:
            normalizer.compare_files(
                candidate_path,
                fixture_path,
                profile="source-span",
                def_field_schema=DEF_SCHEMA,
                ast_field_schema=AST_SCHEMA,
                elsif_chain_schema="if-elsif-chain-v1",
                block_parameter_schema="call-block-params-v1",
                block_ast_schema="source-span-full-ast-block-v1",
                unary_not_schema="unary-not-v1",
            )
        except normalizer.ProjectionError as exc:
            comparator_text = str(exc)
            require(
                comparator_text == FAMILY_GUARD,
                f"legacy comparator counterfeit hit the wrong guard: {comparator_text}",
            )
        else:
            raise CheckFailure("source-family Nop comparator counterfeit was accepted")

    return {
        "wire_validation": {"status": "REJECTED", "error": wire_text},
        "legacy_comparison": {"status": "REJECTED", "error": comparator_text},
    }

def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo-root", type=Path, required=True)
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--manifest-sha256", required=True)
    parser.add_argument("--closure-sha256", required=True)
    parser.add_argument("--head", required=True)
    parser.add_argument("--pin-version", required=True)
    parser.add_argument("--pin-commit", required=True)
    parser.add_argument("--pin-tree", required=True)
    parser.add_argument("--v4-view", type=Path, required=True)
    parser.add_argument("--v4-view-sha256", required=True)
    parser.add_argument("--v4-artifact", type=Path, required=True)
    parser.add_argument("--v4-artifact-sha256", required=True)
    parser.add_argument("--v5-view", type=Path, required=True)
    parser.add_argument("--v5-view-sha256", required=True)
    parser.add_argument("--v5-artifact", type=Path, required=True)
    parser.add_argument("--v5-artifact-sha256", required=True)
    return parser.parse_args()


def run(args: argparse.Namespace) -> dict[str, Any]:
    sys.dont_write_bytecode = True
    repo = args.repo_root.resolve(strict=True)
    require(repo == args.repo_root and repo.is_dir(), "repository root must be canonical and absolute")
    for name in ("manifest_sha256", "closure_sha256", "v4_view_sha256", "v4_artifact_sha256", "v5_view_sha256", "v5_artifact_sha256"):
        value = getattr(args, name)
        require(type(value) is str and len(value) == 64 and all(ch in "0123456789abcdef" for ch in value), f"--{name.replace('_', '-')} must be lowercase SHA-256")
    require(type(args.head) is str and len(args.head) == 40 and all(ch in "0123456789abcdef" for ch in args.head), "--head must be a lowercase 40-hex commit")
    pin = expected_pin(args)
    pin_raw = read_regular(args.manifest, 1024 * 1024, "source closure manifest")
    require(sha256(pin_raw) == args.manifest_sha256, "manifest bytes differ from the explicit digest")

    _route_module, wire, manifest_module, schemas = load_routes(repo)
    verified_manifest = manifest_module.load_verified_manifest(
        args.manifest,
        repo,
        expected_manifest_sha256=args.manifest_sha256,
        expected_closure_sha256=args.closure_sha256,
        expected_head=args.head,
        expected_pin=(pin["version"], pin["commit"], pin["tree"]),
    )
    manifest_view = verified_manifest.verified_view()
    fixture_path = repo / PIN_RELATIVE
    fixture_raw = read_regular(fixture_path, 2 * 1024 * 1024, "retained nominal_index Pin fixture")
    require(len(fixture_raw) == PIN_BYTES and sha256(fixture_raw) == PIN_SHA256, "retained Pin fixture bytes or digest changed")
    fixture = json.loads(fixture_raw.decode("utf-8", "strict"))
    require(fixture.get("schema") == 1 and fixture.get("profile") == "source-span", "Pin fixture is not the retained raw source-span document")
    fixture_source = fixture.get("source")
    require(type(fixture_source) is str, "Pin fixture source is not exact UTF-8 text")
    fixture_source_bytes = fixture_source.encode("utf-8", "strict")
    require(
        len(fixture_source_bytes) == SOURCE_BYTES and sha256(fixture_source_bytes) == SOURCE_SHA256,
        "Pin fixture source binding differs from nominal_index",
    )
    require(fixture.get("source_sha256") == SOURCE_SHA256, "Pin fixture source digest differs from nominal_index")
    source = wire._read_source_beneath(repo, SOURCE_PATH, wire.MAX_SOURCE_BYTES_EACH)
    require(len(source) == SOURCE_BYTES and sha256(source) == SOURCE_SHA256, "live nominal_index source bytes changed")
    require(fixture_source_bytes == source, "Pin fixture source differs from the live source bytes")

    oracle_manifest_path = repo / ORACLE_MANIFEST_RELATIVE
    oracle_manifest_raw = read_regular(oracle_manifest_path, 64 * 1024, "frozen Pin oracle manifest")
    require(
        len(oracle_manifest_raw) == ORACLE_MANIFEST_BYTES and sha256(oracle_manifest_raw) == ORACLE_MANIFEST_SHA256,
        "frozen Pin oracle manifest bytes or digest changed",
    )
    oracle_manifest = json.loads(oracle_manifest_raw.decode("utf-8", "strict"))
    require(type(oracle_manifest) is dict and oracle_manifest.get("schema") == 1, "frozen Pin oracle manifest schema changed")
    oracle = oracle_manifest.get("oracle")
    require(
        type(oracle) is dict and {key: oracle.get(key) for key in ("version", "commit", "tree")} == pin,
        "frozen oracle manifest identity differs from the explicit Pin binding",
    )

    pin_row = fixture.get("pin")
    require(type(pin_row) is dict, "Pin fixture metadata is not an object")
    require(pin_row.get("commit") == pin["commit"], "Pin fixture commit differs from the explicit Pin binding")
    require(
        pin_row.get("compiler_sha256") == PIN_COMPILER_SHA256
        and pin_row.get("node_count") == PIN_NODES
        and pin_row.get("parse_mode") == "Normal"
        and pin_row.get("projection_sha256") == PIN_PROJECTION_SHA256,
        "Pin fixture compiler, parse mode, node count, or projection identity changed",
    )

    view_data: dict[str, tuple[bytes, dict[str, Any]]] = {}
    for role, schema_id, view_path, view_sha in (
        ("v4", V4_ID, args.v4_view, args.v4_view_sha256),
        ("v5", V5_ID, args.v5_view, args.v5_view_sha256),
    ):
        schema, schema_sha256 = schemas[role]
        view_data[role] = checked_view(
            role, view_path, view_sha, schema_id, schema, schema_sha256, wire, manifest_view,
            manifest_sha256=args.manifest_sha256,
            closure_sha256=args.closure_sha256,
            head=args.head,
            pin=pin,
        )

    v4_wrapper = view_data["v4"][1]
    v5_wrapper = view_data["v5"][1]
    require(v4_wrapper["view"] == v5_wrapper["view"], "v4/v5 authenticated view payloads differ")
    require(v4_wrapper["manifest_sha256"] == v5_wrapper["manifest_sha256"], "v4/v5 manifest identities differ")
    require(v4_wrapper["closure_sha256"] == v5_wrapper["closure_sha256"], "v4/v5 closure identities differ")
    require(v4_wrapper["head"] == v5_wrapper["head"], "v4/v5 HEAD identities differ")
    require(v4_wrapper["pin"] == v5_wrapper["pin"], "v4/v5 Pin identities differ")

    artifact_data: dict[str, tuple[bytes, bytes, dict[str, Any], Any]] = {}
    for role, artifact_path, artifact_sha in (
        ("v4", args.v4_artifact, args.v4_artifact_sha256),
        ("v5", args.v5_artifact, args.v5_artifact_sha256),
    ):
        schema, _schema_sha256 = schemas[role]
        schema_id = V4_ID if role == "v4" else V5_ID
        artifact_data[role] = checked_artifact(
            role, artifact_path, artifact_sha, schema_id, schema, view_data[role][1], wire, repo,
        )
    v4_doc = artifact_data["v4"][2]
    v5_doc = artifact_data["v5"][2]
    require(v4_doc["schema"] == V4_ID and v5_doc["schema"] == V5_ID, "artifact routes were not explicitly selected by their v4/v5 input roles")
    for field in ("candidate", "member", "source_unit", "parse", "projection", "tree"):
        require(v4_doc[field] == v5_doc[field], f"v4/v5 common artifact field differs: {field}")
    common_capture = ("manifest_sha256", "closure_sha256", "head", "pin")
    require(all(v4_doc["capture"][key] == v5_doc["capture"][key] for key in common_capture), "v4/v5 common capture identity differs")
    require(v4_doc["capture"]["schema_sha256"] == schemas["v4"][1], "v4 artifact capture map digest differs from the loaded v4 map")
    require(v5_doc["capture"]["schema_sha256"] == schemas["v5"][1], "v5 artifact capture map digest differs from the loaded v5 map")
    require("candidate_schema_id" not in v4_doc["capture"] and "candidate_schema_version" not in v4_doc["capture"], "v4 capture acquired v5 identity fields")
    require(v5_doc["capture"].get("candidate_schema_id") == V5_ID and v5_doc["capture"].get("candidate_schema_version") == 5, "v5 capture identity fields differ from the explicitly selected route")

    candidate_v4 = adapt_candidate(v4_doc)
    candidate_v5 = adapt_candidate(v5_doc)
    require(candidate_v4 == candidate_v5, "candidate-only v4/v5 legacy projections differ")
    normalizer = load_module(repo / "tools/candidate/source_span_pin_normalizer.py", "_v5_bridge_pin_normalizer", 16 * 1024 * 1024)
    pin_results = {
        role: compare_pin(normalizer, candidate, fixture_path, SELECTORS)
        for role, candidate in (("v4", candidate_v4), ("v5", candidate_v5))
    }
    unknown_kind = {
        role: expect_unknown_kind(wire, schemas[role][0], V4_ID if role == "v4" else V5_ID, artifact_data[role][2], artifact_data[role][1])
        for role in ("v4", "v5")
    }
    artifact_route_crossing = {
        "v4_input_selected_v5": expect_cross_route_artifact(
            wire,
            artifact_data["v4"][0],
            v5_doc["member"],
            capture_binding(v5_wrapper, V5_ID),
            schemas["v5"][0],
            artifact_data["v4"][1],
            V5_ID,
        ),
        "v5_input_selected_v4": expect_cross_route_artifact(
            wire,
            artifact_data["v5"][0],
            v4_doc["member"],
            capture_binding(v4_wrapper, V4_ID),
            schemas["v4"][0],
            artifact_data["v5"][1],
            V4_ID,
        ),
    }
    cross_selector = {
        role: expect_cross_selector(normalizer, candidate, fixture_path)
        for role, candidate in (("v4", candidate_v4), ("v5", candidate_v5))
    }

    family_fixture = repo / FIXTURE_FAMILY_RELATIVE
    family_source_path = repo / FIXTURE_FAMILY_SOURCE_RELATIVE
    family_source = read_regular(family_source_path, 64 * 1024, "guard-only elsif source")
    family_fixture_raw = read_regular(family_fixture, 2 * 1024 * 1024, "guard-only elsif Pin fixture")
    require(len(family_source) == FAMILY_SOURCE_BYTES, "guard-only family source byte count changed")
    require(sha256(family_source) == FAMILY_SOURCE_SHA256, "guard-only family source bytes changed")
    require(sha256(family_fixture_raw) == FAMILY_CAPTURE_SHA256, "guard-only family Pin capture bytes changed")
    family_doc = json.loads(family_fixture_raw.decode("utf-8", "strict"))
    require(
        isinstance(family_doc, dict)
        and set(family_doc) == {"schema", "profile", "source_sha256", "source_bytes", "pin", "root_kind", "node_count", "ast"},
        "guard-only family capture does not match the retained full-file Pin shape",
    )
    require(type(family_doc.get("schema")) is int and family_doc["schema"] == 1, "guard-only family capture schema changed")
    require(family_doc.get("profile") == "source-span-full-file-pin-ast-v1", "guard-only family capture profile changed")
    require(family_doc.get("root_kind") == "Crystal::ClassDef", "guard-only family Pin root changed")
    require(family_doc.get("source_sha256") == FAMILY_SOURCE_SHA256, "guard-only family source hash differs from its capture")
    require(type(family_doc.get("source_bytes")) is int and family_doc["source_bytes"] == FAMILY_SOURCE_BYTES, "guard-only family source byte binding changed")
    family_pin = family_doc.get("pin")
    require(
        isinstance(family_pin, dict)
        and set(family_pin) == {"version", "commit", "tree", "parse_mode", "eof_checked"}
        and family_pin.get("version") == FAMILY_PIN_VERSION
        and family_pin.get("commit") == FAMILY_PIN_COMMIT
        and family_pin.get("tree") == FAMILY_PIN_TREE
        and family_pin.get("parse_mode") == "Normal"
        and family_pin.get("eof_checked") is True,
        "guard-only family Pin lineage changed",
    )
    require(type(family_doc.get("node_count")) is int and family_doc["node_count"] == FAMILY_NODE_COUNT, "guard-only family Pin node count changed")
    require(isinstance(family_doc.get("ast"), dict) and family_doc["ast"].get("kind") == "Crystal::ClassDef", "guard-only family Pin AST root changed")
    family_pin_fixture = {
        "schema": 1,
        "profile": "source-span",
        "source": family_source.decode("utf-8", "strict"),
        "source_sha256": FAMILY_SOURCE_SHA256,
        "pin": {
            "commit": family_pin["commit"],
            "parse_mode": family_pin["parse_mode"],
            "ast": family_doc["ast"],
            "node_count": family_doc["node_count"],
        },
    }
    family_guards = {
        role: expect_family_guard(
            normalizer, wire, schemas[role][0], V4_ID if role == "v4" else V5_ID,
            schemas[role][1], family_source, family_pin_fixture,
            args.manifest_sha256, args.closure_sha256, args.head, pin,
        )
        for role in ("v4", "v5")
    }

    stable_inputs = (
        (args.manifest, args.manifest_sha256, 1024 * 1024, "manifest"),
        (args.v4_view, args.v4_view_sha256, wire.MAX_VIEW_BYTES, "v4 view"),
        (args.v4_artifact, args.v4_artifact_sha256, wire.MAX_ARTIFACT_BYTES_EACH, "v4 artifact"),
        (args.v5_view, args.v5_view_sha256, wire.MAX_VIEW_BYTES, "v5 view"),
        (args.v5_artifact, args.v5_artifact_sha256, wire.MAX_ARTIFACT_BYTES_EACH, "v5 artifact"),
        (fixture_path, PIN_SHA256, 2 * 1024 * 1024, "Pin fixture"),
        (oracle_manifest_path, ORACLE_MANIFEST_SHA256, 64 * 1024, "frozen Pin oracle manifest"),
        (family_source_path, FAMILY_SOURCE_SHA256, 64 * 1024, "guard-only source"),
        (family_fixture, FAMILY_CAPTURE_SHA256, 2 * 1024 * 1024, "guard-only fixture"),
    )
    input_bindings: dict[str, dict[str, Any]] = {}
    for path, expected, cap, label in stable_inputs:
        final = read_regular(path, cap, label)
        require(sha256(final) == expected, f"{label} changed during the bridge check")
        input_bindings[str(path)] = {"bytes": len(final), "sha256": expected}

    return {
        "status": "PASS_FULL_PIN_AST_LOCATION_EQUALITY",
        "scope": "one caller-bound nominal_index member under explicit v4 and v5 schema routes",
        "head": args.head,
        "manifest_sha256": args.manifest_sha256,
        "closure_sha256": args.closure_sha256,
        "member": {"path": SOURCE_PATH, "bytes": SOURCE_BYTES, "sha256": SOURCE_SHA256},
        "schema_maps": {
            role: {"schema_id": V4_ID if role == "v4" else V5_ID, "schema_sha256": schemas[role][1]}
            for role in ("v4", "v5")
        },
        "artifacts": {
            role: {"bytes": len(artifact_data[role][0]), "sha256": sha256(artifact_data[role][0])}
            for role in ("v4", "v5")
        },
        "views": {
            role: {"bytes": len(view_data[role][0]), "sha256": sha256(view_data[role][0])}
            for role in ("v4", "v5")
        },
        "common_fields_equal": ["candidate", "member", "source_unit", "parse", "projection", "tree", *common_capture],
        "capture_schema_digests": {role: v[2]["capture"]["schema_sha256"] for role, v in artifact_data.items()},
        "pin_fixture": {"path": str(fixture_path), "bytes": len(fixture_raw), "sha256": PIN_SHA256, "node_count": PIN_NODES},
        "fixed_selectors": SELECTORS,
        "pin_comparisons": pin_results,
        "refusals": {
            "unknown_kind": unknown_kind,
            "artifact_route_crossing": artifact_route_crossing,
            "cross_selector": cross_selector,
        },
        "guard_only_counterfeit": {
            "status": "INDEPENDENT_WIRE_AND_COMPARATOR_REFUSALS",
            "cases": family_guards,
            "scope": "two public entry points refuse separate source-counterfeit inputs; neither is a wire-authenticated candidate graph, source-closure capture, or Pin-parity claim",
        },
        "input_bindings": input_bindings,
    }


def main() -> int:
    try:
        result = run(parse_args())
    except (CheckFailure, OSError, UnicodeError, ValueError) as exc:
        print(f"candidate schema v5 bridge check refused: {exc}", file=sys.stderr)
        return 2
    print(json.dumps(result, sort_keys=True, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
