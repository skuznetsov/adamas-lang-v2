#!/usr/bin/env python3
"""Offline falsifiers for exact identity-aware Pin wire graph comparison."""

from __future__ import annotations

import copy
import hashlib
import json
from pathlib import Path
import sys
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from tools.candidate.source_closure_ast_comparison import (  # noqa: E402
    Equal,
    Mismatch,
    ProjectionUnsupported,
    compare_graphs,
)
from tools.oracle import check_source_closure_full_ast_pin as checker  # noqa: E402


PASS_COUNT = 0


def check(condition: bool, message: str) -> None:
    global PASS_COUNT
    if not condition:
        raise AssertionError(message)
    PASS_COUNT += 1


def _schema() -> tuple[dict[str, Any], dict[str, list[dict[str, Any]]]]:
    schema, _ = checker.read_schema()
    checker.SCHEMA = schema
    effective = checker.effective_fields(schema)
    return schema, effective


SCHEMA, EFFECTIVE = _schema()


def _row(index: int, name: str, overrides: dict[str, Any] | None = None) -> dict[str, Any]:
    return checker.make_row(SCHEMA, EFFECTIVE, index, "Crystal::" + name, overrides)


def _ref(index: int, name: str) -> dict[str, Any]:
    return checker.reference(index, "Crystal::" + name)


def _expr_row(index: int, refs: list[dict[str, Any]]) -> dict[str, Any]:
    return _row(index, "Expressions", {
        "expressions": {"$sequence": "Array(ASTNode)", "items": refs},
        # The schema declares this getter as Keyword, not Keyword?.
        "keyword": checker.enum_value(SCHEMA, "Keyword", "None"),
    })


def _numbers(values: list[str], indices: list[int] | None = None) -> dict[str, Any]:
    if indices is None:
        indices = list(range(len(values)))
    objects = [
        _row(index, "NumberLiteral", {"value": value})
        for index, value in zip(indices, values, strict=True)
    ]
    root_id = max(indices, default=-1) + 1
    objects.append(_expr_row(root_id, [_ref(index, "NumberLiteral") for index in indices]))
    objects.sort(key=lambda item: item["id"])
    return {"root": _ref(root_id, "Expressions"), "objects": objects}


def _map_tree(reverse_entries: bool = False) -> dict[str, Any]:
    empty0 = _expr_row(0, [])
    empty1 = _expr_row(1, [])
    entries = [
        {"key": 7, "value": _ref(0, "Expressions")},
        {"key": 9, "value": _ref(1, "Expressions")},
    ]
    if reverse_entries:
        entries.reverse()
    block = _row(2, "Block", {
        "body": _ref(0, "Expressions"),
        "unpacks": {"$map": "Hash(Int32, Expressions)?", "entries": entries},
    })
    root = _expr_row(3, [_ref(2, "Block")])
    return {"root": _ref(3, "Expressions"), "objects": [empty0, empty1, block, root]}


def _call_block_tree() -> dict[str, Any]:
    body = _row(0, "NumberLiteral", {"value": "3"})
    block = _row(1, "Block", {
        "body": _ref(0, "NumberLiteral"),
        "call": _ref(2, "Call"),
    })
    call = _row(2, "Call", {"block": _ref(1, "Block")})
    root = _expr_row(3, [_ref(2, "Call")])
    return {"root": _ref(3, "Expressions"), "objects": [body, block, call, root]}


def _not_chain(depth: int, leaf_value: bool = False) -> dict[str, Any]:
    if depth < 1:
        raise ValueError("Not-chain depth must be positive")
    objects = [_row(0, "BoolLiteral", {"value": leaf_value})]
    child_type = "BoolLiteral"
    for object_id in range(1, depth + 1):
        objects.append(_row(object_id, "Not", {"exp": _ref(object_id - 1, child_type)}))
        child_type = "Not"
    root_id = depth + 1
    objects.append(_expr_row(root_id, [_ref(depth, "Not")]))
    return {"root": _ref(root_id, "Expressions"), "objects": objects}


def _renumber(tree: dict[str, Any]) -> dict[str, Any]:
    result = copy.deepcopy(tree)
    count = len(result["objects"])
    mapping = {old: count - old - 1 for old in range(count)}

    def rewrite(value: Any) -> Any:
        if isinstance(value, list):
            return [rewrite(item) for item in value]
        if isinstance(value, dict):
            if set(value) == {"$ref", "kind", "type"}:
                return {"$ref": mapping[value["$ref"]], "kind": value["kind"], "type": value["type"]}
            return {key: rewrite(item) for key, item in value.items()}
        return value

    result["root"] = rewrite(result["root"])
    for row in result["objects"]:
        row["id"] = mapping[row["id"]]
        for field in row["fields"]:
            field["value"] = rewrite(field["value"])
    result["objects"].sort(key=lambda item: item["id"])
    return result


def _set_field(tree: dict[str, Any], object_id: int, name: str, value: Any) -> None:
    field = next(item for item in tree["objects"][object_id]["fields"] if item["name"] == name)
    field["value"] = value


def _expect_equal(left: dict[str, Any], right: dict[str, Any], clue: str) -> None:
    result = compare_graphs(left, right)
    check(isinstance(result, Equal), f"{clue}: expected Equal, got {result!r}")


def _expect_mismatch(left: dict[str, Any], right: dict[str, Any], clue: str, path_fragment: str | None = None) -> None:
    result = compare_graphs(left, right)
    check(isinstance(result, Mismatch), f"{clue}: expected Mismatch, got {result!r}")
    if path_fragment is not None:
        check(path_fragment in result.path, f"{clue}: first mismatch path {result.path!r} misses {path_fragment!r}")


def _expect_unsupported(tree: dict[str, Any], clue: str) -> None:
    result = compare_graphs(tree, tree)
    check(isinstance(result, ProjectionUnsupported), f"{clue}: expected ProjectionUnsupported, got {result!r}")


def test_nested_value_mutation_is_not_hidden_by_repaired_artifact_hash() -> None:
    left = _numbers(["17"])
    right = copy.deepcopy(left)
    _set_field(right, 0, "value", "18")

    def sealed(graph: dict[str, Any]) -> tuple[dict[str, Any], str]:
        document = {"schema": "test-bound-pin-wire-v1", "tree": graph}
        encoded = json.dumps(document, sort_keys=True, separators=(",", ":")).encode("utf-8")
        return document, hashlib.sha256(encoded).hexdigest()

    left_document, left_digest = sealed(left)
    right_document, right_digest = sealed(right)  # The changed artifact has a valid recomputed digest.
    check(left_digest != right_digest, "nested mutation did not change the enclosing artifact digest")
    check(len(left["objects"]) == len(right["objects"]), "nested mutation changed the object count")
    result = compare_graphs(left_document["tree"], right_document["tree"])
    check(isinstance(result, Mismatch), f"repaired-hash nested value mutation was not a mismatch: {result!r}")
    check(result.path.endswith(".value"), f"nested value mismatch did not report its field path: {result.path!r}")


def test_schema_field_and_child_order_are_preserved() -> None:
    valid = _numbers(["1", "2"])
    reordered_child = copy.deepcopy(valid)
    expression_value = reordered_child["objects"][2]["fields"]
    expressions = next(item["value"] for item in expression_value if item["name"] == "expressions")
    expressions["items"].reverse()
    _expect_mismatch(valid, reordered_child, "ordered AST children", ".expressions.items[0]")

    reordered_fields = copy.deepcopy(valid)
    reordered_fields["objects"][0]["fields"].reverse()
    _expect_unsupported(reordered_fields, "schema getter order")


def test_ordered_hash_entries_are_not_sorted() -> None:
    _expect_mismatch(_map_tree(), _map_tree(reverse_entries=True), "ordered Hash entries", ".unpacks.entries[0]")


def test_reference_ids_are_transport_only_but_identity_aliasing_is_not() -> None:
    original = _numbers(["5", "6"])
    _expect_equal(original, _renumber(original), "complete ID renumbering")

    shared = _numbers(["5"], indices=[0])
    shared["objects"][0]["id"] = 0
    shared_root = _expr_row(1, [_ref(0, "NumberLiteral"), _ref(0, "NumberLiteral")])
    shared = {"root": _ref(1, "Expressions"), "objects": [shared["objects"][0], shared_root]}
    _expect_equal(shared, _renumber(shared), "shared DAG under ID renumbering")
    duplicated = _numbers(["5", "5"])
    _expect_mismatch(shared, duplicated, "shared DAG node versus duplicate identity", ".expressions.items[1]")
    _expect_mismatch(duplicated, shared, "duplicate identity versus shared DAG node", ".expressions.items[1]")


def test_deep_graph_uses_iterative_comparison() -> None:
    left = _not_chain(4096)
    _expect_equal(left, _renumber(left), "4096-deep Not chain under ID renumbering")

    changed_leaf = copy.deepcopy(left)
    _set_field(changed_leaf, 0, "value", True)
    result = compare_graphs(left, changed_leaf)
    check(isinstance(result, Mismatch), f"deepest scalar mutation was not a mismatch: {result!r}")
    check(result.path.endswith(".value"), f"deepest mismatch path is not scalar-qualified: {result.path[-128:]!r}")
    check(len(result.path) > 4096, "deepest mismatch path lost the nested Not chain")


def test_inline_location_record_values_are_compared() -> None:
    left = _numbers(["23"])
    location = {
        "$record": "Crystal::Location",
        "fields": [
            {"name": "filename", "value": None},
            {"name": "line_number", "value": 4},
            {"name": "column_number", "value": 2},
        ],
    }
    _set_field(left, 0, "location", location)
    right = copy.deepcopy(left)
    right_location = next(field["value"] for field in right["objects"][0]["fields"] if field["name"] == "location")
    right_location["fields"][1]["value"] = 5
    _expect_mismatch(left, right, "inline Location coordinates", ".location.fields[1].value")


def test_null_and_scalar_types_are_schema_checked() -> None:
    null_call = _call_block_tree()
    false_call = copy.deepcopy(null_call)
    # Call.doc is optional String; false is not a legal substitute for null.
    _set_field(false_call, 2, "doc", False)
    _expect_unsupported(false_call, "null versus false")

    bool_tree = _numbers(["1"])
    bool_tree["objects"][0] = _row(0, "BoolLiteral", {"value": False})
    _set_field(bool_tree, 1, "expressions", {
        "$sequence": "Array(ASTNode)", "items": [_ref(0, "BoolLiteral")],
    })
    integer_in_bool = copy.deepcopy(bool_tree)
    _set_field(integer_in_bool, 0, "value", 0)
    _expect_unsupported(integer_in_bool, "Bool versus Int")


def test_call_block_identity_is_reciprocal() -> None:
    valid = _call_block_tree()
    _expect_equal(valid, copy.deepcopy(valid), "reciprocal Call/Block cycle")
    broken = copy.deepcopy(valid)
    _set_field(broken, 1, "call", None)
    result = compare_graphs(valid, broken)
    check(isinstance(result, ProjectionUnsupported), f"broken Call/Block identity was not structural refusal: {result!r}")
    check("not reciprocal" in result.reason, f"wrong Call/Block refusal: {result.reason!r}")


def test_unknown_kind_and_field_are_refused() -> None:
    valid = _numbers(["9"])
    unknown_kind = copy.deepcopy(valid)
    unknown_kind["objects"][0]["type"] = "Crystal::Invented"
    _expect_unsupported(unknown_kind, "unknown AST kind")
    unknown_field = copy.deepcopy(valid)
    unknown_field["objects"][0]["fields"][0]["name"] = "invented"
    _expect_unsupported(unknown_field, "unknown getter")


def main() -> None:
    test_nested_value_mutation_is_not_hidden_by_repaired_artifact_hash()
    test_schema_field_and_child_order_are_preserved()
    test_ordered_hash_entries_are_not_sorted()
    test_reference_ids_are_transport_only_but_identity_aliasing_is_not()
    test_deep_graph_uses_iterative_comparison()
    test_inline_location_record_values_are_compared()
    test_null_and_scalar_types_are_schema_checked()
    test_call_block_identity_is_reciprocal()
    test_unknown_kind_and_field_are_refused()
    print(f"PASS: source-closure AST graph comparison ({PASS_COUNT} assertions)")


if __name__ == "__main__":
    main()
