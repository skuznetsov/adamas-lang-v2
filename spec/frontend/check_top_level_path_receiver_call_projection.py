#!/usr/bin/env python3
"""Check the isolated top-level Path receiver-call candidate projection."""

from __future__ import annotations

import argparse
import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import sys
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
FIXTURE_PATH = ROOT / "spec/frontend/fixtures/top_level_path_receiver_call_pin_ast_v1.json"
FIXTURE_SHA256 = "5a119bce62d1053fbb18db22b20ad8a548048949348803dc0e01ee30d8108482"
PROFILE = "top-level-path-receiver-call-v1"
CAPTURE_PROFILE = "top-level-path-receiver-call-candidate-capture-v1"
SOURCE_PROFILE = "top-level-path-receiver-call-source-v1"
# Reviewed dependency refresh: historical projection hash c10197eb… is
# preserved in the earlier RED record; current checks bind to the reviewed
# arithmetic-compatible normalizer below.
BASE_NORMALIZER_SHA256 = "667289c96eda0f052c5f3c42f6c1cde51c039a6bc123f1b465abe1aba0471efd"
PIN_FIXTURE_PROFILE = "top-level-path-receiver-call-pin-ast-fixture-v1"
EXPECTED_CASES = (
    "two-owner-same-name-positive",
    "wrong-owner-no-global-fallback",
    "missing-owner-method",
    "wrong-arity-call",
    "scalar-parser-control",
)


class CheckError(ValueError):
    pass


def _load_module(name: str, path: Path) -> Any:
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise CheckError(f"cannot load required checker module: {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(name, None)
        raise
    return module


def _sha256(path: Path) -> str:
    try:
        return hashlib.sha256(path.read_bytes()).hexdigest()
    except OSError as error:
        raise CheckError(f"cannot read {path}") from error


def _read_json(path: Path, label: str) -> dict[str, Any]:
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as error:
        raise CheckError(f"cannot read {label} as UTF-8 JSON") from error
    if not isinstance(value, dict):
        raise CheckError(f"{label} must be a JSON object")
    return value


def _exact_keys(value: dict[str, Any], expected: set[str], label: str) -> None:
    if set(value) != expected:
        raise CheckError(
            f"{label} keys differ: missing={sorted(expected - set(value))} "
            f"extra={sorted(set(value) - expected)}"
        )


def _walk_pin_ast(ast: Any, source: bytes, normalizer: Any) -> tuple[int, list[int]]:
    positions = normalizer.PositionMap(source)
    preorder_ids: list[int] = []

    def visit(node: Any, path: str) -> None:
        if not isinstance(node, dict):
            raise CheckError(f"Pin AST node at {path} is not an object")
        _exact_keys(
            node,
            {"id", "kind", "location", "end_location", "name_location", "fields", "children"},
            f"Pin AST node at {path}",
        )
        node_id = node["id"]
        if type(node_id) is not int or node_id < 0:
            raise CheckError(f"Pin AST node at {path} has an invalid id")
        preorder_ids.append(node_id)
        if not isinstance(node["kind"], str) or not node["kind"].startswith("Crystal::"):
            raise CheckError(f"Pin AST node at {path} has an invalid kind")
        if not isinstance(node["fields"], dict) or not isinstance(node["children"], list):
            raise CheckError(f"Pin AST node at {path} has invalid fields or children")
        for location_key in ("location", "end_location", "name_location"):
            location = node[location_key]
            if location is None:
                continue
            if not isinstance(location, dict):
                raise CheckError(f"Pin AST {location_key} at {path} is malformed")
            _exact_keys(location, {"filename", "line", "column", "byte_offset"}, f"Pin AST {location_key} at {path}")
            offset = location["byte_offset"]
            if type(offset) is not int:
                raise CheckError(f"Pin AST {location_key} at {path} has a non-integer byte offset")
            try:
                expected = positions.at(offset)
            except normalizer.ProjectionError as error:
                raise CheckError(f"Pin AST {location_key} at {path} is outside source boundaries") from error
            if location != expected:
                raise CheckError(f"Pin AST {location_key} at {path} disagrees with its source coordinates")
        for index, child in enumerate(node["children"]):
            if not isinstance(child, dict):
                raise CheckError(f"Pin AST child at {path}[{index}] is malformed")
            _exact_keys(child, {"edge", "node"}, f"Pin AST child at {path}[{index}]")
            if not isinstance(child["edge"], str) or not child["edge"]:
                raise CheckError(f"Pin AST child at {path}[{index}] has no edge name")
            visit(child["node"], f"{path}.{child['edge']}")

    visit(ast, "$")
    if preorder_ids != list(range(len(preorder_ids))):
        raise CheckError("Pin AST IDs must be unique, dense, and assigned in preorder")
    return len(preorder_ids), preorder_ids


def load_and_validate_fixture(path: Path) -> tuple[dict[str, Any], Any, str]:
    actual_sha = _sha256(path)
    if actual_sha != FIXTURE_SHA256:
        raise CheckError("immutable Pin fixture bytes changed; do not silently rebind this projection")
    fixture = _read_json(path, "Pin fixture")
    _exact_keys(
        fixture,
        {"schema", "profile", "projection_profile", "status", "source_encoding", "pin", "capture", "counts", "rows"},
        "Pin fixture",
    )
    if (
        fixture.get("schema") != 1
        or fixture.get("profile") != PIN_FIXTURE_PROFILE
        or fixture.get("projection_profile") != PROFILE
        or fixture.get("source_encoding") != "UTF-8, LF, final LF"
        or not isinstance(fixture.get("pin"), dict)
        or fixture["pin"].get("version") != "1.21.1"
        or fixture["pin"].get("commit") != "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
        or fixture["pin"].get("tree") != "730a7bb495489de56f9d9681e2f6fbcf86d64794"
        or fixture["counts"] != {"rows": 5, "accepted_pin_asts": 5, "pin_nodes": 55, "source_bytes": 410}
    ):
        raise CheckError("Pin fixture lineage, profile, encoding, or census is invalid")
    rows = fixture.get("rows")
    if not isinstance(rows, list) or [row.get("id") for row in rows if isinstance(row, dict)] != list(EXPECTED_CASES):
        raise CheckError("Pin fixture rows are not the exact five reviewed cases in order")

    normalizer_path = ROOT / "tools/candidate/source_span_pin_normalizer.py"
    if _sha256(normalizer_path) != BASE_NORMALIZER_SHA256:
        raise CheckError("shared normalizer identity changed; fixture schema validation must be reviewed")
    normalizer = _load_module("_top_level_path_receiver_base_normalizer", normalizer_path)
    total_nodes = 0
    total_source_bytes = 0
    for row in rows:
        _exact_keys(
            row,
            {"id", "purpose", "source", "source_bytes", "source_sha256", "pin_status", "pin_root_kind", "pin_node_count", "pin_ast"},
            f"Pin fixture row {row.get('id')}",
        )
        try:
            source = row["source"].encode("utf-8", errors="strict")
        except (AttributeError, UnicodeEncodeError) as error:
            raise CheckError(f"Pin fixture row {row.get('id')} is not valid UTF-8 source") from error
        if (
            hashlib.sha256(source).hexdigest() != row["source_sha256"]
            or len(source) != row["source_bytes"]
            or row.get("pin_status") != "Accepted"
            or row.get("pin_root_kind") != row["pin_ast"].get("kind")
        ):
            raise CheckError(f"Pin fixture row {row['id']} source or status binding is invalid")
        normalizer.SourceSpanProjector.validate_pin_def_field_schema(row["pin_ast"], "call-block-full-ast-v1")
        normalizer.SourceSpanProjector.validate_pin_ast_field_schema(row["pin_ast"], "generic-types-v2")
        count, _ = _walk_pin_ast(row["pin_ast"], source, normalizer)
        if count != row["pin_node_count"]:
            raise CheckError(f"Pin AST node count disagrees for {row['id']}")
        total_nodes += count
        total_source_bytes += len(source)
    if total_nodes != 55 or total_source_bytes != 410:
        raise CheckError("Pin fixture aggregate AST/source counts changed")
    return fixture, normalizer, actual_sha


def _walk_candidate_raw(root: Any) -> tuple[int, list[int]]:
    refs: list[int] = []

    def visit(node: Any, path: str) -> None:
        if not isinstance(node, dict):
            raise CheckError(f"candidate raw node at {path} is not an object")
        ref = node.get("ref")
        if type(ref) is not int or ref < 0:
            raise CheckError(f"candidate raw node at {path} has an invalid ref")
        refs.append(ref)
        children = node.get("children")
        if not isinstance(children, list):
            raise CheckError(f"candidate raw node at {path} has no ordered children list")
        for index, child in enumerate(children):
            visit(child, f"{path}.children[{index}]")

    visit(root, "$")
    if len(set(refs)) != len(refs) or sorted(refs) != list(range(len(refs))):
        raise CheckError("candidate raw refs must be unique and dense from zero")
    # These are parser arena indices. Parents are often appended after their
    # children, so the wire traversal order is not a valid ref-order contract.
    return len(refs), sorted(refs)


def _load_closure_helper() -> Any:
    helper_path = ROOT / "tools/candidate/compare_source_closure.py"
    return _load_module("_top_level_path_receiver_compare_source_closure", helper_path)


def _project_one(
    source: bytes,
    raw_tree: dict[str, Any],
    adapter: Any,
    base: Any,
) -> dict[str, Any]:
    try:
        return adapter.project_candidate_tree(source, raw_tree, profile=PROFILE)
    except adapter.ProjectionError as error:
        raise CheckError(str(error)) from error


def _require_detected_mutation(
    label: str,
    source: bytes,
    mutated_root: dict[str, Any],
    expected_ast: dict[str, Any],
    adapter: Any,
    base: Any,
) -> None:
    try:
        result = _project_one(source, mutated_root, adapter, base)
    except CheckError:
        return
    if base.first_difference(result["ast"], expected_ast) is None:
        raise CheckError(f"adversarial candidate mutation was not detected: {label}")


def _require_profile_denied(
    label: str, source: bytes, root: dict[str, Any], selected_profile: Any, adapter: Any
) -> None:
    try:
        adapter.project_candidate_tree(source, root, profile=selected_profile)
    except adapter.ProjectionError:
        return
    raise CheckError(f"profile selector attack was not detected: {label}")


def _run_mutation_guards(
    fixture: dict[str, Any],
    candidate_by_id: dict[str, dict[str, Any]],
    adapter: Any,
    base: Any,
) -> int:
    rows = {row["id"]: row for row in fixture["rows"]}
    source = rows["two-owner-same-name-positive"]["source"].encode("utf-8")
    original = candidate_by_id["two-owner-same-name-positive"]["candidate_ast"]["root"]
    attacks: list[tuple[str, Any]] = []

    def mutate(path: tuple[int, ...], function: Any) -> Any:
        result = copy.deepcopy(original)
        node = result
        for child_index in path:
            node = node["children"][child_index]
        function(node)
        return result

    def set_field(path: tuple[int, ...], field: str, value: Any) -> Any:
        return mutate(path, lambda node: node.__setitem__(field, value))

    # The isolated shape must detect declaration flags, altered owner/member
    # source anchors, edge reordering, non-measured call forms, and ref aliasing.
    attacks = [
        ("abstract-class-flag", set_field((0,), "is_abstract", True)),
        ("struct-class-flag", set_field((0,), "is_struct", True)),
        ("global-owner-path", set_field((0, 0), "path_is_absolute", True)),
        ("class-path-body-edge-swap", mutate((0,), lambda node: node["children"].reverse())),
        ("nominal-body-path-flag", set_field((0, 1), "path_is_absolute", True)),
        ("nominal-body-struct-flag", set_field((0, 1), "is_struct", True)),
        ("nominal-body-abstract-flag", set_field((0, 1), "is_abstract", True)),
        ("nominal-body-extra-metadata", set_field((0, 1), "unexpected", False)),
        ("collapsed-descendant-abstract-flag", set_field((0, 1, 0), "is_abstract", True)),
        ("source-gap-class-start", mutate((1,), lambda node: node["span"].__setitem__(0, node["span"][0] + 1))),
        ("root-end-shortened", mutate((), lambda node: node["span"].__setitem__(1, node["span"][1] - 1))),
        ("nominal-body-end-shortened", mutate((0, 1), lambda node: node["span"].__setitem__(1, node["span"][1] - 1))),
        ("receiver-call-direct-form", set_field((2, 0), "call_form", "ParenthesizedDirect")),
        (
            "receiver-call-name-anchor",
            mutate((2, 0), lambda node: node["name_span"].__setitem__(0, node["name_span"][0] + 1)),
        ),
        ("nominal-child-order", mutate((), lambda node: node["children"].reverse())),
        ("duplicate-ref", set_field((2, 0, 0), "ref", 0)),
    ]
    for label, root in attacks:
        _require_detected_mutation(label, source, root, rows["two-owner-same-name-positive"]["pin_ast"], adapter, base)

    for label, selector in (
        ("missing-profile", None),
        ("unknown-profile", "not-a-reviewed-profile"),
        ("historical-profile", "generic-types-v2"),
        ("mixed-profile", (PROFILE, "generic-types-v2")),
    ):
        _require_profile_denied(label, source, original, selector, adapter)

    scalar_row = rows["scalar-parser-control"]
    scalar_source = scalar_row["source"].encode("utf-8")
    scalar_root = candidate_by_id["scalar-parser-control"]["candidate_ast"]["root"]
    scalar_attacks = [
        ("scalar-non-plus", lambda node: node.__setitem__("name", "-")),
        ("scalar-extra-child", lambda node: node["children"].append(copy.deepcopy(node["children"][0]))),
    ]
    for label, change in scalar_attacks:
        root = copy.deepcopy(scalar_root)
        change(root)
        _require_detected_mutation(label, scalar_source, root, scalar_row["pin_ast"], adapter, base)
    return len(attacks) + len(scalar_attacks) + 4


def check_candidate(
    fixture: dict[str, Any],
    fixture_sha: str,
    normalizer: Any,
    candidate_path: Path,
    manifest_path: Path,
    selected_profile: str,
) -> dict[str, Any]:
    if selected_profile != PROFILE:
        raise CheckError(f"explicit profile {PROFILE!r} is required")
    adapter_path = ROOT / "tools/candidate/source_span_top_level_path_receiver_call_pin_normalizer.py"
    if not adapter_path.is_file():
        raise CheckError("candidate projection adapter is unavailable")
    adapter = _load_module("_top_level_path_receiver_candidate_adapter", adapter_path)
    if adapter.BASE_NORMALIZER_SHA256 != BASE_NORMALIZER_SHA256:
        raise CheckError("isolated adapter is not bound to the reviewed current normalizer")
    closure_helper = _load_closure_helper()
    manifest = _read_json(manifest_path, "current source manifest")
    try:
        closure_helper.validate_manifest_document(manifest, profile=SOURCE_PROFILE)
        closure_helper.verify_current_inputs(manifest, ROOT, profile=SOURCE_PROFILE)
    except Exception as error:
        raise CheckError(f"current source manifest did not validate: {error}") from error

    candidate = _read_json(candidate_path, "candidate result")
    _exact_keys(
        candidate,
        {"schema", "profile", "candidate", "pin_fixture_sha256", "source_manifest_profile", "source_manifest_sha256", "cases"},
        "candidate result",
    )
    if (
        type(candidate.get("schema")) is not int
        or candidate.get("schema") != 1
        or candidate.get("profile") != CAPTURE_PROFILE
        or candidate.get("candidate") != "AdamasV2"
        or candidate.get("pin_fixture_sha256") != fixture_sha
        or candidate.get("source_manifest_profile") != SOURCE_PROFILE
        or candidate.get("source_manifest_sha256") != manifest["manifest_sha256"]
    ):
        raise CheckError("candidate result is not bound to this fixture and current source manifest")
    cases = candidate.get("cases")
    if not isinstance(cases, list) or len(cases) != len(EXPECTED_CASES):
        raise CheckError("candidate result must contain exactly the five ordered fixture rows")
    fixture_rows = fixture["rows"]
    candidate_by_id: dict[str, dict[str, Any]] = {}
    for index, (expected, actual) in enumerate(zip(fixture_rows, cases)):
        _exact_keys(
            actual,
            {"id", "source_sha256", "source_bytes", "candidate_status", "diagnostic", "candidate_ast"},
            f"candidate row {index}",
        )
        if (
            actual.get("id") != expected["id"]
            or actual.get("source_sha256") != expected["source_sha256"]
            or actual.get("source_bytes") != expected["source_bytes"]
            or actual.get("candidate_status") != "Complete"
            or actual.get("diagnostic") is not None
        ):
            raise CheckError(f"candidate status/source row differs from the measured fixture: {expected['id']}")
        candidate_ast = actual.get("candidate_ast")
        if not isinstance(candidate_ast, dict):
            raise CheckError(f"Complete candidate row has no raw AST: {expected['id']}")
        _exact_keys(candidate_ast, {"source_sha256", "node_count", "root"}, f"candidate AST {expected['id']}")
        source = expected["source"].encode("utf-8")
        if candidate_ast.get("source_sha256") != expected["source_sha256"]:
            raise CheckError(f"candidate AST source hash differs for {expected['id']}")
        raw_count, raw_refs = _walk_candidate_raw(candidate_ast.get("root"))
        if type(candidate_ast.get("node_count")) is not int or candidate_ast["node_count"] != raw_count:
            raise CheckError(f"candidate raw AST node count differs for {expected['id']}")
        projected = _project_one(source, candidate_ast["root"], adapter, normalizer)
        if projected["candidate_refs_seen"] != raw_count or projected["candidate_ref_ids"] != raw_refs:
            raise CheckError(f"projector did not account for every dense candidate ref in {expected['id']}")
        difference = normalizer.first_difference(projected["ast"], expected["pin_ast"])
        if difference is not None:
            raise CheckError(f"AST mismatch for {expected['id']}: {difference}")
        if projected["projected_node_count"] != expected["pin_node_count"]:
            raise CheckError(f"projected Pin node count differs for {expected['id']}")
        candidate_by_id[expected["id"]] = actual

    mutation_count = _run_mutation_guards(fixture, candidate_by_id, adapter, normalizer)
    return {
        "profile": PROFILE,
        "source_manifest_profile": SOURCE_PROFILE,
        "source_manifest_sha256": manifest["manifest_sha256"],
        "pin_fixture_sha256": fixture_sha,
        "complete_ast_pairs": len(cases),
        "pin_ast_nodes": sum(row["pin_node_count"] for row in fixture_rows),
        "candidate_raw_refs": sum(row["candidate_ast"]["node_count"] for row in cases),
        "mutation_attacks_detected": mutation_count,
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--fixture", type=Path, default=FIXTURE_PATH)
    parser.add_argument("--fixture-only", action="store_true")
    parser.add_argument("--candidate-result", type=Path)
    parser.add_argument("--source-manifest", type=Path)
    parser.add_argument("--profile", choices=(PROFILE,))
    args = parser.parse_args()
    try:
        fixture, normalizer, fixture_sha = load_and_validate_fixture(args.fixture)
        if args.fixture_only:
            print(json.dumps({
                "fixture_only": True,
                "profile": PROFILE,
                "pin_fixture_sha256": fixture_sha,
                "rows": len(fixture["rows"]),
                "pin_ast_nodes": fixture["counts"]["pin_nodes"],
                "source_bytes": fixture["counts"]["source_bytes"],
                "candidate_parity_checked": False,
            }, sort_keys=True))
            return 0
        if args.candidate_result is None or args.source_manifest is None or args.profile is None:
            raise CheckError("candidate mode requires --candidate-result, --source-manifest, and --profile")
        result = check_candidate(
            fixture,
            fixture_sha,
            normalizer,
            args.candidate_result,
            args.source_manifest,
            args.profile,
        )
        print(json.dumps(result, sort_keys=True))
        return 0
    except (CheckError, OSError, ValueError, TypeError) as error:
        print(f"top-level Path receiver-call projection check failed: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
