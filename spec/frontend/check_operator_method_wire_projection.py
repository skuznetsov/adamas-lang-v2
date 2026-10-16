#!/usr/bin/env python3
"""Check source-owned method parameter spans on real Complete candidate wires."""
from __future__ import annotations

import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import sys


ROOT = Path(__file__).resolve().parents[2]
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
spec = importlib.util.spec_from_file_location("source_span_pin_normalizer", NORMALIZER_PATH)
if spec is None or spec.loader is None:
    raise SystemExit("cannot load SourceSpan pin normalizer")
normalizer = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = normalizer
spec.loader.exec_module(normalizer)


def find_nodes(node: dict, kind: str) -> list[dict]:
    found = [node] if node.get("kind") == kind else []
    for child in node.get("children", []):
        found.extend(find_nodes(child, kind))
    return found


def find_projected_nodes(node: dict, kind: str) -> list[dict]:
    found = [node] if node.get("kind") == kind else []
    for child in node.get("children", []):
        found.extend(find_projected_nodes(child["node"], kind))
    return found


def must_reject(source: bytes, root: dict, expected: str) -> None:
    projector = normalizer.SourceSpanProjector(source)
    try:
        projector.project(root)
    except normalizer.ProjectionError as error:
        if str(error) != expected:
            raise AssertionError(f"wrong rejection: {error}") from error
    else:
        raise AssertionError(f"projection accepted mutant; expected {expected}")


def check_pair(wire_path: Path, fixture_path: Path) -> dict:
    wire_bytes = wire_path.read_bytes()
    fixture_bytes = fixture_path.read_bytes()
    wire = json.loads(wire_bytes)
    fixture = json.loads(fixture_bytes)
    control = normalizer.compare_files(wire_path, fixture_path)
    if control["projected_node_count"] != fixture["pin"]["node_count"]:
        raise AssertionError("green control projected an unexpected pin node count")

    tree = wire["cases"][0]["tree"]
    source = fixture["source"].encode("utf-8")
    source_hash = hashlib.sha256(source).hexdigest()
    if tree["source_sha256"] != source_hash or fixture["source_sha256"] != source_hash:
        raise AssertionError("wire/fixture source identity mismatch")
    root = tree["root"]
    methods = find_nodes(root, "MethodDef")
    if len(methods) != 1:
        raise AssertionError("expected exactly one MethodDef in the Complete wire")
    method = methods[0]
    projected_root = normalizer.SourceSpanProjector(source).project(root)["ast"]
    self_results = [
        child
        for signature in find_nodes(root, "MethodSignature")
        for child in signature.get("children", [])
        if child.get("kind") == "SelfType"
    ]
    projected_self_results = [
        edge["node"]
        for projected_method in find_projected_nodes(projected_root, "Crystal::Def")
        for edge in projected_method.get("children", [])
        if edge.get("edge") == "return_type" and edge.get("node", {}).get("kind") == "Crystal::Self"
    ]
    if len(projected_self_results) != len(self_results):
        raise AssertionError("SelfType method results must project as the exact Crystal::Self result node")
    mutations = []

    operator_names = {"==", "!=", "<", "<=", ">", ">="}
    if method.get("name") in operator_names:
        mutant = copy.deepcopy(root)
        find_nodes(mutant, "MethodDef")[0]["name_span"][1] -= 1
        must_reject(
            source,
            mutant,
            "MethodDef name_span must cover its complete authored identifier or supported operator",
        )
        mutations.append("shortened_operator_name_span")

        other_names = {"==": "!=", "!=": "==", "<": ">", "<=": ">=", ">": "<", ">=": "<="}
        mutant = copy.deepcopy(root)
        changed_method = find_nodes(mutant, "MethodDef")[0]
        changed_method["name"] = other_names[changed_method["name"]]
        must_reject(
            source,
            mutant,
            "MethodDef name_span must cover its complete authored identifier or supported operator",
        )
        mutations.append("mismatched_operator_spelling")

    parameters = find_nodes(root, "MethodParameter")
    if parameters:
        mutant = copy.deepcopy(root)
        changed_parameter = find_nodes(mutant, "MethodParameter")[0]
        if changed_parameter["span"][1] == changed_parameter["name_span"][1]:
            raise AssertionError("frozen parameter span does not include its restriction")
        changed_parameter["span"][1] = changed_parameter["name_span"][1]
        # Parameter-list delimiter ownership runs before the local full-span
        # check, so the earliest rejection depends on whether this is final.
        shortened_span_rejection = (
            "method parameters must be separated by a same-line comma"
            if len(parameters) > 1
            else "the final method parameter must be followed by the owned closing parenthesis"
        )
        must_reject(
            source,
            mutant,
            shortened_span_rejection,
        )
        mutations.append("shortened_method_parameter_span")

        for parameter in parameters:
            restriction = parameter["children"][0]
            restriction_start = restriction["span"][0]
            comment_offset = restriction_start - 1
            if source[comment_offset : comment_offset + 1] != b" ":
                raise AssertionError("frozen parameter has no horizontal-space clipped-comment mutation site")
            clipped_source = source[:comment_offset] + b"#" + source[comment_offset + 1 :]
            must_reject(
                clipped_source,
                copy.deepcopy(root),
                # The inserted line comment consumes the owning close token,
                # so complete-source delimiter validation is the first guard.
                "NamedCallSourceIndexUnavailable at $source: named-call source has an unmatched delimiter",
            )
            mutations.append(f"{restriction['kind']}_clipped_comment")

    self_nodes = find_nodes(root, "SelfType")
    self_parameter_nodes = [
        restriction
        for parameter in find_nodes(root, "MethodParameter")
        for restriction in parameter.get("children", [])
        if restriction.get("kind") == "SelfType"
    ]
    if self_nodes:
        self_mutations = [
            ("SelfType_wrong_value", lambda node: node.update(value="Self")),
            ("SelfType_unowned_end_span", lambda node: node.update(end_span=list(node["span"]))),
            ("SelfType_name_payload", lambda node: node.update(name="self")),
            ("SelfType_name_span_payload", lambda node: node.update(name_span=list(node["span"]))),
            ("SelfType_call_form_payload", lambda node: node.update(call_form="Implicit")),
            ("SelfType_integer_payload", lambda node: node.update(integer_literal={"kind": "Decimal"})),
            ("SelfType_absolute_path_flag", lambda node: node.update(path_is_absolute=True)),
            ("SelfType_struct_flag", lambda node: node.update(is_struct=True)),
            ("SelfType_abstract_flag", lambda node: node.update(is_abstract=True)),
            ("SelfType_child_payload", lambda node: node.update(children=[{"kind": "Nop"}])),
        ]
        for mutation_name, mutate in self_mutations:
            mutant = copy.deepcopy(root)
            mutate(find_nodes(mutant, "SelfType")[0])
            must_reject(
                source,
                mutant,
                "SelfType is only admitted as an exact method result or direct parameter restriction leaf",
            )
            mutations.append(mutation_name)

        self_node = self_nodes[0]
        for role in ("type", "expression", "method-statement"):
            projector = normalizer.SourceSpanProjector(source)
            try:
                projector.emit(copy.deepcopy(self_node), context=role)
            except normalizer.ProjectionError as error:
                expected = "SelfType is only admitted as an exact method result or direct parameter restriction leaf"
                if str(error) != expected:
                    raise AssertionError(f"wrong Self {role} rejection: {error}") from error
            else:
                raise AssertionError(f"SelfType was admitted in {role} context")
            mutations.append(f"SelfType_wrong_{role}_context")

        if self_parameter_nodes:
            projector = normalizer.SourceSpanProjector(source)
            try:
                projector.emit(copy.deepcopy(method), context="visibility-method")
            except normalizer.ProjectionError as error:
                expected = "Self parameter requires a direct nominal MethodDef owner"
                if str(error) != expected:
                    raise AssertionError(f"wrong Self owner-context rejection: {error}") from error
            else:
                raise AssertionError("visibility-method context accepted a Self parameter")
            mutations.append("Self_parameter_wrong_method_owner_context")

            mutant = copy.deepcopy(root)
            self_parameter = next(
                (
                    parameter
                    for parameter in find_nodes(mutant, "MethodParameter")
                    if len(parameter.get("children", [])) == 1
                    and parameter["children"][0].get("kind") == "SelfType"
                ),
                None,
            )
            if self_parameter is None:
                raise AssertionError("expected a direct Self MethodParameter mutation target")
            self_parameter["kind"] = "InstanceVariableParameter"
            must_reject(
                source,
                mutant,
                "typed method parameter requires an admitted type restriction, or direct MethodParameter Self",
            )
            mutations.append("Self_parameter_instance_variable_role")

            mutant = copy.deepcopy(root)
            changed_signature = find_nodes(mutant, "MethodSignature")[0]
            changed_signature["children"] = [copy.deepcopy(self_parameter_nodes[0])]
            must_reject(
                source,
                mutant,
                "empty method parameter lists admit only horizontal space before ')'",
            )
            mutations.append("Self_parameter_not_result_span")

            for context in ("expression", "function-statement"):
                projector = normalizer.SourceSpanProjector(source)
                try:
                    projector.emit(copy.deepcopy(method), context=context)
                except normalizer.ProjectionError as error:
                    expected = "MethodDef is only projected within nominal-body context"
                    if str(error) != expected:
                        raise AssertionError(f"wrong detached MethodDef {context} rejection: {error}") from error
                else:
                    raise AssertionError(f"Self MethodDef was admitted in {context} context")
                mutations.append(f"Self_method_wrong_{context}_context")

            self_start, self_end = self_nodes[0]["span"]
            if source[self_start:self_end] != b"self":
                raise AssertionError("Self source-byte mutation site was not exact")
            source_mutant = source[:self_start] + b"Self" + source[self_end:]
            must_reject(
                source_mutant,
                copy.deepcopy(root),
                "SelfType is only admitted as an exact method result or direct parameter restriction leaf",
            )
            mutations.append("SelfType_wrong_source_bytes")

    bool_nodes = find_nodes(root, "BoolLiteral")
    if bool_nodes:
        bool_mutant = copy.deepcopy(root)
        literal = find_nodes(bool_mutant, "BoolLiteral")[0]
        literal["value"] = "false" if literal["value"] == "true" else "true"
        must_reject(
            source,
            bool_mutant,
            "BoolLiteral requires an exact source-owned true/false token and no metadata",
        )
        mutations.append("BoolLiteral_value_source_mismatch")

        metadata_mutant = copy.deepcopy(root)
        literal = find_nodes(metadata_mutant, "BoolLiteral")[0]
        literal["end_span"] = list(literal["span"])
        must_reject(
            source,
            metadata_mutant,
            "BoolLiteral requires an exact source-owned true/false token and no metadata",
        )
        mutations.append("BoolLiteral_unowned_metadata")

        bool_span = bool_nodes[0]["span"]
        source_mutant_token = b"TRUE" if bool_nodes[0].get("value") == "true" else b"False"
        source_mutant = source[: bool_span[0]] + source_mutant_token + source[bool_span[1] :]
        must_reject(
            source_mutant,
            copy.deepcopy(root),
            "BoolLiteral requires an exact source-owned true/false token and no metadata",
        )
        mutations.append("BoolLiteral_wrong_source_bytes")

        metadata_mutant = copy.deepcopy(root)
        find_nodes(metadata_mutant, "BoolLiteral")[0]["is_struct"] = True
        must_reject(
            source,
            metadata_mutant,
            "BoolLiteral requires an exact source-owned true/false token and no metadata",
        )
        mutations.append("BoolLiteral_wrong_flag_metadata")

    return {
        "fixture": str(fixture_path.relative_to(ROOT)),
        "fixture_sha256": hashlib.sha256(fixture_bytes).hexdigest(),
        "wire": str(wire_path),
        "wire_sha256": hashlib.sha256(wire_bytes).hexdigest(),
        "operator_name": method["name"] if method.get("name") in operator_names else None,
        "pin_nodes": control["projected_node_count"],
        "candidate_refs": control["candidate_refs_seen"],
        "mutations": mutations,
    }


def main() -> int:
    if len(sys.argv) < 3 or (len(sys.argv) - 1) % 2:
        print(
            "usage: check_operator_method_wire_projection.py WIRE FIXTURE [WIRE FIXTURE ...]",
            file=sys.stderr,
        )
        return 2

    cases = [
        check_pair(Path(sys.argv[index]).resolve(), Path(sys.argv[index + 1]).resolve())
        for index in range(1, len(sys.argv), 2)
    ]
    all_mutations = [mutation for case in cases for mutation in case["mutations"]]
    operator_names_seen = {case["operator_name"] for case in cases if case["operator_name"] is not None}
    if operator_names_seen != {"==", "!=", "<", "<=", ">", ">="}:
        raise AssertionError(f"operator spelling coverage mismatch: {sorted(operator_names_seen)}")
    if sum(item == "shortened_operator_name_span" for item in all_mutations) < 6:
        raise AssertionError("expected width mutations for all six operator MethodDef names")
    if sum(item == "mismatched_operator_spelling" for item in all_mutations) < 6:
        raise AssertionError("expected spelling mutations for all six operator MethodDef names")
    if "shortened_method_parameter_span" not in all_mutations:
        raise AssertionError("Path/Self MethodParameter span mutation was not exercised")
    if "Self_parameter_wrong_method_owner_context" not in all_mutations:
        raise AssertionError("Self parameter owner-context mutation was not exercised")
    if "Path_clipped_comment" not in all_mutations or "SelfType_clipped_comment" not in all_mutations:
        raise AssertionError("Path and Self clipped-comment source boundaries were not both exercised")
    if "BoolLiteral_wrong_source_bytes" not in all_mutations:
        raise AssertionError("BoolLiteral source-byte mutation was not exercised")
    print(json.dumps({"verdict": "PASS", "cases": cases, "rejected_mutants": len(all_mutations)}, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
