"""Exercise the real Pin graph comparator against authenticated graph mutations."""

from __future__ import annotations

import copy
from typing import Any

from tools.candidate.source_closure_ast_comparison.compare import (
    Equal,
    Mismatch,
    ProjectionUnsupported,
    compare_graphs,
)
from tools.oracle import check_source_closure_full_ast_pin as pin_checker


class FalsifierError(AssertionError):
    """An all105 comparator control failed to discriminate its mutation."""


def _rewrite_reference_ids(tree: dict[str, Any]) -> dict[str, Any]:
    result = copy.deepcopy(tree)
    rows = result["objects"]
    count = len(rows)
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
    for row in rows:
        row["id"] = mapping[row["id"]]
        for field in row["fields"]:
            field["value"] = rewrite(field["value"])
    rows.sort(key=lambda row: row["id"])
    return result


def _walk_values(value: Any):
    if isinstance(value, dict):
        yield value
        for child in value.values():
            yield from _walk_values(child)
    elif isinstance(value, list):
        for child in value:
            yield from _walk_values(child)


def _mutate_string_field(tree: dict[str, Any], schema: dict[str, Any]) -> dict[str, Any]:
    result = copy.deepcopy(tree)
    effective = pin_checker.effective_fields(schema)
    for row in result["objects"]:
        if row["identity_kind"] != "ast":
            continue
        specs = {item["name"]: item for item in effective[row["type"]]}
        for field in row["fields"]:
            declared = specs[field["name"]].get("declared_type", "")
            if declared.rstrip("?") == "String" and type(field["value"]) is str:
                field["value"] += "~all105-falsifier"
                return result
    raise FalsifierError("authenticated Pin graph has no non-enum String getter for the field mutation")


def _mutate_ordered_edge(tree: dict[str, Any]) -> dict[str, Any]:
    result = copy.deepcopy(tree)
    for row in result["objects"]:
        for field in row["fields"]:
            for value in _walk_values(field["value"]):
                if (
                    set(value) == {"$sequence", "items"}
                    and isinstance(value["$sequence"], str)
                    and value["$sequence"].startswith("Array(")
                    and isinstance(value["items"], list)
                    and len(value["items"]) >= 2
                    and all(isinstance(item, dict) and set(item) == {"$ref", "kind", "type"}
                            for item in value["items"][:2])
                    and value["items"][0]["kind"] == value["items"][1]["kind"]
                    and value["items"][0] != value["items"][1]
                ):
                    value["items"][0], value["items"][1] = value["items"][1], value["items"][0]
                    return result
    raise FalsifierError("authenticated Pin graph has no ordered reference sequence with two edges")


def _mutate_location(tree: dict[str, Any]) -> dict[str, Any]:
    result = copy.deepcopy(tree)
    for value in _walk_values(result):
        if not (isinstance(value, dict) and value.get("$record") == "Crystal::Location"):
            continue
        for field in value.get("fields", []):
            if field.get("name") in {"line_number", "column_number"} and type(field.get("value")) is int:
                field["value"] += 1
                return result
    raise FalsifierError("authenticated Pin graph has no integer Crystal::Location coordinate")


def _require_mismatch(original: dict[str, Any], changed: dict[str, Any], label: str) -> Mismatch:
    result = compare_graphs(original, changed)
    if not isinstance(result, Mismatch):
        raise FalsifierError(f"real comparator did not report {label} as Mismatch: {result!r}")
    return result


def check_authenticated_pin_graph_mutations(tree: dict[str, Any], schema: dict[str, Any]) -> int:
    """Require the production comparator to detect one field, edge and location mutation.

    `tree` must already have passed the offline Pin capture validator. Each edited
    clone is compared by the actual `compare_graphs` implementation, which also
    validates both graph operands before traversal.
    """

    if not isinstance(tree, dict) or not isinstance(tree.get("objects"), list):
        raise FalsifierError("comparator mutation control did not receive an authenticated Pin tree")
    count = len(tree["objects"])
    same = compare_graphs(tree, copy.deepcopy(tree))
    if not isinstance(same, Equal) or same.object_pairs != count:
        raise FalsifierError(f"identical authenticated graph did not compare Equal with full identity coverage: {same!r}")

    renumbered = _rewrite_reference_ids(tree)
    renumber_result = compare_graphs(tree, renumbered)
    if not isinstance(renumber_result, Equal) or renumber_result.object_pairs != count:
        raise FalsifierError(f"complete transport-ID renumbering changed graph identity: {renumber_result!r}")

    _require_mismatch(tree, _mutate_string_field(tree, schema), "a schema-legal semantic string field")
    _require_mismatch(tree, _mutate_ordered_edge(tree), "an ordered AST edge")
    _require_mismatch(tree, _mutate_location(tree), "an inline Crystal::Location coordinate")

    # The existing alias/backlink checker uses the real comparator on valid Pin
    # graphs and gives the reciprocal Call/Block identity counterexample.
    from spec.frontend import check_source_closure_ast_comparison as frozen_controls

    frozen_controls.test_reference_ids_are_transport_only_but_identity_aliasing_is_not()
    frozen_controls.test_call_block_identity_is_reciprocal()
    return 7
