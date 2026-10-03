#!/usr/bin/env python3
"""Compare the measured class-variable call-block subset to pinned full ASTs."""
from __future__ import annotations

import argparse
import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import sys
from typing import Any, Callable


ROOT = Path(__file__).resolve().parents[2]
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
EXPECTED_FIXTURES = (
    "parser_class_variable_call_block_class_receiver_method_plus.json",
    "parser_class_variable_call_block_module_receiver_method_minus.json",
    "parser_class_variable_call_block_ordinary_method_block_local_rhs_plus.json",
    "parser_class_variable_call_block_ordinary_method_body_expressions_preceding_literal_plus.json",
    "parser_class_variable_call_block_ordinary_method_minus_direct.json",
    "parser_class_variable_call_block_ordinary_method_nested_bare_plus.json",
    "parser_class_variable_call_block_ordinary_method_nested_call_rhs_star.json",
    "parser_class_variable_call_block_ordinary_method_nested_local_rhs_minus.json",
    "parser_class_variable_call_block_ordinary_method_plus_direct.json",
    "parser_class_variable_call_block_ordinary_method_scalar_ir_local_rhs_plus.json",
    "parser_class_variable_call_block_ordinary_method_source_revision_local_rhs_plus.json",
    "parser_class_variable_call_block_ordinary_method_star_direct.json",
    "parser_class_variable_call_block_private_outer_class_star.json",
)
FULL_SCHEMA = "call-block-full-ast-v1"


def load_normalizer():
    spec = importlib.util.spec_from_file_location("source_span_pin_normalizer", NORMALIZER_PATH)
    if spec is None or spec.loader is None:
        raise RuntimeError("cannot load the source-span normalizer")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def fail(message: str) -> None:
    raise SystemExit(message)


def walk_ast(node: dict[str, Any], parent: dict[str, Any] | None = None, edge: str | None = None):
    yield node, parent, edge
    for child in node.get("children", []):
        yield from walk_ast(child["node"], node, child["edge"])


def check_call_block_ownership(ast: dict[str, Any]) -> tuple[int, int]:
    blocks = 0
    calls = 0
    for node, parent, edge in walk_ast(ast):
        if node.get("kind") == "Crystal::Call" and node.get("fields", {}).get("has_block") is True:
            calls += 1
            block_edges = [child for child in node.get("children", []) if child.get("edge") == "block"]
            if len(block_edges) != 1 or block_edges[0]["node"].get("kind") != "Crystal::Block":
                fail("projected has-block Call must own exactly one Block child")
            if block_edges[0]["node"].get("fields", {}).get("owner_call_id") != node.get("id"):
                fail("projected Block owner_call_id must point to its pre-order Call ID")
        if node.get("kind") == "Crystal::Block":
            blocks += 1
            if parent is None or parent.get("kind") != "Crystal::Call" or edge != "block":
                fail("projected Block escaped its owning Call.block edge")
            if node.get("fields", {}).get("owner_call_id") != parent.get("id"):
                fail("projected Block owner_call_id disagrees with its parent Call")
            if set(node.get("fields", {})) != {"owner_call_id", "arg_count", "splat_index", "unpack_indices"}:
                fail("projected Block fields differ from the full pin profile")
    return calls, blocks


def first_raw(node: dict[str, Any], kind: str) -> dict[str, Any] | None:
    if node.get("kind") == kind:
        return node
    for child in node.get("children", []):
        found = first_raw(child, kind)
        if found is not None:
            return found
    return None


def expect_projection_rejects(
    normalizer: Any,
    source: bytes,
    root: dict[str, Any],
    label: str,
    expected_text: str | None = None,
) -> str:
    projector = normalizer.SourceSpanProjector(
        source,
        def_field_schema=FULL_SCHEMA,
        ast_field_schema=FULL_SCHEMA,
    )
    try:
        projector.project(root)
    except normalizer.ProjectionError as error:
        message = str(error)
        if expected_text and expected_text not in message:
            fail(f"{label}: rejected at the wrong guard: {message}")
        return message
    except Exception as error:
        fail(f"{label}: raised {type(error).__name__}, expected ProjectionError: {error}")
    fail(f"{label}: malformed source-backed candidate unexpectedly projected")
    raise AssertionError("unreachable")


def find_call_with_block(root: dict[str, Any]) -> dict[str, Any]:
    found = first_raw(root, "CallWithBlock")
    if found is None:
        fail("fixture candidate wire contains no CallWithBlock")
    return found


def mutate_wire_cases(
    normalizer: Any,
    source: bytes,
    source_root: dict[str, Any],
) -> list[tuple[str, Callable[[dict[str, Any]], None], str | None]]:
    def call_block(root: dict[str, Any]) -> dict[str, Any]:
        for parent in _walk_raw(root):
            if parent.get("kind") == "Assign":
                for child in parent.get("children", []):
                    if child.get("kind") == "CallWithBlock":
                        return child
        return find_call_with_block(root)

    def swap_children(root: dict[str, Any]) -> None:
        call_block(root)["children"].reverse()

    def truncate_method_name(root: dict[str, Any]) -> None:
        call = call_block(root)["children"][0]
        call["name_span"][1] -= 1

    def truncate_block_span(root: dict[str, Any]) -> None:
        block = call_block(root)["children"][1]
        block["span"][1] -= 1

    def forge_block_target(root: dict[str, Any]) -> None:
        op = first_raw(call_block(root)["children"][1], "OpAssign")
        if op is None or not op.get("children"):
            fail("selected positive fixture has no OpAssign target for the negative control")
        op["children"][0]["kind"] = "Var"

    def forge_local_assignment_target(root: dict[str, Any]) -> None:
        call = call_block(root)
        parent = first_parent(root, call, "Assign")
        if parent is None or len(parent.get("children", [])) != 2:
            fail("selected positive fixture has no local assignment around its CallWithBlock")
        parent["children"][0]["kind"] = "InstanceVariable"

    def add_unrelated_wrapper_metadata(root: dict[str, Any]) -> None:
        call_block(root)["unexpected_visibility"] = "Private"

    def forge_declaration_flag(root: dict[str, Any]) -> None:
        declaration = first_raw(root, "ClassDef") or first_raw(root, "ModuleDef")
        if declaration is None:
            fail("selected positive fixture has no supported nominal root")
        declaration["is_abstract"] = True

    def truncate_nominal_end(root: dict[str, Any]) -> None:
        declaration = first_raw(root, "ClassDef") or first_raw(root, "ModuleDef")
        if declaration is None or not isinstance(declaration.get("end_span"), list):
            fail("selected positive fixture has no source-owned nominal end token")
        declaration["end_span"][0] += 1

    return [
        ("Call/Block child order", swap_children, "CallWithBlock requires the exact measured receiver Call and Block children"),
        ("method-name byte span", truncate_method_name, "CallWithBlock receiver Call must own its exact complete method name"),
        ("Block end span", truncate_block_span, "Block must own its exact closing end token"),
        ("ClassVariable target kind", forge_block_target, "Block body is outside the admitted class-variable statement corridor"),
        ("local assignment target kind", forge_local_assignment_target, "method CallWithBlock value requires an ordinary Var assignment target"),
        ("unrelated wrapper metadata", add_unrelated_wrapper_metadata, "CallWithBlock requires the exact measured receiver Call and Block children"),
        ("nominal declaration flag", forge_declaration_flag, "ClassDef flags are outside the exact call-block full-AST profile"),
        ("nominal end token", truncate_nominal_end, "nominal declaration must own its exact closing end token"),
    ]


def first_parent(root: dict[str, Any], target: dict[str, Any], kind: str) -> dict[str, Any] | None:
    for node in _walk_raw(root):
        if node.get("kind") == kind and any(child is target for child in node.get("children", [])):
            return node
    return None


def source_backed_private_method_negative(
    normalizer: Any,
    source: bytes,
    root: dict[str, Any],
) -> str:
    """Insert a real private token and wrap a local-RHS method in its wire node."""
    private_root = copy.deepcopy(root)
    class_body = first_raw(private_root, "NominalBody")
    if class_body is None or len(class_body.get("children", [])) != 1:
        fail("private-method guard source must have one nominal MethodDef")
    method = class_body["children"][0]
    if method.get("kind") != "MethodDef":
        fail("private-method guard source must begin with a direct MethodDef")
    method_start = method["span"][0]
    insertion = method_start
    prefix = b"private "
    private_source = source[:insertion] + prefix + source[insertion:]
    delta = len(prefix)

    def shift(node: dict[str, Any]) -> None:
        for key in ("span", "name_span", "end_span"):
            value = node.get(key)
            if isinstance(value, list) and len(value) == 2 and all(type(item) is int for item in value):
                node[key] = [item + delta if item >= insertion else item for item in value]
        for child in node.get("children", []):
            shift(child)

    shift(private_root)
    class_body = first_raw(private_root, "NominalBody")
    assert class_body is not None
    # The nominal body now begins at the inserted visibility keyword; all of
    # its original descendants, including the Def, move with the insertion.
    class_body["span"][0] = insertion
    shifted_method = class_body["children"][0]
    method_end = shifted_method["span"][1]
    next_ref = max(
        node["ref"] for node in _walk_raw(private_root)
        if type(node.get("ref")) is int
    ) + 1
    visibility = {
        "ref": next_ref,
        "kind": "VisibilityModifier",
        "span": [insertion, method_end],
        "visibility": "Private",
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": [shifted_method],
    }
    class_body["children"] = [visibility]
    message = expect_projection_rejects(
        normalizer,
        private_source,
        private_root,
        "visibility-wrapped MethodDef with block class-variable write",
        "visibility-wrapped ClassVariable OpAssign is outside the admitted method-owner corridor",
    )
    return message


def expect_schema_rejections(
    normalizer: Any,
    wire: Path,
    fixture: Path,
) -> list[str]:
    attempts = (
        ("legacy-v1", "legacy-v1"),
        ("shared-types-v1", "shared-types-v1"),
        (FULL_SCHEMA, "shared-types-v1"),
        ("shared-types-v1", FULL_SCHEMA),
    )
    messages = []
    for def_schema, ast_schema in attempts:
        try:
            normalizer.compare_files(
                wire,
                fixture,
                def_field_schema=def_schema,
                ast_field_schema=ast_schema,
            )
        except normalizer.ProjectionError as error:
            messages.append(f"{def_schema}/{ast_schema}: {error}")
        except Exception as error:
            fail(f"schema boundary {def_schema}/{ast_schema} raised {type(error).__name__}: {error}")
        else:
            fail(f"schema boundary unexpectedly accepted {def_schema}/{ast_schema}")
    return messages


def _walk_raw(node: dict[str, Any]):
    yield node
    for child in node.get("children", []):
        yield from _walk_raw(child)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--def-schema", dest="def_field_schema", required=True, choices=(FULL_SCHEMA,))
    parser.add_argument("--ast-schema", dest="ast_field_schema", required=True, choices=(FULL_SCHEMA,))
    parser.add_argument("--pair", action="append", nargs=2, metavar=("WIRE", "FIXTURE"), required=True)
    args = parser.parse_args()
    if len(args.pair) != len(EXPECTED_FIXTURES):
        parser.error(f"expected exactly {len(EXPECTED_FIXTURES)} ordered --pair inputs")

    normalizer = load_normalizer()
    total_pin_nodes = 0
    total_calls = 0
    total_blocks = 0
    loaded_pairs: dict[str, tuple[dict[str, Any], bytes, dict[str, Any]]] = {}
    for pair, expected_name in zip(args.pair, EXPECTED_FIXTURES):
        wire_path = Path(pair[0]).resolve()
        fixture_path = Path(pair[1]).resolve()
        if fixture_path.name != expected_name:
            fail(f"ordered fixture mismatch: expected {expected_name}, got {fixture_path.name}")
        fixture = json.loads(fixture_path.read_text(encoding="utf-8"))
        source = fixture["source"].encode("utf-8")
        if hashlib.sha256(source).hexdigest() != fixture.get("source_sha256"):
            fail(f"fixture source hash mismatch: {fixture_path.name}")
        candidate = json.loads(wire_path.read_text(encoding="utf-8"))
        rows = candidate.get("cases")
        if (candidate.get("schema") != 1 or candidate.get("candidate") != "AdamasV2" or
                not isinstance(rows, list) or len(rows) != 1 or rows[0].get("name") != "source-span" or
                rows[0].get("status") != "Complete" or not isinstance(rows[0].get("tree"), dict)):
            fail(f"candidate wire is not one Complete SourceSpan row: {wire_path.name}")
        root = rows[0]["tree"].get("root")
        if not isinstance(root, dict) or rows[0]["tree"].get("source_sha256") != fixture["source_sha256"]:
            fail(f"candidate root/source identity mismatch: {wire_path.name}")

        result = normalizer.compare_files(
            wire_path,
            fixture_path,
            def_field_schema=FULL_SCHEMA,
            ast_field_schema=FULL_SCHEMA,
        )
        calls, blocks = check_call_block_ownership(result["ast"])
        total_pin_nodes += fixture["pin"]["node_count"]
        total_calls += calls
        total_blocks += blocks
        loaded_pairs[expected_name] = (root, source, fixture)

    if (total_pin_nodes, total_calls, total_blocks) != (143, 16, 16):
        fail(
            f"captured profile changed: pin_nodes={total_pin_nodes}, "
            f"CallWithBlock_calls={total_calls}, Blocks={total_blocks}"
        )

    mutation_fixture = "parser_class_variable_call_block_ordinary_method_scalar_ir_local_rhs_plus.json"
    mutation_root, mutation_source, _ = loaded_pairs[mutation_fixture]
    mutation_rejects = []
    for label, mutate, expected_text in mutate_wire_cases(normalizer, mutation_source, mutation_root):
        forged = copy.deepcopy(mutation_root)
        mutate(forged)
        mutation_rejects.append(
            expect_projection_rejects(normalizer, mutation_source, forged, label, expected_text)
        )

    visibility_fixture = "parser_class_variable_call_block_ordinary_method_source_revision_local_rhs_plus.json"
    visibility_root, visibility_source, _ = loaded_pairs[visibility_fixture]
    visibility_reject = source_backed_private_method_negative(normalizer, visibility_source, visibility_root)
    schema_rejects = expect_schema_rejections(
        normalizer,
        *(Path(value).resolve() for value in args.pair[0]),
    )

    print(
        "call-block full-AST projection passed: "
        f"13 fixtures; {total_pin_nodes} pin nodes; {total_calls} owned Call/Block pairs; "
        f"{len(mutation_rejects)} malformed-wire guards; 4 schema guards; visibility guard passed"
    )
    for index, message in enumerate(mutation_rejects, start=1):
        print(f"  malformed guard {index}: {message}")
    print(f"  visibility guard: {visibility_reject}")
    for message in schema_rejects:
        print(f"  schema guard: {message}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
