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
import importlib.util
import json
from pathlib import Path
import sys
from typing import Any

OLD_MAP_SHA256 = "5dd920ed94c7058239c7e492e13817dec7eea538f20b101917574aae652f3f13"
OLD_CAPTURE_HEAD = "9377730246908376880fceaed66859fd7c299a81"
OLD_MANIFEST_SHA256 = "7c71c2946c98bf909a6fbbc227e70d993a54e1cb90d1cf79a6f7bfcf1d398e07"
PREVIOUS_ACTIVE_MAP_SHA256 = "c795601a6821e39d9558b6aba8fb0bd8e52c779d0b06e321afdc982cd3eeb6e7"
PREVIOUS_ACTIVE_WIRE_SHA256 = "b35b07a6264e594e12de71992400a554e7ad6c75e83afefd116255bb1fc4943b"
PREVIOUS_ACTIVE_MANIFEST_SHA256 = "2ba265d610618bf4e111f83f68c8523f339b094310e66d316ef01e193dcddae6"
PREVIOUS_ACTIVE_HEAD = "8a9f1d82ba01b98fca504756906f367f411d0920"
EPOCH12_CHECKER_PATH = Path("spec/frontend/check_type_alias_pin_projection.py")
EPOCH12_CHECKER_SHA256 = "9ce902b005cb6e404af2d12cfa2a6304101139f1c32b9f9befbe879a881546fb"
EPOCH12_MAP_SHA256 = "5c66fed7abaf547611a2c70d99497f0503389a52eaa5cda218b6a7a07abad563"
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
PREVIOUS_ACTIVE_FIXTURE_ROOT = Path("spec/frontend/fixtures/type_alias_pin_projection_live_epoch_11")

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


def check_previous_active_epoch_against_current_route(
    root: Path,
    current_schema: dict[str, Any],
    current_map_raw: bytes,
    current_sha: str,
    route: Any,
    pin_schema: dict[str, Any],
) -> None:
    """Reject c795 artifacts at the current route before graph construction.

    These artifacts were produced by the former active c795/897 map. Their
    V5 syntax envelope remains structurally readable under the refreshed map,
    but they must not be rebound to the new route identity.
    """
    manifest_raw = read_regular(
        root,
        PREVIOUS_ACTIVE_FIXTURE_ROOT / "capture-manifest.json",
        PREVIOUS_ACTIVE_MANIFEST_SHA256,
        "preserved previous-active TypeAlias manifest",
    )
    manifest = strict_json(manifest_raw, "preserved previous-active TypeAlias manifest")
    require(type(manifest) is dict and manifest.get("schema") == "adamas-v2-type-alias-pin-projection-fixtures/v2",
            "previous-active manifest schema changed")
    capture_batch = manifest.get("capture_batch")
    require(type(capture_batch) is dict and capture_batch.get("candidate_schema") == {
        "id": V5_ID,
        "version": 5,
        "map": "tools/candidate/source_closure_candidate_schema_v5.json",
        "map_raw_sha256": PREVIOUS_ACTIVE_MAP_SHA256,
        "map_canonical_sha256": "89751a3988d99ddb2f2ba7f5eef663f410cbdefb4c32c6263d84a48d8932705d",
        "kind_count": 81,
        "source_binding_count": 66,
        "source_binding_bytes": 947010,
    }, "previous-active manifest no longer binds the exact c795/897 epoch")
    capture_meta = manifest.get("capture")
    require(type(capture_meta) is dict and capture_meta.get("head") == PREVIOUS_ACTIVE_HEAD and
            capture_meta.get("candidate") == {
                "schema_id": V5_ID,
                "schema_map": "tools/candidate/source_closure_candidate_schema_v5.json",
                "schema_sha256": PREVIOUS_ACTIVE_MAP_SHA256,
                "wire": "tools/candidate/source_closure_candidate_tree/wire.py",
                "wire_sha256": PREVIOUS_ACTIVE_WIRE_SHA256,
            }, "previous-active capture does not bind c795 and its wire")

    expected_previous = (
        {
            "stem": "path_alias",
            "source_bytes": 60,
            "source_sha256": "ce25b94fbd255dcf21246a862bf4ee542b3c016e72b02b50ac68902302b7eb00",
            "candidate_bytes": 4714,
            "candidate_sha256": "00b9a7bd30b0d1d7de87dc1465784b74f0437c063ffa7401a4444595b7a8e01a",
            "manifest_sha256": "ae553b928107f7cc9cd6d8c9d6bae526feede2b8cab94fc470549a640f583d06",
            "closure_sha256": "f1529391b2ad3d0b4ef94e527d3b5d4029adcba4eb0e130944a3c0ab6b4de1d0",
        },
        {
            "stem": "path_union_alias",
            "source_bytes": 98,
            "source_sha256": "9b4560b3a92943245658b2dad18b9b256546540090b0b8ec8c9eb34953ad5cad",
            "candidate_bytes": 5887,
            "candidate_sha256": "30785755908bf07f1491acee369235ffd5cae9b2171806ea9827ed546ed2a795",
            "manifest_sha256": "dda2508f9cd4c1f2537b9623056dbc4838f66698b8bc305c159910a2503f5267",
            "closure_sha256": "67025a1c84f58109e9820c7916e29ea8c8fc13e92743878f677d1367f30b185f",
        },
    )
    rows = manifest.get("fixtures")
    require(type(rows) is list and len(rows) == len(expected_previous),
            "previous-active TypeAlias fixture count changed")
    from tools.candidate.source_closure_ast_comparison import normalize
    from tools.candidate.source_closure_candidate_tree import wire

    for row, expected in zip(rows, expected_previous, strict=True):
        stem = expected["stem"]
        require(type(row) is dict and row.get("stem") == stem,
                f"previous-active {stem} fixture order/name changed")
        logical_path = f"spec/frontend/fixtures/type_alias_pin_projection/{stem}.cr"
        source = read_regular(root, Path(logical_path), expected["source_sha256"],
                              f"previous-active {stem} logical source")
        candidate_path = PREVIOUS_ACTIVE_FIXTURE_ROOT / f"{stem}.candidate-v5.json"
        candidate_raw = read_regular(root, candidate_path, expected["candidate_sha256"],
                                     f"previous-active {stem} candidate")
        source_meta = row.get("source")
        artifacts = row.get("artifacts")
        require(source_meta == {
            "path": logical_path,
            "fixture_path": f"spec/frontend/fixtures/type_alias_pin_projection_live_epoch_10/{stem}.cr",
            "bytes": expected["source_bytes"],
            "sha256": expected["source_sha256"],
        } and type(artifacts) is dict and artifacts.get("candidate") == {
            "path": f"spec/frontend/fixtures/type_alias_pin_projection_live_epoch_11/{stem}.candidate-v5.json",
            "bytes": expected["candidate_bytes"],
            "sha256": expected["candidate_sha256"],
        }, f"previous-active {stem} source/artifact manifest row changed")
        candidate = strict_json(candidate_raw, f"previous-active {stem} candidate")
        capture = {
            "manifest_sha256": expected["manifest_sha256"],
            "closure_sha256": expected["closure_sha256"],
            "head": PREVIOUS_ACTIVE_HEAD,
            "pin": PIN_IDENTITY,
            "schema_sha256": PREVIOUS_ACTIVE_MAP_SHA256,
            "candidate_schema_id": V5_ID,
            "candidate_schema_version": 5,
        }
        expected_member = {
            "order": 0,
            "path": logical_path,
            "bytes": expected["source_bytes"],
            "sha256": expected["source_sha256"],
        }
        require(candidate.get("capture") == capture and candidate.get("member") == expected_member,
                f"previous-active {stem} candidate capture/member identity changed")
        document = wire.validate_artifact_bytes(
            candidate_raw,
            expected_sha256=expected["candidate_sha256"],
            expected_member=expected_member,
            capture=capture,
            schema=current_schema,
            source_bytes=source,
            candidate_schema_id=V5_ID,
        )
        require(document["parse"] == {"status": "Complete", "issue": None} and
                document["projection"] == {"status": "Complete", "issue": None},
                f"previous-active {stem} candidate is not structurally complete under current V5")

        calls: list[tuple[Any, ...]] = []
        original_graph = normalize._graph.build_candidate_graph

        def observe_graph(*args: Any, **kwargs: Any) -> Any:
            calls.append(args)
            return original_graph(*args, **kwargs)

        normalize._graph.build_candidate_graph = observe_graph
        try:
            result = normalize.normalize_member(
                candidate_raw,
                expected_artifact_sha256=expected["candidate_sha256"],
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
                f"previous-active {stem} stale route was refused before complete wire validation")
        require(result.normalization_status == "Rejected" and result.tree is None and result.issue is not None and
                (result.issue.code, result.issue.path) == ("CandidateSchemaRouteMismatch", "$candidate_schema"),
                f"previous-active {stem} refusal differs: {result.issue!r}")
        require(calls == [], f"previous-active {stem} candidate graph was built before stale-route rejection")


def check_epoch12_epoch_against_current_route(
    root: Path,
    current_schema: dict[str, Any],
    current_map_raw: bytes,
    current_sha: str,
    route: Any,
    pin_schema: dict[str, Any],
) -> None:
    """Reject fresh epoch-12 candidates at the successor route before graph construction."""
    checker_path = root / EPOCH12_CHECKER_PATH
    checker_raw = read_regular(root, EPOCH12_CHECKER_PATH, EPOCH12_CHECKER_SHA256,
                               "immutable epoch-12 TypeAlias checker")
    spec = importlib.util.spec_from_file_location("epoch12_type_alias_checker_for_stale_guard", checker_path)
    require(spec is not None and spec.loader is not None,
            "cannot load immutable epoch-12 TypeAlias checker")
    checker = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = checker
    try:
        spec.loader.exec_module(checker)
    except BaseException:
        sys.modules.pop(spec.name, None)
        raise
    require(sha256(checker_raw) == EPOCH12_CHECKER_SHA256,
            "immutable epoch-12 checker changed during loading")

    bindings = checker.load_bindings(EPOCH12_MAP_SHA256)
    require(bindings["capture"]["candidate"]["schema_sha256"] == EPOCH12_MAP_SHA256 and
            bindings["capture"]["head"] == "79a35526b9bc609c005f81b4e0197c617ea3dca5" and
            current_sha != EPOCH12_MAP_SHA256,
            "preserved epoch-12 capture is not bound to its exact former map")
    pin_schema_raw = read_regular(root, PIN_SCHEMA_PATH, PIN_SCHEMA_SHA256,
                                  "held Pin projection schema for epoch-12 stale control")
    require(type(pin_schema) is dict and strict_json(pin_schema_raw, "held Pin schema") == pin_schema,
            "held Pin projection schema is malformed")
    from tools.candidate.source_closure_candidate_tree import wire
    from tools.candidate.source_closure_ast_comparison import normalize

    for fixture in bindings["fixtures"]:
        stem = fixture["stem"]
        source = fixture["source"]
        binding = fixture["artifacts"]["candidate"]
        candidate_raw = read_regular(root, Path(binding["path"]), binding["sha256"],
                                     f"epoch-12 {stem} candidate")
        require(len(candidate_raw) == binding["bytes"],
                f"epoch-12 {stem} candidate byte count differs from its receipt")
        candidate = strict_json(candidate_raw, f"epoch-12 {stem} candidate")
        capture = checker._capture_identity(fixture, bindings["capture"]["head"], EPOCH12_MAP_SHA256)
        expected_member = {
            "order": 0,
            "path": fixture["logical_path"],
            "bytes": fixture["bytes"],
            "sha256": fixture["sha256"],
        }
        require(candidate.get("capture") == capture and candidate.get("member") == expected_member,
                f"epoch-12 {stem} candidate identity differs from its authenticated capture")
        current_wire_document = wire.validate_artifact_bytes(
            candidate_raw,
            expected_sha256=binding["sha256"],
            expected_member=expected_member,
            capture=capture,
            schema=current_schema,
            source_bytes=source,
            candidate_schema_id=V5_ID,
        )
        require(current_wire_document["parse"] == {"status": "Complete", "issue": None} and
                current_wire_document["projection"] == {"status": "Complete", "issue": None},
                f"epoch-12 {stem} candidate is not structurally complete under current V5")

        calls: list[tuple[Any, ...]] = []
        original_graph = normalize._graph.build_candidate_graph

        def observe_graph(*args: Any, **kwargs: Any) -> Any:
            calls.append(args)
            return original_graph(*args, **kwargs)

        normalize._graph.build_candidate_graph = observe_graph
        try:
            result = normalize.normalize_member(
                candidate_raw,
                expected_artifact_sha256=binding["sha256"],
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

        require(result.candidate_parse_status == "Complete" and
                result.candidate_projection_status == "Complete",
                f"epoch-12 {stem} stale route was refused before complete wire validation")
        require(result.normalization_status == "Rejected" and result.tree is None and result.issue is not None and
                (result.issue.code, result.issue.path) == ("CandidateSchemaRouteMismatch", "$candidate_schema"),
                f"epoch-12 {stem} stale route refusal differs: {result.issue!r}")
        require(calls == [], f"epoch-12 {stem} candidate graph was built before stale-route rejection")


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

    check_previous_active_epoch_against_current_route(
        root,
        current_schema,
        current_map_raw,
        current_sha,
        route,
        pin_schema,
    )
    check_epoch12_epoch_against_current_route(
        root,
        current_schema,
        current_map_raw,
        current_sha,
        route,
        pin_schema,
    )

    print(
        "PASS scope=synthetic-stale-epoch-control "
        f"historical_map={OLD_MAP_SHA256} epoch12_map={EPOCH12_MAP_SHA256} "
        f"previous_active_map={PREVIOUS_ACTIVE_MAP_SHA256} current_map={current_sha} "
        f"fixtures={len(EXPECTED_FIXTURES)}+2+2 held_map_replay=accepted "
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
