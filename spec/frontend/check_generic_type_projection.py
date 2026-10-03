#!/usr/bin/env python3
"""Check explicit GenericType pin projection and its method-type boundary."""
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
spec = importlib.util.spec_from_file_location("source_span_pin_normalizer", NORMALIZER_PATH)
if spec is None or spec.loader is None:
    raise SystemExit("cannot load SourceSpan pin normalizer")
normalizer = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = normalizer
spec.loader.exec_module(normalizer)

LEGACY_METHOD_SLOT_ERRORS = {
    "parser_source_span_generic_types_comment_and_newline_in_arguments.json":
        "typed method parameter requires an admitted type restriction, or direct MethodParameter Self",
    "parser_source_span_generic_types_generic_with_nilable_argument.json":
        "typed method parameter requires an admitted type restriction, or direct MethodParameter Self",
    "parser_source_span_generic_types_global_generic_base.json":
        "typed method parameter requires an admitted type restriction, or direct MethodParameter Self",
    "parser_source_span_generic_types_multiple_positional_arguments.json":
        "typed method parameter requires an admitted type restriction, or direct MethodParameter Self",
    "parser_source_span_generic_types_nested_hash_array.json":
        "typed method parameter requires an admitted type restriction, or direct MethodParameter Self",
    "parser_source_span_generic_types_nilable_generic_suffix.json":
        "NilableType requires one admitted type child and no unrelated metadata in a type slot",
    "parser_source_span_generic_types_parameter_array_string.json":
        "typed method parameter requires an admitted type restriction, or direct MethodParameter Self",
    "parser_source_span_generic_types_qualified_generic_base.json":
        "typed method parameter requires an admitted type restriction, or direct MethodParameter Self",
    "parser_source_span_generic_types_result_array_string.json":
        "unsupported method signature child GenericType",
    "parser_source_span_generic_types_trailing_argument_comma.json":
        "typed method parameter requires an admitted type restriction, or direct MethodParameter Self",
}


def find_nodes(node: dict[str, Any], kind: str) -> list[dict[str, Any]]:
    found = [node] if node.get("kind") == kind else []
    for child in node.get("children", []):
        found.extend(find_nodes(child, kind))
    return found


def must_reject(
    label: str,
    action: Callable[[], Any],
    expected: str,
) -> None:
    try:
        action()
    except normalizer.ProjectionError as error:
        if str(error) != expected:
            raise AssertionError(f"{label}: expected {expected!r}, got {str(error)!r}") from error
    except Exception as error:  # setup/type errors are not evidence for the guard
        raise AssertionError(f"{label}: unexpected {type(error).__name__}: {error}") from error
    else:
        raise AssertionError(f"{label}: mutant was accepted; expected {expected!r}")


def check_generic_pair(wire_path: Path, fixture_path: Path) -> dict[str, Any]:
    wire_bytes = wire_path.read_bytes()
    fixture_bytes = fixture_path.read_bytes()
    wire = json.loads(wire_bytes)
    fixture = json.loads(fixture_bytes)
    control = normalizer.compare_files(
        wire_path,
        fixture_path,
        def_field_schema="shared-types-v1",
        ast_field_schema="generic-types-v1",
    )
    if control["projected_node_count"] != fixture["pin"]["node_count"]:
        raise AssertionError("generic full-AST control projected an unexpected pin node count")

    source = fixture["source"].encode("utf-8")
    tree = wire["cases"][0]["tree"]
    if tree["source_sha256"] != hashlib.sha256(source).hexdigest():
        raise AssertionError("generic wire source identity differs from its fixture")
    root = tree["root"]
    generic_nodes = find_nodes(root, "GenericType")
    if not generic_nodes:
        raise AssertionError("generic fixture contains no candidate GenericType node")

    generic_message = (
        "GenericType is only admitted in the explicit nominal method-type schema with a Path base and ordered type arguments"
    )
    empty_argument_root = copy.deepcopy(root)
    empty_generic = find_nodes(empty_argument_root, "GenericType")[0]
    empty_generic["children"] = empty_generic["children"][:1]
    projector = normalizer.SourceSpanProjector(
        source,
        def_field_schema="shared-types-v1",
        ast_field_schema="generic-types-v1",
    )
    must_reject(
        "generic_without_arguments",
        lambda: projector.project(empty_argument_root),
        generic_message,
    )

    generic_projector = normalizer.SourceSpanProjector(
        source,
        def_field_schema="shared-types-v1",
        ast_field_schema="generic-types-v1",
    )
    must_reject(
        "generic_outside_method_type_slot",
        lambda: generic_projector.emit(copy.deepcopy(generic_nodes[0]), context="expression"),
        generic_message,
    )

    nilable_nodes = find_nodes(root, "NilableType")
    mutations = ["generic_without_arguments", "generic_outside_method_type_slot"]
    if nilable_nodes:
        nilable_message = "NilableType requires one admitted type child and no unrelated metadata in a type slot"
        empty_wrapper_root = copy.deepcopy(root)
        find_nodes(empty_wrapper_root, "NilableType")[0]["children"] = []
        wrapper_projector = normalizer.SourceSpanProjector(
            source,
            def_field_schema="shared-types-v1",
            ast_field_schema="generic-types-v1",
        )
        must_reject(
            "nilable_wrapper_without_sole_child",
            lambda: wrapper_projector.project(empty_wrapper_root),
            nilable_message,
        )
        mutations.append("nilable_wrapper_without_sole_child")

    legacy_projector = normalizer.SourceSpanProjector(
        source,
        def_field_schema="shared-types-v1",
        ast_field_schema="legacy-v1",
    )
    legacy_error = LEGACY_METHOD_SLOT_ERRORS.get(fixture_path.name)
    if legacy_error is None:
        raise AssertionError(f"no explicit legacy rejection boundary for {fixture_path.name}")
    must_reject(
        "generic_under_legacy_ast_schema",
        lambda: legacy_projector.project(copy.deepcopy(root)),
        legacy_error,
    )
    mutations.append("generic_under_legacy_ast_schema")

    must_reject(
        "generic_schema_requires_shared_def_schema",
        lambda: normalizer.SourceSpanProjector(
            source,
            def_field_schema="legacy-v1",
            ast_field_schema="generic-types-v1",
        ),
        "generic-types-v1 requires the shared-types-v1 Def field schema",
    )
    mutations.append("generic_schema_requires_shared_def_schema")

    return {
        "fixture": str(fixture_path.relative_to(ROOT)),
        "fixture_sha256": hashlib.sha256(fixture_bytes).hexdigest(),
        "wire": str(wire_path),
        "wire_sha256": hashlib.sha256(wire_bytes).hexdigest(),
        "source_sha256": tree["source_sha256"],
        "pin_nodes": control["projected_node_count"],
        "candidate_refs": control["candidate_refs_seen"],
        "generic_nodes": len(generic_nodes),
        "nilable_nodes": len(nilable_nodes),
        "mutations": mutations,
    }


def check_typed_pair(wire_path: Path, fixture_path: Path) -> dict[str, Any]:
    wire_bytes = wire_path.read_bytes()
    fixture_bytes = fixture_path.read_bytes()
    result = normalizer.compare_files(
        wire_path,
        fixture_path,
        def_field_schema="shared-types-v1",
        ast_field_schema="legacy-v1",
    )
    fixture = json.loads(fixture_bytes)
    return {
        "fixture": str(fixture_path.relative_to(ROOT)),
        "fixture_sha256": hashlib.sha256(fixture_bytes).hexdigest(),
        "wire": str(wire_path),
        "wire_sha256": hashlib.sha256(wire_bytes).hexdigest(),
        "pin_nodes": result["projected_node_count"],
        "candidate_refs": result["candidate_refs_seen"],
        "typed_source_sha256": fixture["source_sha256"],
        "ast_schema": "legacy-v1",
    }


def check_receiver_nilable_generic_result_guard() -> None:
    """A receiver method must not pass method-type permission through NilableType."""
    source = b"def self.take : Array(Int32)?\nend\n"
    flags = {"path_is_absolute": False, "is_struct": False, "is_abstract": False}

    def path_segment(ref: int, name: str, start: int, end: int) -> dict[str, Any]:
        return {
            "ref": ref, "kind": "PathSegment", "span": [start, end], "name": name,
            **flags, "children": [],
        }

    array_path = {
        "ref": 5, "kind": "Path", "span": [16, 21], **flags,
        "children": [path_segment(6, "Array", 16, 21)],
    }
    int_path = {
        "ref": 7, "kind": "Path", "span": [22, 27], **flags,
        "children": [path_segment(8, "Int32", 22, 27)],
    }
    generic = {
        "ref": 4, "kind": "GenericType", "span": [16, 28], **flags,
        "children": [array_path, int_path],
    }
    nilable = {
        "ref": 3, "kind": "NilableType", "span": [16, 29], **flags,
        "children": [generic],
    }
    signature = {
        "ref": 2, "kind": "MethodSignature", "span": [14, 29], **flags,
        "children": [nilable],
    }
    receiver = {
        "ref": 1, "kind": "MethodSelfReceiver", "span": [4, 8],
        "value": "self", "children": [],
    }
    body = {
        "ref": 10, "kind": "MethodBody", "span": [29, 33], **flags,
        "children": [],
    }
    method = {
        "ref": 0, "kind": "MethodDef", "span": [0, 33], "name": "take",
        "name_span": [9, 13], **flags, "children": [receiver, signature, body],
    }
    projector = normalizer.SourceSpanProjector(
        source,
        def_field_schema="shared-types-v1",
        ast_field_schema="generic-types-v1",
    )
    must_reject(
        "receiver_method_cannot_inherit_generic_wrapper_context",
        lambda: projector._method(method, allow_self_parameters=False, allow_generic_types=True),
        "NilableType requires one admitted type child and no unrelated metadata in a type slot",
    )


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--pair", action="append", nargs=2, metavar=("WIRE", "FIXTURE"), required=True,
        help="generic-schema candidate wire and matching immutable generic pin fixture",
    )
    parser.add_argument(
        "--typed-pair", action="append", nargs=2, metavar=("WIRE", "FIXTURE"), required=True,
        help="typed Path control wire and fixture, checked with the old AST schema",
    )
    args = parser.parse_args()

    generic = [check_generic_pair(Path(wire).resolve(), Path(fixture).resolve()) for wire, fixture in args.pair]
    typed = [check_typed_pair(Path(wire).resolve(), Path(fixture).resolve()) for wire, fixture in args.typed_pair]
    if not any(case["nilable_nodes"] for case in generic):
        raise AssertionError("generic pairs must include the retained nullable wrapper control")
    check_receiver_nilable_generic_result_guard()
    print(json.dumps({"verdict": "PASS", "generic_pairs": generic, "typed_legacy_controls": typed}, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
