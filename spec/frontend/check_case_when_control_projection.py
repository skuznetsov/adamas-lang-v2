#!/usr/bin/env python3
"""Compare Case-control candidate trees with the explicit pinned AST roster."""

from __future__ import annotations

import argparse
import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import tempfile
import sys
from typing import Any, Callable


ROOT = Path(__file__).resolve().parents[2]
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
PROVENANCE_PATH = ROOT / "spec/frontend/fixtures/case_when_control_full_ast_provenance.json"
FIXTURE_DIRECTORY = ROOT / "spec/frontend/fixtures/parser_source_span_case_when_control"
EXPECTED_NAMES = (
    "if_singleton_then_case",
    "unless_singleton_then_case",
    "if_expressions_then_case_siblings",
    "unless_expressions_then_case_siblings",
    "nested_if_unless_case",
    "nested_unless_if_case",
    "case_arm_nested_control_case",
    "case_else_nested_unless_case",
    "module_if_then_case",
    "if_case_assignment_subject_binding",
)
CASE_SCHEMA = "case-when-full-ast-v1"
CASE_CONTROL_SCHEMA = "case-when-control-full-ast-v1"
FULL_SCHEMA = "call-block-full-ast-v1"


def _load_normalizer():
    name = "_adamas_case_when_control_projection_normalizer"
    module = sys.modules.get(name)
    if module is not None:
        return module
    spec = importlib.util.spec_from_file_location(name, NORMALIZER_PATH)
    if spec is None or spec.loader is None:
        raise RuntimeError("cannot load the source-span pin normalizer")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(name, None)
        raise
    return module


def _walk_pin(node: Any):
    if isinstance(node, dict):
        yield node
        children = node.get("children")
        if isinstance(children, list):
            for edge in children:
                if isinstance(edge, dict):
                    yield from _walk_pin(edge.get("node"))


def _walk_candidate(node: Any):
    if isinstance(node, dict):
        yield node
        children = node.get("children")
        if isinstance(children, list):
            for child in children:
                if isinstance(child, dict):
                    yield from _walk_candidate(child)


def _find_one(nodes: list[dict[str, Any]], kind: str, label: str) -> dict[str, Any]:
    matches = [node for node in nodes if node.get("kind") == kind]
    if not matches:
        raise AssertionError(f"{label} contains no {kind} node")
    return matches[0]


def _load_provenance(path: Path) -> dict[str, Any]:
    if path.resolve() != PROVENANCE_PATH.resolve():
        raise ValueError(f"provenance path must be {PROVENANCE_PATH}")
    value = json.loads(path.read_text())
    selectors = value.get("selectors")
    if selectors != {
        "case_schema": CASE_SCHEMA,
        "case_control_schema": CASE_CONTROL_SCHEMA,
        "def_field_schema": FULL_SCHEMA,
        "ast_field_schema": FULL_SCHEMA,
    }:
        raise ValueError("provenance selectors do not match the explicit Case-control profile")
    if value.get("selector_status") not in {"IMPLEMENTED_UNVERIFIED", "VERIFIED"}:
        raise ValueError("provenance has an unknown implementation/verification state")
    if value.get("fixture_count") != len(EXPECTED_NAMES) or value.get("pin_node_count") != 228:
        raise ValueError("provenance fixture roster cardinality changed")
    rows = value.get("fixtures")
    if not isinstance(rows, list) or tuple(row.get("name") for row in rows) != EXPECTED_NAMES:
        raise ValueError("provenance fixture order changed")
    for row in rows:
        fixture_path = ROOT / row["fixture_path"]
        expected_path = FIXTURE_DIRECTORY / f"parser_source_span_case_when_control_{row['name']}.json"
        if fixture_path.resolve() != expected_path.resolve():
            raise ValueError(f"provenance fixture path differs for {row['name']}")
        raw = fixture_path.read_bytes()
        fixture = json.loads(raw)
        source = fixture["source"].encode("utf-8")
        if hashlib.sha256(raw).hexdigest() != row["fixture_sha256"]:
            raise ValueError(f"fixture bytes changed for {row['name']}")
        if hashlib.sha256(source).hexdigest() != row["source_sha256"]:
            raise ValueError(f"fixture source changed for {row['name']}")
        if fixture.get("source_sha256") != row["source_sha256"]:
            raise ValueError(f"fixture source digest is inconsistent for {row['name']}")
        if fixture.get("pin", {}).get("node_count") != row["pin_node_count"]:
            raise ValueError(f"fixture pin node count changed for {row['name']}")
    return value


def _selectors(args: argparse.Namespace) -> dict[str, str]:
    return {
        "case_schema": args.case_schema,
        "case_control_schema": args.case_control_schema,
        "def_field_schema": args.def_field_schema,
        "ast_field_schema": args.ast_field_schema,
    }


def _rejects_pin_audit_mutations(normalizer: Any, fixture_path: Path) -> int:
    fixture = json.loads(fixture_path.read_text())
    base = fixture["pin"]["ast"]
    fields_node = next(node for node in _walk_pin(base) if node.get("kind") == "Crystal::If")
    original_fields = copy.deepcopy(fields_node["fields"])
    expected = {
        "has_else": False,
        "else_location": None,
        "end_keyword_at_end_location": True,
        "ternary": False,
    }
    if original_fields != expected:
        raise AssertionError("first fixture no longer has the exact Case-control If audit fields")
    normalizer.SourceSpanProjector.validate_pin_ast_field_schema(
        base, FULL_SCHEMA, case_control_schema=CASE_CONTROL_SCHEMA
    )
    controls = 0
    for key, value in (("has_else", True), ("end_keyword_at_end_location", False), ("unmeasured", False)):
        mutated = copy.deepcopy(base)
        target = next(node for node in _walk_pin(mutated) if node.get("kind") == "Crystal::If")
        target["fields"][key] = value
        try:
            normalizer.SourceSpanProjector.validate_pin_ast_field_schema(
                mutated, FULL_SCHEMA, case_control_schema=CASE_CONTROL_SCHEMA
            )
        except normalizer.ProjectionError:
            controls += 1
        else:
            raise AssertionError(f"pin audit mutation was accepted: {key}")
    return controls


def _common(ref: int, kind: str, span: list[int], children: list[dict[str, Any]]) -> dict[str, Any]:
    return {
        "ref": ref,
        "kind": kind,
        "span": span,
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": children,
    }


def _no_case_semicolon_control(normalizer: Any) -> None:
    source = b"if x\n  a; b\nend"
    condition = _common(1, "Var", [3, 4], [])
    condition["name"] = "x"
    first = _common(3, "Var", [7, 8], [])
    first["name"] = "a"
    second = _common(4, "Var", [10, 11], [])
    second["name"] = "b"
    then = _common(2, "Expressions", [7, 11], [first, second])
    nop = _common(5, "Nop", [12, 12], [])
    raw = _common(0, "If", [0, 15], [condition, then, nop])
    raw["end_span"] = [12, 15]
    projector = normalizer.SourceSpanProjector(
        source,
        def_field_schema=FULL_SCHEMA,
        ast_field_schema=FULL_SCHEMA,
        case_schema=CASE_SCHEMA,
        case_control_schema=CASE_CONTROL_SCHEMA,
    )
    if normalizer._case_control_has_case_on_then_path(raw):
        raise AssertionError("no-Case semicolon control was classified as a Case path")
    projected = projector.emit(raw, context="method-statement", case_control_scope=True)
    if projected.node["fields"] != {
        "has_else": False,
        "else_location": None,
        "end_keyword_at_end_location": True,
        "ternary": False,
    }:
        raise AssertionError("no-Case control changed its established audit output")

    legacy_projected = normalizer.SourceSpanProjector(
        source,
        def_field_schema=FULL_SCHEMA,
        ast_field_schema=FULL_SCHEMA,
        case_schema=CASE_SCHEMA,
    ).emit(copy.deepcopy(raw), context="method-statement")
    if legacy_projected.node["fields"] != {"ternary": False, "else_location": None}:
        raise AssertionError("the omitted Case-control selector changed its prior If field shape")

    malformed = copy.deepcopy(raw)
    malformed["end_span"] = [True, 15]
    try:
        normalizer.SourceSpanProjector(
            source,
            def_field_schema=FULL_SCHEMA,
            ast_field_schema=FULL_SCHEMA,
            case_schema=CASE_SCHEMA,
            case_control_schema=CASE_CONTROL_SCHEMA,
        ).emit(malformed, context="method-statement", case_control_scope=True)
    except normalizer.ProjectionError:
        return
    raise AssertionError("a bool-valued end_span was accepted as an integer span")


def _expect_reject(
    normalizer: Any,
    candidate: dict[str, Any],
    fixture_path: Path,
    selectors: dict[str, str],
    mutate: Callable[[dict[str, Any]], None],
    label: str,
    temp_dir: Path,
) -> str:
    mutated = copy.deepcopy(candidate)
    mutate(mutated)
    fixture = json.loads(fixture_path.read_text())
    source = fixture["source"].encode("utf-8")
    row = mutated.get("cases", [{}])[0]
    tree = row.get("tree") if isinstance(row, dict) else None
    root = tree.get("root") if isinstance(tree, dict) else None
    if not isinstance(root, dict):
        raise AssertionError(f"mutant construction lost its candidate root: {label}")
    try:
        normalizer.SourceSpanProjector(
            source,
            def_field_schema=selectors["def_field_schema"],
            ast_field_schema=selectors["ast_field_schema"],
            case_schema=selectors["case_schema"],
            case_control_schema=selectors["case_control_schema"],
        ).project(root)
    except normalizer.ProjectionError as error:
        return f"{label}: {error}"
    raise AssertionError(f"candidate mutation reached projection without a structural rejection: {label}")


def _rejects_case_context(normalizer: Any, case: dict[str, Any], source: bytes, selectors: dict[str, str]) -> list[str]:
    rejected: list[str] = []
    for context, scoped, label in (
        ("expression", True, "condition/value context"),
        ("method-statement", False, "unscoped receiver-equivalent context"),
        ("method-block-statement", True, "CallBlock context"),
    ):
        projector = normalizer.SourceSpanProjector(
            source,
            def_field_schema=selectors["def_field_schema"],
            ast_field_schema=selectors["ast_field_schema"],
            case_schema=selectors["case_schema"],
            case_control_schema=selectors["case_control_schema"],
        )
        try:
            projector.emit(copy.deepcopy(case), context=context, case_control_scope=scoped)
        except normalizer.ProjectionError as error:
            rejected.append(f"{label}: {error}")
        else:
            raise AssertionError(f"Case escaped its direct nominal-method owner at {label}")
    return rejected


def _find_case_if(root: dict[str, Any]) -> tuple[dict[str, Any], dict[str, Any]]:
    nodes = list(_walk_candidate(root))
    helper = normalizer_helper()
    for node in nodes:
        if node.get("kind") == "If" and len(node.get("children", [])) == 3:
            if helper.has_case_on_then_path(node):
                return node, _find_one(list(_walk_candidate(node["children"][1])), "Case", "If then branch")
    raise AssertionError("first projection wire has no If-to-Case then path")


def normalizer_helper():
    return _load_normalizer()._case_control_module()


def _mutation_controls(
    normalizer: Any,
    first_wire: Path,
    first_fixture: Path,
    assignment_wire: Path,
    assignment_fixture: Path,
    selectors: dict[str, str],
) -> tuple[int, list[str]]:
    candidate = json.loads(first_wire.read_text())
    row = candidate["cases"][0]
    root = row["tree"]["root"]
    control, case = _find_case_if(root)
    count = 0
    rejection_reasons: list[str] = []
    with tempfile.TemporaryDirectory(prefix="case-control-projection-") as temp:
        temp_dir = Path(temp)

        def remove_end(raw: dict[str, Any]) -> None:
            _find_case_if(raw["cases"][0]["tree"]["root"])[0].pop("end_span")

        def forge_end(raw: dict[str, Any]) -> None:
            target = _find_case_if(raw["cases"][0]["tree"]["root"])[0]
            target["end_span"][0] += 1

        def add_explicit_else(raw: dict[str, Any]) -> None:
            target = _find_case_if(raw["cases"][0]["tree"]["root"])[0]
            target["children"][2]["kind"] = "ElseArm"

        def put_case_in_condition(raw: dict[str, Any]) -> None:
            target, source_case = _find_case_if(raw["cases"][0]["tree"]["root"])
            target["children"][0] = copy.deepcopy(source_case)

        def wrap_method(raw: dict[str, Any]) -> None:
            candidate_root = raw["cases"][0]["tree"]["root"]
            nodes = list(_walk_candidate(candidate_root))
            body = _find_one(nodes, "NominalBody", "candidate root")
            method_index = next(
                (index for index, child in enumerate(body["children"]) if child.get("kind") == "MethodDef"),
                None,
            )
            if method_index is None:
                raise AssertionError("first wire has no direct nominal MethodDef")
            method = body["children"][method_index]
            wrapper = _common(raw["cases"][0]["tree"]["node_count"], "VisibilityModifier", method["span"], [method])
            wrapper["visibility"] = "Private"
            body["children"][method_index] = wrapper
            raw["cases"][0]["tree"]["node_count"] += 1

        for mutate, label in (
            (remove_end, "missing-end-span"),
            (forge_end, "wrong-end-span"),
            (add_explicit_else, "explicit-else"),
            (put_case_in_condition, "case-in-condition"),
            (wrap_method, "visibility-wrapped-method"),
        ):
            rejection_reasons.append(
                _expect_reject(normalizer, candidate, first_fixture, selectors, mutate, label, temp_dir)
            )
            count += 1

        assignment_candidate = json.loads(assignment_wire.read_text())
        assignment_root = assignment_candidate["cases"][0]["tree"]["root"]
        assignment_case = _find_one(list(_walk_candidate(assignment_root)), "Case", "assignment fixture")

        def put_case_in_assignment_value(raw: dict[str, Any]) -> None:
            root_node = raw["cases"][0]["tree"]["root"]
            subject_case = _find_one(list(_walk_candidate(root_node)), "Case", "assignment fixture")
            subject_assign = next(
                (child for child in subject_case.get("children", []) if child.get("kind") == "Assign"),
                None,
            )
            if subject_assign is None or len(subject_assign.get("children", [])) != 2:
                raise AssertionError("assignment-subject fixture no longer has an Assign subject")
            subject_assign["children"][1] = copy.deepcopy(subject_case)

        rejection_reasons.append(
            _expect_reject(
                normalizer, assignment_candidate, assignment_fixture, selectors,
                put_case_in_assignment_value, "case-in-assignment-value", temp_dir,
            )
        )
        count += 1

        # These are context guards, separate from malformed-candidate topology
        # mutations above. An expression edge, an unscoped (receiver-equivalent)
        # method statement, or a CallBlock cannot mint the private capability.
        fixture = json.loads(first_fixture.read_text())
        source = fixture["source"].encode("utf-8")
        rejection_reasons.extend(_rejects_case_context(normalizer, case, source, selectors))
        count += 3

        # The same candidate controls remain supported under an outer nominal
        # visibility wrapper. This is a topology-only check; the fixture does
        # not contain source bytes for the synthetic wrapper token.
        outer_wrapper = _common(
            row["tree"]["node_count"], "VisibilityModifier", root["span"], [copy.deepcopy(root)]
        )
        outer_wrapper["visibility"] = "Private"
        projected = normalizer.SourceSpanProjector(
            source,
            def_field_schema=selectors["def_field_schema"],
            ast_field_schema=selectors["ast_field_schema"],
            case_schema=selectors["case_schema"],
            case_control_schema=selectors["case_control_schema"],
        ).project(outer_wrapper)
        if projected["ast"]["kind"] != "Crystal::VisibilityModifier":
            raise AssertionError("outer nominal visibility wrapper did not project")
        if not any(node.get("kind") == "Crystal::Case" for node in _walk_pin(projected["ast"])):
            raise AssertionError("outer nominal visibility wrapper lost nested Case projection")
        count += 1

    return count, rejection_reasons


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--provenance", type=Path, required=True)
    parser.add_argument("--case-schema", required=True, choices=(CASE_SCHEMA,))
    parser.add_argument("--case-control-schema", required=True, choices=(CASE_CONTROL_SCHEMA,))
    parser.add_argument("--def-field-schema", required=True, choices=(FULL_SCHEMA,))
    parser.add_argument("--ast-field-schema", required=True, choices=(FULL_SCHEMA,))
    parser.add_argument("--pair", nargs=2, action="append", required=True, metavar=("WIRE", "FIXTURE"))
    args = parser.parse_args()
    try:
        provenance = _load_provenance(args.provenance)
    except (OSError, KeyError, TypeError, ValueError) as error:
        parser.error(str(error))
    if len(args.pair) != len(EXPECTED_NAMES):
        parser.error(f"exactly {len(EXPECTED_NAMES)} ordered --pair entries are required")

    normalizer = _load_normalizer()
    selectors = _selectors(args)
    total_nodes = 0
    total_cases = 0
    total_whens = 0
    first_wire: Path | None = None
    assignment_wire: Path | None = None
    for index, (name, pair) in enumerate(zip(EXPECTED_NAMES, args.pair, strict=True)):
        wire = Path(pair[0])
        fixture_path = Path(pair[1])
        expected = FIXTURE_DIRECTORY / f"parser_source_span_case_when_control_{name}.json"
        if fixture_path.resolve() != expected.resolve():
            parser.error(f"fixture order/path mismatch for {name}: expected {expected}")
        result = normalizer.compare_files(wire, fixture_path, **selectors)
        fixture = json.loads(fixture_path.read_text())
        if result["projected_node_count"] != fixture["pin"]["node_count"]:
            raise AssertionError(f"pin node count mismatch for {name}")
        total_nodes += result["projected_node_count"]
        for node in _walk_pin(result["ast"]):
            total_cases += node.get("kind") == "Crystal::Case"
            total_whens += node.get("kind") == "Crystal::When"
        if first_wire is None:
            first_wire = wire
        if name == "if_case_assignment_subject_binding":
            assignment_wire = wire

    if total_nodes != 228:
        raise AssertionError(f"pin node roster differs: expected 228, got {total_nodes}")
    if first_wire is None or assignment_wire is None:
        raise AssertionError("ordered Case-control candidate roster is incomplete")

    field_mutations = _rejects_pin_audit_mutations(normalizer, Path(args.pair[0][1]))
    _no_case_semicolon_control(normalizer)
    selectors_rejected = 0
    try:
        normalizer.SourceSpanProjector(
            b"", def_field_schema=FULL_SCHEMA, ast_field_schema=FULL_SCHEMA,
            case_schema=None, case_control_schema=CASE_CONTROL_SCHEMA,
        )
    except normalizer.ProjectionError:
        selectors_rejected += 1
    else:
        raise AssertionError("Case-control selector without Case selector was accepted")
    mutation_count, rejection_reasons = _mutation_controls(
        normalizer,
        first_wire,
        Path(args.pair[0][1]),
        assignment_wire,
        Path(args.pair[9][1]),
        selectors,
    )
    if provenance["pin_node_count"] != total_nodes:
        raise AssertionError("provenance pin node total differs from projected fixtures")
    print(
        "Case-control projection passed: "
        f"10 full-AST fixtures; {total_nodes} pin nodes; {total_cases} Crystal::Case; "
        f"{total_whens} Crystal::When; {mutation_count} candidate/topology controls; "
        f"{field_mutations} audit-field mutations; no-Case semicolon/default fields preserved; "
        f"{selectors_rejected} selector guard; rejection reasons={rejection_reasons}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
