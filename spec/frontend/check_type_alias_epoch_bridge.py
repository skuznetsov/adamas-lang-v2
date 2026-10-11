#!/usr/bin/env python3
"""Check historical TypeAlias V5 wire replay and stale-current-route refusal.

This is an epoch-bridge control, not a Pin parity checker. It replays two
historically captured candidate artifacts structurally, loads the current V5
map through the authoritative loader, and requires the historical capture to
be rejected at route authentication before candidate graph construction.
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import sys
from typing import Any

OLD_MAP_SHA256 = "5dd920ed94c7058239c7e492e13817dec7eea538f20b101917574aae652f3f13"
OLD_CAPTURE_HEAD = "9377730246908376880fceaed66859fd7c299a81"
OLD_MANIFEST_SHA256 = "7c71c2946c98bf909a6fbbc227e70d993a54e1cb90d1cf79a6f7bfcf1d398e07"
PIN_IDENTITY = {
    "version": "1.21.1",
    "commit": "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef",
    "tree": "730a7bb495489de56f9d9681e2f6fbcf86d64794",
}
PIN_SCHEMA_SHA256 = "feae9121410ddd2a414db15d1c5006f8868ee27ead9e2389fc9a2b6cb746e00d"
PIN_SCHEMA_PATH = Path("tools/oracle/pin_full_ast_projection/schema-v1.json")
V5_ID = "adamas-v2-candidate-syntax-graph/v5"
MAX_JSON_BYTES = 16 * 1024 * 1024
FIXTURE_ROOT = Path("spec/frontend/fixtures/type_alias_pin_projection")
HELD_MAP = Path("spec/frontend/fixtures/begin_rescue_wire_guard/held_v5_schema_map.json")

EXPECTED_FIXTURES = (
    {
        "stem": "path_alias",
        "logical_path": "spec/frontend/fixtures/type_alias_pin_projection/path_alias.cr",
        "bytes": 60,
        "source_sha256": "ce25b94fbd255dcf21246a862bf4ee542b3c016e72b02b50ac68902302b7eb00",
        "candidate_path": "spec/frontend/fixtures/type_alias_pin_projection/path_alias.candidate-v5.json",
        "candidate_bytes": 4714,
        "candidate_sha256": "0753d03e33d8581b1e451d649e602afcf7bca74945613c35f265eb72dad93890",
    },
    {
        "stem": "path_union_alias",
        "logical_path": "spec/frontend/fixtures/type_alias_pin_projection/path_union_alias.cr",
        "bytes": 98,
        "source_sha256": "9b4560b3a92943245658b2dad18b9b256546540090b0b8ec8c9eb34953ad5cad",
        "candidate_path": "spec/frontend/fixtures/type_alias_pin_projection/path_union_alias.candidate-v5.json",
        "candidate_bytes": 5887,
        "candidate_sha256": "e99a86d569b3e247a4bf18e1cd7b8cd976c9e9bd436db805697518e6151e563b",
    },
)


class CheckError(RuntimeError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckError(message)


def sha256(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def pairs_no_duplicates(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise CheckError(f"duplicate JSON key {key!r}")
        result[key] = value
    return result


def reject_constant(value: str) -> None:
    raise CheckError(f"non-JSON numeric constant {value!r}")


def strict_json(raw: bytes, label: str) -> Any:
    require(type(raw) is bytes and len(raw) <= MAX_JSON_BYTES, f"{label}: exceeds local size bound")
    return json.loads(
        raw.decode("utf-8", "strict"),
        object_pairs_hook=pairs_no_duplicates,
        parse_constant=reject_constant,
        parse_float=lambda value: (_ for _ in ()).throw(CheckError(f"{label}: float not admitted: {value}")),
    )


def read_regular(root: Path, relative: Path, expected_sha256: str, label: str) -> bytes:
    require(not relative.is_absolute() and ".." not in relative.parts and "." not in relative.parts,
            f"{label}: noncanonical relative path")
    path = root / relative
    require(not path.is_symlink() and path.is_file(), f"{label}: absent, aliased, or not regular")
    require(path.resolve(strict=True) == path, f"{label}: path is not canonical")
    raw = path.read_bytes()
    require(sha256(raw) == expected_sha256, f"{label}: SHA-256 differs from frozen historical binding")
    return raw


def adapter_identity_digest(tag: str, fixture: dict[str, Any]) -> str:
    material = {
        "adapter_identity": "isolated-alias-fixture/v1",
        "tag": tag,
        "logical_path": fixture["logical_path"],
        "source_bytes": fixture["bytes"],
        "source_sha256": fixture["source_sha256"],
    }
    return sha256(json.dumps(material, ensure_ascii=True, separators=(",", ":")).encode("utf-8"))


def old_capture_identity(fixture: dict[str, Any]) -> dict[str, Any]:
    manifest = adapter_identity_digest("manifest", fixture)
    closure = adapter_identity_digest(f"closure:{manifest}", fixture)
    return {
        "manifest_sha256": manifest,
        "closure_sha256": closure,
        "head": OLD_CAPTURE_HEAD,
        "pin": PIN_IDENTITY,
        "schema_sha256": OLD_MAP_SHA256,
        "candidate_schema_id": V5_ID,
        "candidate_schema_version": 5,
    }


def check_historical_manifest(root: Path) -> None:
    raw = read_regular(root, FIXTURE_ROOT / "capture-manifest.json", OLD_MANIFEST_SHA256,
                       "historical TypeAlias manifest")
    manifest = strict_json(raw, "historical TypeAlias manifest")
    require(type(manifest) is dict and manifest.get("schema") == "adamas-v2-type-alias-pin-projection-fixtures/v1",
            "historical manifest schema changed")
    capture = manifest.get("capture")
    require(type(capture) is dict and capture.get("head") == OLD_CAPTURE_HEAD,
            "historical capture HEAD differs")
    candidate = capture.get("candidate")
    require(type(candidate) is dict and candidate.get("schema_id") == V5_ID and
            candidate.get("schema_sha256") == OLD_MAP_SHA256,
            "historical V5 capture is not bound to the held map epoch")
    local = capture.get("local_capture")
    require(type(local) is dict and local.get("capture_result_status") == "captured_only_no_mapping_claim" and
            local.get("capture_runner_identity") is False and local.get("verified_view_certification") is False,
            "historical local capture scope changed")
    fixtures = manifest.get("fixtures")
    require(type(fixtures) is list and len(fixtures) == len(EXPECTED_FIXTURES),
            "historical fixture roster length changed")
    for actual, expected in zip(fixtures, EXPECTED_FIXTURES, strict=True):
        require(type(actual) is dict and actual.get("stem") == expected["stem"],
                "historical fixture order/name changed")
        source = actual.get("source")
        candidate_row = actual.get("artifacts", {}).get("candidate") if type(actual.get("artifacts")) is dict else None
        require(type(source) is dict and source.get("path") == expected["logical_path"] and
                source.get("bytes") == expected["bytes"] and source.get("sha256") == expected["source_sha256"],
                f"historical {expected['stem']} source manifest row changed")
        require(type(candidate_row) is dict and candidate_row.get("path") == expected["candidate_path"] and
                candidate_row.get("bytes") == expected["candidate_bytes"] and
                candidate_row.get("sha256") == expected["candidate_sha256"],
                f"historical {expected['stem']} candidate manifest row changed")


def run(repo_root: Path) -> None:
    require(repo_root.is_absolute() and repo_root.is_dir() and not repo_root.is_symlink(),
            "repository root must be an absolute regular directory")
    root = repo_root.resolve(strict=True)
    require(root == repo_root and (root / "shard.yml").is_file(),
            "repository root must be canonical and contain shard.yml")
    if str(root) not in sys.path:
        sys.path.insert(0, str(root))

    from tools.candidate.source_closure_candidate_schema_route import select_candidate_schema
    from tools.candidate import source_closure_candidate_schema_v5 as schema_v5
    from tools.candidate.source_closure_candidate_tree import wire
    from tools.candidate.source_closure_ast_comparison import normalize

    check_historical_manifest(root)
    old_map_raw = read_regular(root, HELD_MAP, OLD_MAP_SHA256, "held historical V5 map")
    old_schema = strict_json(old_map_raw, "held historical V5 map")
    require(type(old_schema) is dict and old_schema.get("schema_id") == V5_ID and old_schema.get("version") == 5,
            "held map identity/version differs")

    route = select_candidate_schema(V5_ID)
    require(route.schema_id == V5_ID and route.version == 5 and
            route.map_path == "tools/candidate/source_closure_candidate_schema_v5.json",
            "active caller-selected route is not the fixed V5 route")
    map_path = root / route.map_path
    current_schema, current_sha = schema_v5.load_verified_schema_binding(root, map_path)
    current_map_raw = read_regular(root, Path(route.map_path), current_sha, "loader-bound current V5 map")
    require(sha256(current_map_raw) == current_sha, "current map bytes differ from loader-returned digest")
    require(current_sha != OLD_MAP_SHA256, "no successor V5 map epoch exists; stale-route control is inapplicable")
    require(current_schema.get("schema_id") == V5_ID and current_schema.get("version") == 5,
            "successor map changed the closed V5 envelope identity")
    pin_schema_raw = read_regular(root, PIN_SCHEMA_PATH, PIN_SCHEMA_SHA256, "held Pin projection schema")
    pin_schema = strict_json(pin_schema_raw, "held Pin projection schema")
    require(type(pin_schema) is dict, "held Pin projection schema is not an object")

    for fixture in EXPECTED_FIXTURES:
        source = read_regular(root, Path(fixture["logical_path"]), fixture["source_sha256"],
                              f"{fixture['stem']} historical source")
        candidate_raw = read_regular(root, Path(fixture["candidate_path"]), fixture["candidate_sha256"],
                                     f"{fixture['stem']} historical candidate")
        candidate_doc = strict_json(candidate_raw, f"{fixture['stem']} historical candidate")
        capture = old_capture_identity(fixture)
        require(candidate_doc.get("capture") == capture, f"{fixture['stem']} capture identity differs from historical adapter binding")
        expected_member = {
            "order": 0,
            "path": fixture["logical_path"],
            "bytes": fixture["bytes"],
            "sha256": fixture["source_sha256"],
        }
        require(candidate_doc.get("member") == expected_member, f"{fixture['stem']} member identity changed")

        # First establish structural acceptance against the exact historical
        # map, then show the same bytes remain structurally readable under the
        # loader-authenticated successor map while their capture epoch is old.
        historical = wire.validate_artifact_bytes(
            candidate_raw,
            expected_sha256=fixture["candidate_sha256"],
            expected_member=expected_member,
            capture=capture,
            schema=old_schema,
            source_bytes=source,
            candidate_schema_id=V5_ID,
        )
        successor = wire.validate_artifact_bytes(
            candidate_raw,
            expected_sha256=fixture["candidate_sha256"],
            expected_member=expected_member,
            capture=capture,
            schema=current_schema,
            source_bytes=source,
            candidate_schema_id=V5_ID,
        )
        for label, document in (("historical", historical), ("successor", successor)):
            require(document["parse"] == {"status": "Complete", "issue": None} and
                    document["projection"] == {"status": "Complete", "issue": None},
                    f"{fixture['stem']} {label} structural replay is not Complete")

        calls: list[tuple[Any, ...]] = []
        original_graph = normalize._graph.build_candidate_graph

        def observe_graph(*args: Any, **kwargs: Any) -> Any:
            calls.append(args)
            return original_graph(*args, **kwargs)

        normalize._graph.build_candidate_graph = observe_graph
        try:
            result = normalize.normalize_member(
                candidate_raw,
                expected_artifact_sha256=fixture["candidate_sha256"],
                expected_member=expected_member,
                capture=capture,
                candidate_schema=current_schema,
                source_bytes=source,
                pin_schema=pin_schema,
                candidate_schema_id=V5_ID,
                candidate_route=route,
                candidate_schema_sha256=current_sha,
                candidate_schema_bytes=current_map_raw,
            )
        finally:
            normalize._graph.build_candidate_graph = original_graph

        require(result.candidate_parse_status == "Complete" and result.candidate_projection_status == "Complete",
                f"{fixture['stem']} stale route was refused before complete wire validation")
        require(result.normalization_status == "Rejected" and result.tree is None and result.issue is not None and
                (result.issue.code, result.issue.path) == ("CandidateSchemaRouteMismatch", "$candidate_schema"),
                f"{fixture['stem']} stale route refusal differs: {result.issue!r}")
        require(calls == [], f"{fixture['stem']} candidate graph was built before stale-route rejection")

    print(
        "PASS scope=synthetic-stale-epoch-control "
        f"historical_map={OLD_MAP_SHA256} current_map={current_sha} "
        f"fixtures={len(EXPECTED_FIXTURES)} held_map_replay=accepted "
        "current_map_structural_replay=accepted "
        "current_route=CandidateSchemaRouteMismatch graph_builds=0"
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo-root", required=True, type=Path)
    args = parser.parse_args(argv)
    run(args.repo_root)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
