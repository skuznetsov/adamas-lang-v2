#!/usr/bin/env python3
"""Adversarial checks for source-owned typed method defaults in pin projections."""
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
spec = importlib.util.spec_from_file_location("source_span_pin_normalizer", NORMALIZER_PATH)
if spec is None or spec.loader is None:
    raise SystemExit("cannot load SourceSpan pin normalizer")
normalizer = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = normalizer
spec.loader.exec_module(normalizer)


def find_nodes(node: dict[str, Any], kind: str) -> list[dict[str, Any]]:
    found = [node] if node.get("kind") == kind else []
    for child in node.get("children", []):
        found.extend(find_nodes(child, kind))
    return found


def walk_nodes(node: dict[str, Any]):
    yield node
    for child in node.get("children", []):
        yield from walk_nodes(child)


def path_to_ref(node: dict[str, Any], ref: int) -> list[dict[str, Any]] | None:
    if node.get("ref") == ref:
        return [node]
    for child in node.get("children", []):
        path = path_to_ref(child, ref)
        if path is not None:
            return [node, *path]
    return None


def must_reject_project(source: bytes, root: dict[str, Any], expected: str) -> None:
    projector = normalizer.SourceSpanProjector(source, def_field_schema="shared-types-v1")
    try:
        projector.project(root)
    except normalizer.ProjectionError as error:
        if str(error) != expected:
            raise AssertionError(f"wrong rejection: expected {expected!r}, got {str(error)!r}") from error
    else:
        raise AssertionError(f"projection accepted mutant; expected {expected!r}")


def must_reject_method_arg(source: bytes, parameter: dict[str, Any], expected: str) -> None:
    projector = normalizer.SourceSpanProjector(source, def_field_schema="shared-types-v1")
    try:
        projector._method_arg(parameter)
    except normalizer.ProjectionError as error:
        if str(error) != expected:
            raise AssertionError(f"wrong method-argument rejection: expected {expected!r}, got {str(error)!r}") from error
    else:
        raise AssertionError(f"method argument accepted mutant; expected {expected!r}")


def check_pair(wire_path: Path, fixture_path: Path, *, schema: str) -> dict[str, Any]:
    wire_bytes = wire_path.read_bytes()
    fixture_bytes = fixture_path.read_bytes()
    wire = json.loads(wire_bytes)
    fixture = json.loads(fixture_bytes)
    control = normalizer.compare_files(wire_path, fixture_path, def_field_schema=schema)
    if control["projected_node_count"] != fixture["pin"]["node_count"]:
        raise AssertionError("green control projected an unexpected pin node count")

    tree = wire["cases"][0]["tree"]
    source = fixture["source"].encode("utf-8")
    source_hash = hashlib.sha256(source).hexdigest()
    if tree["source_sha256"] != source_hash or fixture["source_sha256"] != source_hash:
        raise AssertionError("wire/fixture source identity mismatch")
    root = tree["root"]
    result: dict[str, Any] = {
        "fixture": str(fixture_path.relative_to(ROOT)),
        "fixture_sha256": hashlib.sha256(fixture_bytes).hexdigest(),
        "wire": str(wire_path),
        "wire_sha256": hashlib.sha256(wire_bytes).hexdigest(),
        "schema": schema,
        "pin_nodes": control["projected_node_count"],
        "candidate_refs": control["candidate_refs_seen"],
        "mutations": [],
        "positive_controls": [],
        "direct_guard_rejections": [],
    }

    methods = find_nodes(root, "MethodDef")
    wrappers = find_nodes(root, "ParameterDefault")
    if wrappers:
        if len(methods) != 1:
            raise AssertionError("default fixture must have exactly one owning MethodDef")
        method = methods[0]
        parameters = [
            parameter
            for parameter in find_nodes(method, "MethodParameter") + find_nodes(method, "InstanceVariableParameter")
            if len(parameter.get("children", [])) == 2
            and parameter["children"][1].get("kind") == "ParameterDefault"
        ]
        if len(parameters) != len(wrappers):
            raise AssertionError("every ParameterDefault must occupy its owning parameter's second child slot")

        parameter = parameters[0]
        wrapper = parameter["children"][1]
        rhs = wrapper["children"][0]
        default_start, default_end = wrapper["span"]
        rhs_start, _rhs_end = rhs["span"]

        tab_source = source[: rhs_start - 1] + b"\t" + source[rhs_start:]
        if source[rhs_start - 1 : rhs_start] != b" ":
            raise AssertionError("first default fixture lacks a one-byte horizontal-space control")
        normalizer.SourceSpanProjector(tab_source, def_field_schema="shared-types-v1")._method_arg(copy.deepcopy(parameter))
        result["positive_controls"].append("valid_tab_after_equals")

        malformed_cases: list[tuple[str, bytes, dict[str, Any], str]] = []

        mutant = copy.deepcopy(parameter)
        mutant["children"][1]["name"] = "forged"
        malformed_cases.append(("wrapper_unowned_metadata", source, mutant, "ParameterDefault must be a payload-free one-expression wrapper"))

        mutant = copy.deepcopy(parameter)
        mutant["children"][1]["children"] = []
        malformed_cases.append(("wrapper_missing_rhs", source, mutant, "ParameterDefault must be a payload-free one-expression wrapper"))

        mutant = copy.deepcopy(parameter)
        mutant["children"][1]["children"].append(copy.deepcopy(rhs))
        malformed_cases.append(("wrapper_extra_rhs", source, mutant, "ParameterDefault must be a payload-free one-expression wrapper"))

        mutant = copy.deepcopy(parameter)
        mutant["children"][1]["span"][0] += 1
        malformed_cases.append(("wrapper_span_misses_equals", source, mutant, "ParameterDefault must own one same-line RHS after its exact equals and horizontal gap"))

        mutant = copy.deepcopy(parameter)
        mutant["children"][1]["span"][1] -= 1
        malformed_cases.append(("wrapper_span_misses_rhs_end", source, mutant, "ParameterDefault must own one same-line RHS after its exact equals and horizontal gap"))

        if not default_start < rhs_start:
            raise AssertionError("default equals must precede its RHS")
        source_mutant = source[:default_start] + b":" + source[default_start + 1 :]
        malformed_cases.append(("wrapper_wrong_equals_byte", source_mutant, copy.deepcopy(parameter), "ParameterDefault must own one same-line RHS after its exact equals and horizontal gap"))

        if rhs_start <= 0 or source[rhs_start - 1 : rhs_start] not in {b" ", b"\t"}:
            raise AssertionError("default fixture has no horizontal gap byte to mutate")
        source_mutant = source[: rhs_start - 1] + b"\n" + source[rhs_start:]
        malformed_cases.append(("wrapper_vertical_gap", source_mutant, copy.deepcopy(parameter), "ParameterDefault must own one same-line RHS after its exact equals and horizontal gap"))

        # Put a newline inside the wrapper but keep the exact '=' and horizontal
        # gap. This reaches the whole-wrapper same-line guard independently of
        # the parser's own rejection of a multiline default RHS.
        newline_offset = default_end
        if newline_offset >= len(source):
            raise AssertionError("default wrapper has no in-bounds insertion point for multiline mutation")
        source_mutant = source[:newline_offset] + b"\n" + source[newline_offset:]
        mutant = copy.deepcopy(parameter)
        mutant["span"][1] += 1
        mutant["children"][1]["span"][1] += 1
        mutant["children"][1]["children"][0]["span"][1] += 1
        malformed_cases.append(("wrapper_internal_newline", source_mutant, mutant, "ParameterDefault must own one same-line RHS after its exact equals and horizontal gap"))

        mutant = copy.deepcopy(parameter)
        mutant["children"].reverse()
        malformed_cases.append(("wrapper_wrong_parameter_slot", source, mutant, "typed method parameter requires an admitted type restriction, or direct MethodParameter Self"))

        for name, mutant_source, mutant_parameter, expected in malformed_cases:
            must_reject_method_arg(mutant_source, mutant_parameter, expected)
            result["mutations"].append(name)

        standalone = normalizer.SourceSpanProjector(source, def_field_schema="shared-types-v1")
        try:
            standalone.emit(copy.deepcopy(wrapper), context="expression")
        except normalizer.ProjectionError as error:
            expected = "ParameterDefault may only be collapsed by its owning MethodDef"
            if str(error) != expected:
                raise AssertionError(f"wrong detached-wrapper rejection: {error}") from error
        else:
            raise AssertionError("detached ParameterDefault was accepted outside its owning MethodDef")
        result["mutations"].append("wrapper_wrong_owner")

        mutant = copy.deepcopy(root)
        changed_parameter = next(
            parameter
            for parameter in find_nodes(mutant, "MethodParameter") + find_nodes(mutant, "InstanceVariableParameter")
            if len(parameter.get("children", [])) == 2
            and parameter["children"][1].get("kind") == "ParameterDefault"
        )
        changed_parameter["children"][1]["ref"] = changed_parameter["ref"]
        duplicate_ref = changed_parameter["ref"]
        must_reject_project(source, mutant, f"candidate node ref {duplicate_ref} is repeated in the tree")
        result["mutations"].append("wrapper_duplicate_ref")

        # The second parameter is made required by removing only its wrapper.
        # Method-level signature validation should reject before span projection.
        multi_default = next((method for method in methods if len([
            child for child in method.get("children", [])[0].get("children", [])
            if child.get("kind") in {"MethodParameter", "InstanceVariableParameter"}
        ]) >= 2), None)
        if multi_default is not None:
            signature = multi_default["children"][0]
            ordered_parameters = [child for child in signature["children"] if child.get("kind") in {"MethodParameter", "InstanceVariableParameter"}]
            if len(ordered_parameters) >= 2 and len(ordered_parameters[0].get("children", [])) == 2:
                candidate_root = copy.deepcopy(root)
                changed_method = find_nodes(candidate_root, "MethodDef")[0]
                changed_signature = changed_method["children"][0]
                changed_parameters = [child for child in changed_signature["children"] if child.get("kind") in {"MethodParameter", "InstanceVariableParameter"}]
                changed_parameters[1]["children"] = changed_parameters[1]["children"][:1]
                must_reject_project(source, candidate_root, "a required method parameter cannot follow a parameter default")
                result["mutations"].append("required_after_default_signature")

        # A no-result ordinary signature must end at its closing delimiter.
        # Extend only the owned signature span over the following line break
        # to verify that the delimiter boundary remains enforced.
        candidate_root = copy.deepcopy(root)
        changed_method = find_nodes(candidate_root, "MethodDef")[0]
        changed_signature = changed_method["children"][0]
        signature_end = changed_signature["span"][1]
        linebreak = b"\r\n" if source[signature_end : signature_end + 2] == b"\r\n" else source[signature_end : signature_end + 1]
        if linebreak not in {b"\n", b"\r\n"}:
            raise AssertionError("default fixture must have a line break immediately after its method signature")
        changed_signature["span"][1] += len(linebreak)
        must_reject_project(
            source,
            candidate_root,
            "receiver parameter lists require a result, and ordinary lists end at their closing parenthesis",
        )
        result["mutations"].append("default_signature_extends_past_closing_delimiter")
        result["default_parameter_kinds"] = sorted({parameter["kind"] for parameter in parameters})

    if root.get("kind") == "FunctionDef":
        function_parameters = find_nodes(root, "Parameter")
        if not function_parameters:
            raise AssertionError("FunctionDef control has no typed Parameter for owner guard")
        mutant = copy.deepcopy(root)
        function_parameter = find_nodes(mutant, "Parameter")[0]
        fake_default = copy.deepcopy(function_parameter["children"][0])
        fake_default["kind"] = "ParameterDefault"
        fake_default["ref"] = max(node["ref"] for node in walk_nodes(root)) + 1
        function_parameter["children"].append(fake_default)
        must_reject_project(
            source,
            mutant,
            "function Parameter must own exactly one Path/NilableType restriction",
        )
        result["mutations"].append("function_parameter_cannot_own_default")

    nils = find_nodes(root, "NilLiteral")
    if nils:
        nil = nils[0]
        nil_error = "NilLiteral requires an exact source-owned nil token in method expression context and no payload or children"
        for label, mutate in (
            ("nil_unowned_value", lambda node: node.update(value="nil")),
            ("nil_unowned_metadata", lambda node: node.update(name="nil")),
            (
                "nil_forged_child",
                lambda node: node.update(children=[{
                    "ref": max(item["ref"] for item in walk_nodes(root)) + 1,
                    "kind": "Nop",
                    "span": [node["span"][0], node["span"][0]],
                    "path_is_absolute": False,
                    "is_struct": False,
                    "is_abstract": False,
                    "children": [],
                }]),
            ),
        ):
            mutant = copy.deepcopy(root)
            mutate(find_nodes(mutant, "NilLiteral")[0])
            must_reject_project(source, mutant, nil_error)
            result["mutations"].append(label)

        nil_start, nil_end = nil["span"]
        source_mutant = source[:nil_start] + b"Nil" + source[nil_end:]
        must_reject_project(source_mutant, copy.deepcopy(root), nil_error)
        result["mutations"].append("nil_wrong_source_bytes")

        nil_path = path_to_ref(root, nil["ref"])
        if nil_path is None:
            raise AssertionError("NilLiteral must retain its path through the candidate tree")
        in_default_rhs = any(item.get("kind") == "ParameterDefault" for item in nil_path[:-1])
        parent = nil_path[-2] if len(nil_path) > 1 else None
        parent_kind = parent.get("kind") if parent is not None else None
        method_statement = (
            parent_kind == "MethodBody" or
            (parent_kind == "Expressions" and len(nil_path) > 2 and nil_path[-3].get("kind") == "MethodBody")
        )
        nil_context = "method-statement" if method_statement else "expression"
        root_suffix_error = (
            "the final method parameter must be followed by the owned closing parenthesis"
            if in_default_rhs else nil_error
        )
        for suffix, label in ((b"x", "nil_identifier_prefix"), (b"?", "nil_predicate_prefix")):
            source_mutant = source[:nil_end] + suffix + source[nil_end:]
            must_reject_project(source_mutant, copy.deepcopy(root), root_suffix_error)
            result["mutations"].append(label)
            try:
                normalizer.SourceSpanProjector(
                    source_mutant, def_field_schema="shared-types-v1"
                ).emit(copy.deepcopy(nil), context=nil_context)
            except normalizer.ProjectionError as error:
                if str(error) != nil_error:
                    raise AssertionError(f"wrong direct NilLiteral rejection: {error}") from error
            else:
                raise AssertionError(f"direct NilLiteral emission accepted {label}")
            result["direct_guard_rejections"].append(f"{label}_direct_emit")

        projector = normalizer.SourceSpanProjector(source, def_field_schema="shared-types-v1")
        try:
            projector.emit(copy.deepcopy(nil), context="type")
        except normalizer.ProjectionError as error:
            if str(error) != nil_error:
                raise AssertionError(f"wrong NilLiteral context rejection: {error}") from error
        else:
            raise AssertionError("NilLiteral was accepted in a type context")
        result["mutations"].append("nil_wrong_context")

    return result


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--pair", action="append", nargs=2, metavar=("WIRE", "FIXTURE"), required=True,
        help="full-AST candidate wire and matching source-span pin fixture",
    )
    parser.add_argument(
        "--schema", choices=("legacy-v1", "shared-types-v1"), default="shared-types-v1",
        help="explicit pin Crystal::Def field contract for every supplied pair",
    )
    parser.add_argument(
        "--check-legacy-rejection", action="store_true",
        help="require each supplied fixture to reject the legacy-v1 schema",
    )
    args = parser.parse_args()

    cases = [
        check_pair(Path(wire).resolve(), Path(fixture).resolve(), schema=args.schema)
        for wire, fixture in args.pair
    ]
    rejected_mutants = sum(len(case["mutations"]) for case in cases)
    positive_controls = sum(len(case["positive_controls"]) for case in cases)
    default_parameter_kinds = {
        kind
        for case in cases
        for kind in case.get("default_parameter_kinds", [])
    }
    if any(case.get("default_parameter_kinds") for case in cases) and default_parameter_kinds != {
        "MethodParameter", "InstanceVariableParameter"
    }:
        raise AssertionError(f"default parameter owner coverage mismatch: {sorted(default_parameter_kinds)}")
    if args.check_legacy_rejection:
        for wire, fixture in args.pair:
            try:
                normalizer.compare_files(Path(wire).resolve(), Path(fixture).resolve(), def_field_schema="legacy-v1")
            except normalizer.ProjectionError:
                continue
            raise AssertionError(f"legacy-v1 unexpectedly accepted shared-types fixture {fixture}")

    if args.schema == "shared-types-v1" and not cases:
        raise AssertionError("no shared-types fixtures were checked")
    print(json.dumps({
        "verdict": "PASS",
        "cases": cases,
        "rejected_mutants": rejected_mutants,
        "positive_controls": positive_controls,
        "direct_guard_rejections": sum(len(case.get("direct_guard_rejections", [])) for case in cases),
    }, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
