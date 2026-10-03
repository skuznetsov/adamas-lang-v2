#!/usr/bin/env python3
"""Check the finite SourceSpan projection set for untyped method parameters."""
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
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
FIXTURE_DIR = ROOT / "spec/frontend/fixtures/parser_source_span_untyped_method_parameters"
LABELS = (
    "nominal_untyped_required",
    "nominal_typed_required_control",
    "nominal_untyped_default",
    "nominal_typed_default_control",
    "nominal_mixed_typed_untyped_defaults",
    "default_same_name_unbound",
    "default_prior_parameter_reference",
    "default_forward_parameter_reference",
    "default_outer_local_reference",
    "empty_nominal_signature_control",
    "typed_instance_variable_parameter_control",
)
UNTYPED_LABELS = frozenset({
    "nominal_untyped_required",
    "nominal_untyped_default",
    "nominal_mixed_typed_untyped_defaults",
    "default_same_name_unbound",
    "default_prior_parameter_reference",
    "default_forward_parameter_reference",
    "default_outer_local_reference",
})

spec = importlib.util.spec_from_file_location("source_span_pin_normalizer", NORMALIZER_PATH)
if spec is None or spec.loader is None:
    raise SystemExit("cannot load SourceSpan pin normalizer")
normalizer = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = normalizer
spec.loader.exec_module(normalizer)


def walk_nodes(node: dict[str, Any]):
    yield node
    for child in node.get("children", []):
        yield from walk_nodes(child)


def find_nodes(node: dict[str, Any], kind: str) -> list[dict[str, Any]]:
    return [item for item in walk_nodes(node) if item.get("kind") == kind]


def is_untyped_method_parameter(node: dict[str, Any]) -> bool:
    children = node.get("children", [])
    return node.get("kind") == "MethodParameter" and (
        not children or (len(children) == 1 and children[0].get("kind") == "ParameterDefault")
    )


def must_reject_method_arg(
    source: bytes,
    parameter: dict[str, Any],
    expected: str,
    *,
    def_schema: str,
    ast_schema: str,
) -> None:
    projector = normalizer.SourceSpanProjector(
        source,
        def_field_schema=def_schema,
        ast_field_schema=ast_schema,
    )
    try:
        projector._method_arg(copy.deepcopy(parameter))
    except normalizer.ProjectionError as error:
        if str(error) != expected:
            raise AssertionError(f"wrong method-argument rejection: expected {expected!r}, got {str(error)!r}") from error
    else:
        raise AssertionError(f"method argument accepted mutant; expected {expected!r}")


def must_reject_project(
    source: bytes,
    root: dict[str, Any],
    expected: str,
    *,
    def_schema: str,
    ast_schema: str,
) -> None:
    projector = normalizer.SourceSpanProjector(
        source,
        def_field_schema=def_schema,
        ast_field_schema=ast_schema,
    )
    try:
        projector.project(copy.deepcopy(root))
    except normalizer.ProjectionError as error:
        if str(error) != expected:
            raise AssertionError(f"wrong tree rejection: expected {expected!r}, got {str(error)!r}") from error
    else:
        raise AssertionError(f"candidate tree accepted mutant; expected {expected!r}")


def fixture_label(path: Path) -> str:
    prefix = "parser_source_span_untyped_method_parameters_"
    stem = path.stem
    if not stem.startswith(prefix):
        raise AssertionError(f"unexpected fixture name: {path}")
    return stem[len(prefix):]


def check_pair(
    wire_path: Path,
    fixture_path: Path,
    *,
    label: str,
    def_schema: str,
    ast_schema: str,
) -> dict[str, Any]:
    wire_bytes = wire_path.read_bytes()
    fixture_bytes = fixture_path.read_bytes()
    fixture = json.loads(fixture_bytes)
    if fixture.get("profile") != "source-span":
        raise AssertionError(f"{label}: expected a source-span pin fixture")
    source = fixture["source"].encode("utf-8")
    source_sha256 = hashlib.sha256(source).hexdigest()
    if source_sha256 != fixture.get("source_sha256"):
        raise AssertionError(f"{label}: source bytes disagree with the fixture digest")
    pin = fixture.get("pin", {})
    if pin.get("parse_status") != "accepted" or pin.get("root_kind") != pin.get("ast", {}).get("kind"):
        raise AssertionError(f"{label}: fixture is not the exact accepted pin row")

    result = normalizer.compare_files(
        wire_path,
        fixture_path,
        def_field_schema=def_schema,
        ast_field_schema=ast_schema,
    )
    if result["projected_node_count"] != pin["node_count"]:
        raise AssertionError(f"{label}: projected node count differs from the pin row")
    wire = json.loads(wire_bytes)
    candidate_root = wire["cases"][0]["tree"]["root"]
    untyped = [node for node in find_nodes(candidate_root, "MethodParameter") if is_untyped_method_parameter(node)]
    if label in UNTYPED_LABELS and not untyped:
        raise AssertionError(f"{label}: expected an absent-restriction MethodParameter")
    if label not in UNTYPED_LABELS and untyped:
        raise AssertionError(f"{label}: typed preservation control unexpectedly contains an untyped parameter")

    return {
        "label": label,
        "fixture": str(fixture_path.relative_to(ROOT)),
        "fixture_sha256": hashlib.sha256(fixture_bytes).hexdigest(),
        "wire": str(wire_path),
        "wire_sha256": hashlib.sha256(wire_bytes).hexdigest(),
        "source_sha256": source_sha256,
        "root_kind": pin["root_kind"],
        "pin_nodes": pin["node_count"],
        "candidate_refs": result["candidate_refs_seen"],
        "untyped_parameters": len(untyped),
    }


def run_mutations(pairs: dict[str, tuple[Path, Path]], *, def_schema: str, ast_schema: str) -> dict[str, Any]:
    def load(label: str) -> tuple[dict[str, Any], dict[str, Any], bytes]:
        wire_path, fixture_path = pairs[label]
        wire = json.loads(wire_path.read_text())
        fixture = json.loads(fixture_path.read_text())
        return wire, fixture, fixture["source"].encode("utf-8")

    wire, fixture, source = load("nominal_untyped_required")
    root = wire["cases"][0]["tree"]["root"]
    parameter = find_nodes(root, "MethodParameter")[0]

    wrong_name = copy.deepcopy(parameter)
    wrong_name["name"] = "other"
    must_reject_method_arg(
        source, wrong_name,
        "untyped method parameter name_span must own its exact authored identifier",
        def_schema=def_schema, ast_schema=ast_schema,
    )

    # Preserve an exact source/name correspondence while widening it across a
    # colon and type spelling. Identifier validation must reject the attempt
    # to disguise authored restriction syntax as one identifier token.
    name_start, name_end = parameter["name_span"]
    extension = b" : Int32"
    extended_source = source[:name_end] + extension + source[name_end:]
    extended_name = copy.deepcopy(parameter)
    extended_name["name"] = "value : Int32"
    extended_name["name_span"] = [name_start, name_end + len(extension)]
    extended_name["span"] = [parameter["span"][0], parameter["span"][1] + len(extension)]
    must_reject_method_arg(
        extended_source, extended_name,
        "untyped method parameter name must use valid identifier spelling",
        def_schema=def_schema, ast_schema=ast_schema,
    )

    unicode_source = source[:name_start] + "πvalue?".encode("utf-8") + source[name_end:]
    unicode_parameter = copy.deepcopy(parameter)
    unicode_end = name_start + len("πvalue?".encode("utf-8"))
    unicode_parameter["name"] = "πvalue?"
    unicode_parameter["name_span"] = [name_start, unicode_end]
    unicode_parameter["span"] = [name_start, unicode_end]
    unicode_projector = normalizer.SourceSpanProjector(
        unicode_source,
        def_field_schema=def_schema,
        ast_field_schema=ast_schema,
    )
    unicode_result = unicode_projector._method_arg(unicode_parameter)
    if unicode_result.node["fields"].get("name") != "πvalue?":
        raise AssertionError("Unicode/suffix identifier source-layout control was not preserved")

    typed_wire, _typed_fixture, typed_source = load("nominal_typed_required_control")
    typed_parameter = find_nodes(typed_wire["cases"][0]["tree"]["root"], "MethodParameter")[0]
    dropped_restriction = copy.deepcopy(typed_parameter)
    dropped_restriction["children"] = []
    must_reject_method_arg(
        typed_source, dropped_restriction,
        "untyped method parameter span must cover exactly its name and optional default",
        def_schema=def_schema, ast_schema=ast_schema,
    )

    default_wire, _default_fixture, default_source = load("nominal_untyped_default")
    default_root = default_wire["cases"][0]["tree"]["root"]
    default_parameter = find_nodes(default_root, "MethodParameter")[0]
    wrong_slot = copy.deepcopy(default_parameter)
    wrong_slot["children"][0]["kind"] = "Path"
    must_reject_method_arg(
        default_source, wrong_slot,
        "method parameter must have a source-owned colon before its restriction",
        def_schema=def_schema, ast_schema=ast_schema,
    )

    missing_rhs = copy.deepcopy(default_parameter)
    missing_rhs["children"][0]["children"] = []
    must_reject_method_arg(
        default_source, missing_rhs,
        "ParameterDefault must be a payload-free one-expression wrapper",
        def_schema=def_schema, ast_schema=ast_schema,
    )

    wrapper = default_parameter["children"][0]
    wrapper_start = wrapper["span"][0]
    wrong_equals_source = default_source[:wrapper_start] + b":" + default_source[wrapper_start + 1:]
    must_reject_method_arg(
        wrong_equals_source, default_parameter,
        "ParameterDefault must own one same-line RHS after its exact equals and horizontal gap",
        def_schema=def_schema, ast_schema=ast_schema,
    )

    multiline_source = source[:name_start] + b"\n" + source[name_start + 1:]
    must_reject_project(
        multiline_source, root,
        "an untyped method signature cannot contain CR or LF",
        def_schema=def_schema, ast_schema=ast_schema,
    )

    mixed_wire, _mixed_fixture, mixed_source = load("nominal_mixed_typed_untyped_defaults")
    mixed_root = copy.deepcopy(mixed_wire["cases"][0]["tree"]["root"])
    mixed_parameters = [node for node in find_nodes(mixed_root, "MethodParameter")]
    required_after_default = next(
        node for node in reversed(mixed_parameters)
        if len(node.get("children", [])) == 2 and node["children"][1].get("kind") == "ParameterDefault"
    )
    required_after_default["children"] = required_after_default["children"][:1]
    must_reject_project(
        mixed_source, mixed_root,
        "a required method parameter cannot follow a parameter default",
        def_schema=def_schema, ast_schema=ast_schema,
    )

    outer_wire, _outer_fixture, outer_source = load("default_outer_local_reference")
    outer_root = copy.deepcopy(outer_wire["cases"][0]["tree"]["root"])
    if outer_root.get("kind") != "Expressions" or len(outer_root.get("children", [])) < 2:
        raise AssertionError("outer-local control lost its measured top-level Expressions root")
    first_end = outer_root["children"][0]["span"][1]
    second_start = outer_root["children"][1]["span"][0]
    if first_end >= second_start or outer_source[first_end:second_start] != b"\n":
        raise AssertionError("outer-local witness no longer has the measured newline-only inter-child gap")
    hidden_literal_source = outer_source[:first_end] + b"1" + outer_source[first_end + 1:]
    must_reject_project(
        hidden_literal_source, outer_root,
        "top-level Expressions children must be separated only by admitted syntax trivia",
        def_schema=def_schema, ast_schema=ast_schema,
    )

    # A structurally valid root is not allowed to leave authored source before
    # or after its represented top-level children unowned either.
    outer_root["children"][1]["kind"] = "NumberLiteral"
    must_reject_project(
        outer_source, outer_root,
        "top-level Expressions is outside the outer-local binding and nominal declaration corridor",
        def_schema=def_schema, ast_schema=ast_schema,
    )

    return {
        "rejected_mutants": [
            "name_token_mismatch",
            "widened_name_hides_source_colon_and_type",
            "typed_parameter_restriction_removed",
            "sole_default_wrapper_mistaken_for_restriction",
            "default_wrapper_missing_rhs",
            "default_wrapper_wrong_equals_byte",
            "untyped_signature_contains_newline",
            "required_parameter_after_default",
            "top_level_inter_child_literal_cannot_hide_in_newline_gap",
            "unrelated_top_level_expression",
        ],
        "positive_controls": ["unicode_identifier_with_suffix_source_layout"],
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--pair", action="append", nargs=2, metavar=("WIRE", "FIXTURE"), required=True,
        help="one candidate wire and one of the 11 fixed untyped-parameter pin fixtures",
    )
    parser.add_argument(
        "--source-span-def-schema", choices=("legacy-v1", "shared-types-v1"), required=True,
        help="explicit Crystal::Def field contract for the pin fixture set",
    )
    parser.add_argument(
        "--source-span-ast-schema", choices=("legacy-v1", "shared-types-v1"), required=True,
        help="explicit If/Unless field contract for the pin fixture set",
    )
    args = parser.parse_args()
    if args.source_span_def_schema != "shared-types-v1" or args.source_span_ast_schema != "shared-types-v1":
        raise SystemExit("the untyped-parameter fixture set requires both explicit shared-types-v1 selectors")
    if len(args.pair) != len(LABELS):
        raise SystemExit(f"expected exactly {len(LABELS)} finite fixture pairs")

    pairs: dict[str, tuple[Path, Path]] = {}
    for wire_text, fixture_text in args.pair:
        wire_path = Path(wire_text).resolve()
        fixture_path = Path(fixture_text).resolve()
        if fixture_path.parent != FIXTURE_DIR.resolve():
            raise SystemExit(f"fixture is outside the fixed untyped-parameter set: {fixture_path}")
        label = fixture_label(fixture_path)
        if label not in LABELS or label in pairs:
            raise SystemExit(f"unexpected or duplicate untyped-parameter fixture: {fixture_path}")
        expected_path = FIXTURE_DIR / f"parser_source_span_untyped_method_parameters_{label}.json"
        if fixture_path != expected_path.resolve():
            raise SystemExit(f"fixture path does not match the fixed label {label}")
        pairs[label] = (wire_path, fixture_path)
    if set(pairs) != set(LABELS):
        missing = sorted(set(LABELS) - set(pairs))
        raise SystemExit(f"missing fixed untyped-parameter fixture pairs: {missing}")

    cases = [
        check_pair(
            *pairs[label],
            label=label,
            def_schema=args.source_span_def_schema,
            ast_schema=args.source_span_ast_schema,
        )
        for label in LABELS
    ]
    if sum(case["pin_nodes"] for case in cases) != 81:
        raise AssertionError("the fixed pin fixture set no longer totals the authenticated 81 nodes")
    mutations = run_mutations(
        pairs,
        def_schema=args.source_span_def_schema,
        ast_schema=args.source_span_ast_schema,
    )
    print(json.dumps({
        "verdict": "PASS",
        "schema": {
            "source_span_def": args.source_span_def_schema,
            "source_span_ast": args.source_span_ast_schema,
        },
        "cases": cases,
        "pin_nodes": sum(case["pin_nodes"] for case in cases),
        **mutations,
    }, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
