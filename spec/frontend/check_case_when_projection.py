#!/usr/bin/env python3
"""Compare the five measured Case/When candidate trees with pinned full ASTs."""

from __future__ import annotations

import argparse
import copy
import importlib.util
import json
from pathlib import Path
import sys
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
FIXTURE_DIRECTORY = ROOT / "spec/frontend/fixtures/parser_source_span_case_when"
EXPECTED_NAMES = (
    "ordinary_subject_multiple_when_else",
    "ordinary_subject_without_else",
    "assignment_subject_nil_trivia_token",
    "comma_newline_when_conditions",
    "nested_case_then_following_statement",
)
CASE_SCHEMA = "case-when-full-ast-v1"
FULL_SCHEMA = "call-block-full-ast-v1"


def _load_normalizer():
    name = "_adamas_case_when_projection_normalizer"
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


def _walk(node: Any):
    if isinstance(node, dict):
        yield node
        children = node.get("children")
        if isinstance(children, list):
            for child in children:
                if isinstance(child, dict):
                    yield from _walk(child.get("node"))


def _walk_candidate(node: Any):
    if isinstance(node, dict):
        yield node
        children = node.get("children")
        if isinstance(children, list):
            for child in children:
                yield from _walk_candidate(child)


def _find_candidate_case(root: dict[str, Any]) -> dict[str, Any]:
    matches = [node for node in _walk_candidate(root) if node.get("kind") == "Case"]
    if not matches:
        raise AssertionError("candidate tree has no Case node for focused negative controls")
    return matches[0]


def _find_child(raw: dict[str, Any], kind: str) -> dict[str, Any]:
    matches = [child for child in raw.get("children", []) if child.get("kind") == kind]
    if not matches:
        raise AssertionError(f"candidate Case has no {kind} child for focused negative controls")
    return matches[0]


def _must_reject(
    normalizer: Any,
    source: bytes,
    case: dict[str, Any],
    label: str,
    *,
    context: str = "method-statement",
    def_schema: str = FULL_SCHEMA,
    ast_schema: str = FULL_SCHEMA,
    case_schema: str | None = CASE_SCHEMA,
) -> None:
    try:
        projector = normalizer.SourceSpanProjector(
            source,
            def_field_schema=def_schema,
            ast_field_schema=ast_schema,
            case_schema=case_schema,
        )
        projector.emit(copy.deepcopy(case), context=context)
    except normalizer.ProjectionError:
        return
    raise AssertionError(f"negative control was accepted: {label}")


def _mutation_controls(normalizer: Any, candidate_path: Path, fixture: dict[str, Any]) -> int:
    candidate = json.loads(candidate_path.read_text())
    cases = candidate.get("cases")
    if not isinstance(cases, list) or len(cases) != 1 or not isinstance(cases[0], dict):
        raise AssertionError("candidate wire must contain one source-span row")
    tree = cases[0].get("tree")
    if not isinstance(tree, dict) or not isinstance(tree.get("root"), dict):
        raise AssertionError("candidate source-span row has no tree root")
    case = _find_candidate_case(tree["root"])
    source = fixture["source"].encode("utf-8")

    _must_reject(normalizer, source, case, "Case outside a direct statement slot", context="expression")
    _must_reject(normalizer, source, case, "Case without explicit schema", case_schema=None)
    _must_reject(
        normalizer, source, case, "Case without full-AST field schemas",
        def_schema="legacy-v1", ast_schema="legacy-v1",
    )

    mutated = copy.deepcopy(case)
    mutated["unmeasured_payload"] = True
    _must_reject(normalizer, source, mutated, "extra Case metadata")

    mutated = copy.deepcopy(case)
    end_span = mutated.get("end_span")
    if not isinstance(end_span, list) or len(end_span) != 2:
        raise AssertionError("candidate Case does not expose the expected end_span")
    mutated["end_span"] = [end_span[0] + 1, end_span[1] + 1]
    _must_reject(normalizer, source, mutated, "forged Case closing-token span")

    mutated = copy.deepcopy(case)
    if len(mutated.get("children", [])) < 3:
        raise AssertionError("first measured candidate Case must have two WhenArms for order control")
    mutated["children"][1], mutated["children"][2] = mutated["children"][2], mutated["children"][1]
    _must_reject(normalizer, source, mutated, "reordered Case arms")

    mutated = copy.deepcopy(case)
    when_arm = _find_child(mutated, "WhenArm")
    if len(when_arm.get("children", [])) != 2:
        raise AssertionError("candidate WhenArm does not expose its exact two-wrapper layout")
    when_arm["children"][0], when_arm["children"][1] = when_arm["children"][1], when_arm["children"][0]
    _must_reject(normalizer, source, mutated, "reordered WhenArm wrappers")

    mutated = copy.deepcopy(case)
    header = _find_child(_find_child(mutated, "WhenArm"), "WhenHeader")
    header["span"][1] += 1
    _must_reject(normalizer, source, mutated, "WhenHeader span extended beyond its final condition")

    mutated = copy.deepcopy(case)
    body = _find_child(_find_child(mutated, "WhenArm"), "WhenBody")
    body["children"].clear()
    _must_reject(normalizer, source, mutated, "empty WhenBody")

    mutated = copy.deepcopy(case)
    first_arm = _find_child(mutated, "WhenArm")
    first_arm["children"].pop()
    _must_reject(normalizer, source, mutated, "missing WhenBody wrapper")

    mutated = copy.deepcopy(case)
    else_arm = _find_child(mutated, "ElseArm")
    else_arm["name_span"][1] += 1
    _must_reject(normalizer, source, mutated, "ElseArm name span includes non-keyword bytes")

    mutated = copy.deepcopy(case)
    header = _find_child(_find_child(mutated, "WhenArm"), "WhenHeader")
    if len(header.get("children", [])) < 2:
        raise AssertionError("first measured WhenHeader must have multiple conditions for omission control")
    header["children"].pop()
    _must_reject(normalizer, source, mutated, "missing WhenHeader condition")

    mutated = copy.deepcopy(case)
    when_indices = [
        index for index, child in enumerate(mutated.get("children", []))
        if child.get("kind") == "WhenArm"
    ]
    if len(when_indices) < 2:
        raise AssertionError("first measured Case must have multiple WhenArms for omission control")
    mutated["children"].pop(when_indices[-1])
    _must_reject(normalizer, source, mutated, "missing WhenArm")

    mutated = copy.deepcopy(case)
    arms = [child for child in mutated["children"] if child.get("kind") == "WhenArm"]
    if len(arms) < 2:
        raise AssertionError("first measured Case must have multiple WhenArms for body movement control")
    first_body = _find_child(arms[0], "WhenBody")
    second_body = _find_child(arms[1], "WhenBody")
    first_body["children"], second_body["children"] = second_body["children"], first_body["children"]
    _must_reject(normalizer, source, mutated, "WhenBody statements moved across arms")

    mutated = copy.deepcopy(case)
    else_arm = _find_child(mutated, "ElseArm")
    mutated["children"].append(copy.deepcopy(else_arm))
    _must_reject(normalizer, source, mutated, "duplicate final ElseArm")

    mutated = copy.deepcopy(case)
    else_index = next(index for index, child in enumerate(mutated["children"]) if child.get("kind") == "ElseArm")
    mutated["children"].insert(else_index - 1, copy.deepcopy(mutated["children"][else_index]))
    _must_reject(normalizer, source, mutated, "nonfinal ElseArm before a later WhenArm")

    mutated = copy.deepcopy(case)
    arms = [child for child in mutated["children"] if child.get("kind") == "WhenArm"]
    first_statement = _find_child(_find_child(arms[0], "WhenBody"), "NumberLiteral")
    second_body = _find_child(arms[1], "WhenBody")
    second_statement = _find_child(second_body, "NumberLiteral")
    duplicate = copy.deepcopy(second_statement)
    duplicate["ref"] = first_statement["ref"]
    second_body["children"][0] = duplicate
    _must_reject(normalizer, source, mutated, "shared body statement ref across arms")

    mutated = copy.deepcopy(case)
    else_arm = _find_child(mutated, "ElseArm")
    else_arm["span"][1] -= 1
    _must_reject(normalizer, source, mutated, "ElseArm ends before its final direct statement")
    return 18


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--case-schema", required=True, choices=(CASE_SCHEMA,))
    parser.add_argument("--def-field-schema", required=True, choices=(FULL_SCHEMA,))
    parser.add_argument("--ast-field-schema", required=True, choices=(FULL_SCHEMA,))
    parser.add_argument("--pair", nargs=2, action="append", required=True, metavar=("WIRE", "FIXTURE"))
    args = parser.parse_args()
    if len(args.pair) != len(EXPECTED_NAMES):
        parser.error(f"exactly {len(EXPECTED_NAMES)} ordered --pair entries are required")

    normalizer = _load_normalizer()
    total_nodes = 0
    total_wire_refs = 0
    total_cases = 0
    total_whens = 0
    first_candidate: Path | None = None
    first_fixture: dict[str, Any] | None = None
    for name, (wire_arg, fixture_arg) in zip(EXPECTED_NAMES, args.pair, strict=True):
        wire = Path(wire_arg)
        fixture_path = Path(fixture_arg)
        expected_fixture = FIXTURE_DIRECTORY / f"parser_source_span_case_when_{name}.json"
        if fixture_path.resolve() != expected_fixture.resolve():
            parser.error(f"fixture order/path mismatch for {name}: expected {expected_fixture}")
        fixture = json.loads(fixture_path.read_text())
        result = normalizer.compare_files(
            wire,
            fixture_path,
            def_field_schema=args.def_field_schema,
            ast_field_schema=args.ast_field_schema,
            case_schema=args.case_schema,
        )
        total_nodes += result["projected_node_count"]
        total_wire_refs += result["candidate_refs_seen"]
        for node in _walk(result["ast"]):
            total_cases += node.get("kind") == "Crystal::Case"
            total_whens += node.get("kind") == "Crystal::When"
        if first_candidate is None:
            first_candidate = wire
            first_fixture = fixture

    if (total_nodes, total_cases, total_whens) != (79, 6, 9):
        raise AssertionError(
            f"pin roster cardinality differs: nodes={total_nodes} Case={total_cases} When={total_whens}"
        )
    assert first_candidate is not None and first_fixture is not None
    mutation_count = _mutation_controls(normalizer, first_candidate, first_fixture)
    print(
        "Case/When projection passed: "
        f"5 full-AST fixtures; {total_nodes} pin nodes; {total_wire_refs} candidate refs; "
        f"{total_cases} Crystal::Case; {total_whens} Crystal::When; "
        f"{mutation_count} scoped rejection controls"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
