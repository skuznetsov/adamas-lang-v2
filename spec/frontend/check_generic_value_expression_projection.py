#!/usr/bin/env python3
"""Check the explicitly selected GenericApplication value projection."""
from __future__ import annotations

import argparse
import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import sys
import tempfile
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
FIXTURE_DIR = ROOT / "spec/frontend/fixtures/generic_value_expression"
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
spec = importlib.util.spec_from_file_location("source_span_pin_normalizer", NORMALIZER_PATH)
if spec is None or spec.loader is None:
    raise SystemExit("cannot load SourceSpan pin normalizer")
normalizer = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = normalizer
spec.loader.exec_module(normalizer)

PROJECTION_PATH = ROOT / "tools/candidate/source_span_generic_value_projection.py"
projection_spec = importlib.util.spec_from_file_location("source_span_generic_value_projection", PROJECTION_PATH)
if projection_spec is None or projection_spec.loader is None:
    raise SystemExit("cannot load GenericApplication projection guards")
projection = importlib.util.module_from_spec(projection_spec)
sys.modules[projection_spec.name] = projection
projection_spec.loader.exec_module(projection)

SELECTED = {
    "profile": "source-span",
    "def_field_schema": "call-block-full-ast-v1",
    "ast_field_schema": "generic-types-v2",
    "generic_value_schema": "generic-value-v1",
}
ANNOTATION_CONTROL = "annotation_only_control.json"
LOWERCASE_CONTROL = "lowercase_call_control.json"
CONTROL_FIXTURES = {ANNOTATION_CONTROL, LOWERCASE_CONTROL}


def fail(message: str) -> None:
    raise AssertionError(message)


def require(condition: bool, message: str) -> None:
    if not condition:
        fail(message)


def find_nodes(node: dict[str, Any], kind: str) -> list[dict[str, Any]]:
    found = [node] if node.get("kind") == kind else []
    for child in node.get("children", []):
        found.extend(find_nodes(child, kind))
    return found


def count_pin_nodes(node: dict[str, Any]) -> int:
    return 1 + sum(
        count_pin_nodes(child["node"])
        for child in node.get("children", [])
        if isinstance(child, dict) and isinstance(child.get("node"), dict)
    )


def expect_projection_rejection(
    label: str,
    source: bytes,
    root: dict[str, Any],
    expected_fragment: str,
) -> None:
    projector = normalizer.SourceSpanProjector(source, **SELECTED)
    try:
        projector.project(root)
    except normalizer.ProjectionError as error:
        if expected_fragment not in str(error):
            fail(f"{label}: expected error containing {expected_fragment!r}, got {str(error)!r}")
    except Exception as error:  # setup failures are not evidence for the guard
        fail(f"{label}: unexpected {type(error).__name__}: {error}")
    else:
        fail(f"{label}: forged projection was accepted")


def expect_compare_rejection(
    label: str,
    wire_path: Path,
    fixture_path: Path,
    selectors: dict[str, Any],
    expected_fragment: str,
) -> None:
    try:
        normalizer.compare_files(wire_path, fixture_path, **selectors)
    except normalizer.ProjectionError as error:
        if expected_fragment not in str(error):
            fail(f"{label}: expected error containing {expected_fragment!r}, got {str(error)!r}")
    except Exception as error:
        fail(f"{label}: unexpected {type(error).__name__}: {error}")
    else:
        fail(f"{label}: invalid selector/wire was accepted")


def verify_fixture_identity(
    fixture_path: Path,
    manifest_rows: dict[str, dict[str, Any]],
    pin_manifest: dict[str, Any],
    capture_root: Path,
) -> dict[str, Any]:
    raw = fixture_path.read_bytes()
    fixture = json.loads(raw)
    row = manifest_rows.get(fixture_path.name)
    require(row is not None, f"{fixture_path.name}: absent from Pin capture manifest")
    require(hashlib.sha256(raw).hexdigest() == row["fixture_sha256"],
            f"{fixture_path.name}: fixture digest differs from the Pin manifest")
    source = fixture["source"].encode("utf-8")
    require(hashlib.sha256(source).hexdigest() == fixture["source_sha256"],
            f"{fixture_path.name}: source digest mismatch")
    require(len(source) == row["source_bytes"],
            f"{fixture_path.name}: source byte count mismatch")
    require(fixture.get("schema") == 1 and fixture.get("profile") == "source-span",
            f"{fixture_path.name}: fixture is not in the canonical source-span projection envelope")
    pin = fixture.get("pin")
    require(isinstance(pin, dict), f"{fixture_path.name}: missing canonical Pin AST metadata")
    require(pin_manifest.get("version") == "1.21.1",
            f"{fixture_path.name}: manifest does not identify Crystal 1.21.1")
    require(pin.get("commit") == pin_manifest.get("commit") == "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef",
            f"{fixture_path.name}: unexpected Pin source commit")
    require(pin.get("compiler_sha256") == pin_manifest.get("binary_sha256"),
            f"{fixture_path.name}: canonical fixture compiler digest differs from the Pin manifest")
    require(pin.get("parse_mode") == "Normal" and pin.get("parse_status") == "accepted",
            f"{fixture_path.name}: canonical Pin parse metadata is not accepted/Normal")
    row = manifest_rows[fixture_path.name]
    capture = row.get("capture", {})
    require(row.get("pin_capture_profile") == "source-span-full-file-pin-ast-v1"
            and capture.get("capture_profile") == row.get("pin_capture_profile"),
            f"{fixture_path.name}: raw Pin capture profile was not preserved in manifest metadata")
    require(pin_manifest.get("tree") == "730a7bb495489de56f9d9681e2f6fbcf86d64794",
            f"{fixture_path.name}: unexpected Pin source tree")
    require(capture.get("status") == "complete" and capture.get("exit_code") == 0,
            f"{fixture_path.name}: Pin capture did not report Complete/exit 0")
    require(capture.get("child_reaped") is True and capture.get("group_absent_at_return") is True,
            f"{fixture_path.name}: Pin supervisor lifecycle was not closed")
    require(capture.get("eof_checked") is True, f"{fixture_path.name}: Pin capture omitted EOF confirmation")
    require(pin.get("node_count") == row["pin_node_count"],
            f"{fixture_path.name}: Pin node-count lineage mismatch")
    require(count_pin_nodes(pin["ast"]) == pin["node_count"],
            f"{fixture_path.name}: canonical Pin AST node count differs from its captured count")
    require(pin["ast"].get("kind") == pin.get("root_kind") == row["root_kind"],
            f"{fixture_path.name}: Pin root kind mismatch")
    require(capture.get("raw_capture_envelope_sha256") == row["pin_raw_sha256"]
            == row.get("pin_capture_raw_envelope_sha256"),
            f"{fixture_path.name}: raw Pin output digest mismatch")
    require(capture.get("supervisor_receipt_sha256") == row["supervisor_receipt_sha256"],
            f"{fixture_path.name}: supervisor receipt digest mismatch")
    raw_stdout = capture_root / "steps" / capture["capture_id"] / "stdout.bin"
    receipt = Path(capture.get(
        "supervisor_receipt",
        capture_root / "steps" / capture["capture_id"] / "step-result.json",
    ))
    require(raw_stdout.is_file(), f"{fixture_path.name}: archived raw Pin stdout is missing")
    raw_bytes = raw_stdout.read_bytes()
    require(hashlib.sha256(raw_bytes).hexdigest() == row["pin_raw_sha256"],
            f"{fixture_path.name}: archived raw Pin stdout differs from the manifest digest")
    require(receipt.is_file() and hashlib.sha256(receipt.read_bytes()).hexdigest() == row["supervisor_receipt_sha256"],
            f"{fixture_path.name}: archived Pin supervisor receipt differs from the manifest digest")
    raw_capture = json.loads(raw_bytes)
    require(raw_capture.get("schema") == 1
            and raw_capture.get("profile") == "source-span-full-file-pin-ast-v1",
            f"{fixture_path.name}: archived raw Pin envelope profile/schema mismatch")
    require(raw_capture.get("source_sha256") == fixture["source_sha256"] == row["source_sha256"]
            and raw_capture.get("source_bytes") == len(source) == row["source_bytes"],
            f"{fixture_path.name}: raw Pin source identity differs from the canonical fixture")
    require(raw_capture.get("root_kind") == pin.get("root_kind") == row["root_kind"]
            and raw_capture.get("node_count") == pin.get("node_count") == row["pin_node_count"],
            f"{fixture_path.name}: raw Pin root/count differs from the canonical fixture")
    require(raw_capture.get("ast") == pin.get("ast"),
            f"{fixture_path.name}: packaged canonical AST differs from the exact raw Pin AST")
    raw_pin = raw_capture.get("pin", {})
    require(raw_pin.get("version") == pin_manifest.get("version")
            and raw_pin.get("commit") == pin_manifest.get("commit")
            and raw_pin.get("tree") == pin_manifest.get("tree")
            and raw_pin.get("parse_mode") == "Normal"
            and raw_pin.get("eof_checked") is True,
            f"{fixture_path.name}: raw Pin compiler/parse identity differs from its canonical manifest")
    return fixture


def check_wire(
    wire_path: Path,
    fixture_path: Path,
    *,
    selected: bool,
) -> dict[str, Any]:
    wire = json.loads(wire_path.read_bytes())
    fixture = json.loads(fixture_path.read_bytes())
    if selected:
        # Projection fixtures use the established source-span envelope; raw
        # capture profile/digests remain independently bound in the manifest.
        selectors = {name: value for name, value in SELECTED.items() if name != "profile"}
        require(wire.get("generic_value_schema") == "generic-value-v1",
                f"{wire_path.name}: selected candidate wire lacks generic-value-v1 header")
    else:
        selectors = {
            "def_field_schema": "call-block-full-ast-v1",
            "ast_field_schema": "generic-types-v2",
        }
        require("generic_value_schema" not in wire,
                f"{wire_path.name}: default candidate wire changed by the opt-in selector")
    result = normalizer.compare_files(wire_path, fixture_path, **selectors)
    require(result["projected_node_count"] == fixture["pin"]["node_count"],
            f"{wire_path.name}: projected Pin node count differs")
    root = wire["cases"][0]["tree"]["root"]
    generic_applications = find_nodes(root, "GenericApplication")
    if fixture_path.name == LOWERCASE_CONTROL:
        require(not generic_applications, "lowercase items(String) control became GenericApplication")
        require(find_nodes(root, "Call"), "lowercase items(String) control lost its ordinary Call")
    elif fixture_path.name == ANNOTATION_CONTROL:
        require(not generic_applications, "annotation-only control became GenericApplication")
        require(find_nodes(root, "GenericType"), "annotation-only control lost its GenericType")
    elif selected:
        require(generic_applications, f"{fixture_path.name}: candidate omitted GenericApplication")
    return {
        "fixture": fixture_path.name,
        "wire_sha256": hashlib.sha256(wire_path.read_bytes()).hexdigest(),
        "fixture_sha256": hashlib.sha256(fixture_path.read_bytes()).hexdigest(),
        "pin_nodes": result["projected_node_count"],
        "candidate_refs": result["candidate_refs_seen"],
        "generic_applications": len(generic_applications),
        "selected": selected,
    }


def check_mutations(selected_wire_path: Path, fixture_path: Path) -> list[str]:
    wire = json.loads(selected_wire_path.read_text())
    fixture = json.loads(fixture_path.read_text())
    source = fixture["source"].encode("utf-8")
    root = wire["cases"][0]["tree"]["root"]
    apps = find_nodes(root, "GenericApplication")
    require(apps, f"{fixture_path.name}: cannot run application mutation checks")
    mutations: list[str] = []

    # Value applications may not masquerade as type-only GenericType nodes.
    wrong_value_kind = copy.deepcopy(root)
    find_nodes(wrong_value_kind, "GenericApplication")[0]["kind"] = "GenericType"
    expect_projection_rejection(
        "GenericType-in-value", source, wrong_value_kind, "GenericType",
    )
    mutations.append("GenericType-in-value")

    # GenericApplication cannot be used as one of another application's type children.
    wrong_type_kind = copy.deepcopy(root)
    wrong_type_app = find_nodes(wrong_type_kind, "GenericApplication")[0]
    wrong_type_app["children"][1]["kind"] = "GenericApplication"
    expect_projection_rejection(
        "GenericApplication-in-type", source, wrong_type_kind,
        "GenericApplication arguments must be ordered",
    )
    mutations.append("GenericApplication-in-type")

    # The outer application base is a relative Path; toggling the absolute bit is rejected.
    absolute_base = copy.deepcopy(root)
    find_nodes(absolute_base, "GenericApplication")[0]["children"][0]["path_is_absolute"] = True
    expect_projection_rejection(
        "absolute-application-base", source, absolute_base, "requires one relative Path base",
    )
    mutations.append("absolute-application-base")

    # A changed source envelope cannot reuse the capture's type/delimiter layout.
    moved_span = copy.deepcopy(root)
    span = find_nodes(moved_span, "GenericApplication")[0]["span"]
    span[0] += 1
    expect_projection_rejection(
        "application-source-span-mutation", source, moved_span,
        "exact generic delimiters",
    )
    mutations.append("application-source-span-mutation")

    # Root plans are single-call certificates and cannot survive project/reset.
    reusable_projector = normalizer.SourceSpanProjector(source, **SELECTED)
    reused_root = copy.deepcopy(root)
    first_projection = reusable_projector.project(reused_root)
    require(reusable_projector._generic_value_projection_plan is None,
            "GenericApplication owner plan leaked after the first root projection")
    second_root = copy.deepcopy(root)
    next_ref = max(reusable_projector.seen_refs, default=-1) + 100

    def rekey_raw_refs(node: Any) -> None:
        nonlocal next_ref
        if isinstance(node, dict):
            if type(node.get("ref")) is int:
                node["ref"] = next_ref
                next_ref += 1
            for child in node.values():
                rekey_raw_refs(child)
        elif isinstance(node, list):
            for child in node:
                rekey_raw_refs(child)

    rekey_raw_refs(second_root)
    second_projection = reusable_projector.project(second_root)

    def without_emitted_ids(value: Any) -> Any:
        if isinstance(value, dict):
            return {
                key: without_emitted_ids(child)
                for key, child in value.items()
                if key not in {"id", "candidate_ref_ids"}
            }
        if isinstance(value, list):
            return [without_emitted_ids(child) for child in value]
        return value

    require(
        without_emitted_ids(first_projection["ast"])
        == without_emitted_ids(second_projection["ast"]),
            "reusing a projector for an equivalent re-referenced root changed its projection")
    require(reusable_projector._generic_value_projection_plan is None,
            "GenericApplication owner plan leaked after root reuse")
    mutations.append("root-reuse-and-plan-reset")

    # Direct emission without a complete-root owner certificate must fail closed.
    direct_projector = normalizer.SourceSpanProjector(source, **SELECTED)
    try:
        direct_projector.emit(copy.deepcopy(apps[0]), context="method-statement")
    except normalizer.ProjectionError as error:
        require("exact source-authenticated value owner and context" in str(error),
                f"direct emit failed for an unrelated reason: {error}")
    else:
        fail("direct GenericApplication emit without a complete-root plan was accepted")
    mutations.append("direct-emit-without-complete-root")

    # A local or ivar assignment is admitted only with the exact captured Var/InstanceVariable LHS.
    assignment_fixture = next(
        (FIXTURE_DIR / name for name in ("local_assignment_rhs.json", "ivar_assignment_rhs.json")
         if (FIXTURE_DIR / name).is_file()),
        None,
    )
    if assignment_fixture is not None:
        assignment_wire = selected_wire_path.parent / assignment_fixture.with_suffix(".json").name
        assignment_root = json.loads(assignment_wire.read_text())["cases"][0]["tree"]["root"]
        assignment_source = json.loads(assignment_fixture.read_text())["source"].encode("utf-8")
        assign = find_nodes(assignment_root, "Assign")[0]
        wrong_lhs = copy.deepcopy(assignment_root)
        find_nodes(wrong_lhs, "Assign")[0]["children"][0]["kind"] = "Path"
        expect_projection_rejection(
            "wrong-assignment-lhs", assignment_source, wrong_lhs,
            "outside the authenticated MethodBody",
        )
        mutations.append("wrong-assignment-lhs")

    # Annotation GenericType is not a value owner; changing only its kind may
    # not route the same syntax through the new method-value capability.
    annotation_fixture = FIXTURE_DIR / ANNOTATION_CONTROL
    annotation_wire = selected_wire_path.parent / ANNOTATION_CONTROL
    annotation_root = json.loads(annotation_wire.read_text())["cases"][0]["tree"]["root"]
    annotation_source = json.loads(annotation_fixture.read_text())["source"].encode("utf-8")
    annotation_as_value = copy.deepcopy(annotation_root)
    generic_types = find_nodes(annotation_as_value, "GenericType")
    require(generic_types, "annotation control has no GenericType to relocate")
    generic_types[0]["kind"] = "GenericApplication"
    expect_projection_rejection(
        "annotation-relocation-to-value", annotation_source, annotation_as_value,
        "outside the authenticated MethodBody",
    )
    mutations.append("annotation-relocation-to-value")

    # The selected wire header is mandatory; omitting selection cannot consume it.
    selected_selectors = dict(SELECTED)
    with tempfile.TemporaryDirectory(prefix="generic-value-wire-mutants-") as directory:
        temp_root = Path(directory)
        missing_header = copy.deepcopy(wire)
        missing_header.pop("generic_value_schema", None)
        missing_path = temp_root / "missing-header.json"
        missing_path.write_text(json.dumps(missing_header))
        expect_compare_rejection(
            "missing-selector-header", missing_path, fixture_path, selected_selectors,
            "candidate wire must declare the selected generic-value-v1 schema",
        )
        mutations.append("missing-selector-header")

        omitted_selection = dict(SELECTED)
        omitted_selection.pop("generic_value_schema")
        expect_compare_rejection(
            "omitted-selection", selected_wire_path, fixture_path, omitted_selection,
            "requires explicit --generic-value-schema selection",
        )
        mutations.append("omitted-selection")

    # Selector identity and composition are closed in the helper and public projector API.
    try:
        projection.validate_selector(
            "generic-value-v0",
            profile="source-span",
            def_field_schema="call-block-full-ast-v1",
            ast_field_schema="generic-types-v2",
            other_selectors={},
        )
    except projection.GenericValueProjectionError as error:
        require("unknown GenericApplication projection schema" in str(error),
                f"unknown selector failed for an unrelated reason: {error}")
    else:
        fail("unknown GenericApplication selector was accepted")
    mutations.append("unknown-selector")

    try:
        normalizer.SourceSpanProjector(
            source,
            **SELECTED,
            tuple_literal_schema="tuple-full-ast-v1",
        )
    except normalizer.ProjectionError as error:
        require("without other owner selectors" in str(error),
                f"mixed selector failed for an unrelated reason: {error}")
    else:
        fail("generic-value-v1 composed with tuple-full-ast-v1")
    mutations.append("mixed-selector")

    expect_compare_rejection(
        "mixed-selector-through-compare-files",
        selected_wire_path,
        fixture_path,
        {**SELECTED, "tuple_literal_schema": "tuple-full-ast-v1"},
        "without other owner selectors",
    )
    mutations.append("mixed-selector-through-compare-files")

    for profile in ("source-span-full-file-pin-ast-v1", "invented-profile"):
        mutated_fixture = copy.deepcopy(fixture)
        mutated_fixture["profile"] = profile
        with tempfile.TemporaryDirectory(prefix="generic-value-profile-mutant-") as directory:
            bad_fixture = Path(directory) / "profile-mutant.json"
            bad_fixture.write_text(json.dumps(mutated_fixture))
            expect_compare_rejection(
                f"fixture-profile-{profile}",
                selected_wire_path,
                bad_fixture,
                dict(SELECTED),
                "explicit projection profile does not match the raw fixture profile",
            )
        mutations.append(f"fixture-profile-{profile}")

    expect_compare_rejection(
        "unknown-selector-through-compare-files",
        selected_wire_path,
        fixture_path,
        {**SELECTED, "generic_value_schema": "generic-value-v0"},
        "unknown GenericApplication projection schema",
    )
    mutations.append("unknown-selector-through-compare-files")

    # CallWithBlock composition is selected only through the per-root app plan,
    # the exact direct body/assignment context, and one block-owned statement.
    block_fixture = FIXTURE_DIR / "local_assignment_receiver_block.json"
    block_wire = selected_wire_path.parent / block_fixture.name
    block_root = json.loads(block_wire.read_text())["cases"][0]["tree"]["root"]
    block_source = json.loads(block_fixture.read_text())["source"].encode("utf-8")
    cwb = find_nodes(block_root, "CallWithBlock")[0]
    block = find_nodes(cwb, "Block")[0]
    block_projector = normalizer.SourceSpanProjector(block_source, **SELECTED)
    block_plan = projection.build_owner_plan(block_projector, block_root)
    require(block_plan.authenticates_call_with_block(
        block_root, cwb, "method-block-assign-value",
    ), "assignment CallWithBlock is missing its exact owner certificate")
    require(not block_plan.authenticates_call_with_block(
        block_root, cwb, "method-statement",
    ), "assignment CallWithBlock was authenticated at the wrong owner context")
    mutations.append("assignment-call-block-owner-context")

    wrong_context_projector = normalizer.SourceSpanProjector(block_source, **SELECTED)
    wrong_context_projector._generic_value_projection_plan = block_plan
    wrong_context_projector._active_projection_root = block_root
    try:
        normalizer._project_call_with_block(
            wrong_context_projector, cwb, "method-statement",
        )
    except normalizer.ProjectionError as error:
        require("exact authenticated MethodBody owner" in str(error),
                f"moved CallWithBlock failed for an unrelated reason: {error}")
    else:
        fail("assignment CallWithBlock was accepted after moving it to a method statement")
    mutations.append("moved-call-block-owner")

    unrelated_projector = normalizer.SourceSpanProjector(source, **SELECTED)
    unrelated_plan = projection.build_owner_plan(unrelated_projector, root)
    unrelated_projector._generic_value_projection_plan = unrelated_plan
    unrelated_projector._active_projection_root = root
    require(not unrelated_plan.authenticates_call_with_block(
        root, cwb, "method-block-assign-value",
    ), "unrelated CallWithBlock crossed complete-root identity")
    try:
        normalizer._project_call_with_block(
            unrelated_projector, cwb, "method-block-assign-value",
        )
    except normalizer.ProjectionError as error:
        require("exact authenticated MethodBody owner" in str(error),
                f"unrelated CallWithBlock failed for an unrelated reason: {error}")
    else:
        fail("CallWithBlock from another complete root was accepted")
    mutations.append("unrelated-call-block")

    metadata_mutation = copy.deepcopy(block_root)
    find_nodes(metadata_mutation, "Block")[0]["block_parameters"] = []
    expect_projection_rejection(
        "call-block-parameter-metadata", block_source, metadata_mutation,
        "exact measured receiver Call and Block children",
    )
    mutations.append("call-block-parameter-metadata")

    planless_projector = normalizer.SourceSpanProjector(block_source, **SELECTED)
    planless_projector._active_projection_root = block_root
    try:
        normalizer._project_call_with_block(planless_projector, cwb, "method-block-assign-value")
    except normalizer.ProjectionError as error:
        require("exact authenticated MethodBody owner" in str(error),
                f"planless CallWithBlock failed for an unrelated reason: {error}")
    else:
        fail("CallWithBlock projection without a complete-root plan was accepted")
    mutations.append("planless-call-block")
    return mutations


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("selected_wire_dir", type=Path)
    parser.add_argument("--default-wire-dir", type=Path, required=True)
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()

    manifest = json.loads((FIXTURE_DIR / "capture-manifest.json").read_text())
    require(manifest.get("schema") == "generic-value-expression-fixture-manifest-v1",
            "unsupported Pin manifest schema")
    require(manifest.get("pin", {}).get("version") == "1.21.1", "manifest is not pinned Crystal 1.21.1")
    require(manifest.get("fixture_profile") == "source-span",
            "manifest does not identify the canonical source-span projection fixture envelope")
    rows = {row["fixture"]: row for row in manifest["rows"]}
    fixture_paths = sorted(FIXTURE_DIR.glob("*.json"))
    fixture_paths = [path for path in fixture_paths if path.name != "capture-manifest.json"]
    require(set(rows) == {path.name for path in fixture_paths}, "Pin manifest/fixture roster differs")
    selected_fixture_paths = fixture_paths
    require(len(selected_fixture_paths) == len(fixture_paths),
            "selected GenericApplication fixture roster differs from the Pin fixture roster")

    results = []
    for fixture_path in selected_fixture_paths:
        fixture = verify_fixture_identity(
            fixture_path,
            rows,
            manifest["pin"],
            Path(manifest["capture_root"]),
        )
        selected_wire = args.selected_wire_dir / fixture_path.name
        if not selected_wire.is_file():
            fail(f"missing selected candidate wire: {selected_wire}")
        results.append(check_wire(selected_wire, fixture_path, selected=True))

    for control_name in (ANNOTATION_CONTROL, LOWERCASE_CONTROL):
        fixture_path = FIXTURE_DIR / control_name
        default_wire = args.default_wire_dir / control_name
        if not default_wire.is_file():
            fail(f"missing default-mode control wire: {default_wire}")
        results.append(check_wire(default_wire, fixture_path, selected=False))

    mutation_wire = args.selected_wire_dir / "bare_application.json"
    mutations = check_mutations(mutation_wire, FIXTURE_DIR / "bare_application.json")
    report = {
        "schema": 1,
        "selector": "generic-value-v1",
        "pin": manifest["pin"],
        "pin_fixture_count": len(fixture_paths),
        "selected_fixture_count": len(selected_fixture_paths),
        "selected_full_ast_matches": sum(1 for row in results if row["selected"]),
        "selected_pin_ast_node_count": sum(row["pin_nodes"] for row in results if row["selected"]),
        "default_control_matches": sum(1 for row in results if not row["selected"]),
        "guard_checks_passed": mutations,
        "results": results,
    }
    encoded = json.dumps(report, sort_keys=True, indent=2) + "\n"
    if args.report is not None:
        args.report.parent.mkdir(parents=True, exist_ok=True)
        args.report.write_text(encoded)
    print(f"GenericApplication projection passed: {len(selected_fixture_paths)} selected full-AST "
          f"comparisons; {len(CONTROL_FIXTURES)} additional default-mode control comparisons; "
          f"{len(mutations)} guard checks passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
