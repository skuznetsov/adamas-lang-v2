"""Narrow source and Pin-AST checks for the bare method ``*,`` marker."""

from __future__ import annotations

import re
from typing import Any


METHOD_KEYWORD_SEPARATOR_SCHEMA = "method-keyword-separator-v1"
_PIN_MARKER_NODE_KEYS = {
    "children", "end_location", "fields", "id", "kind", "location", "name_location",
}


class MethodKeywordSeparatorProjectionError(ValueError):
    pass


def validate_profile_tuple(
    *,
    profile: str,
    method_keyword_separator_schema: str | None,
    def_field_schema: str,
    ast_field_schema: str,
    projection_profile: str | None = None,
    method_ivar_assignment_schema: str | None = None,
    other_selectors: dict[str, object] | None = None,
) -> bool:
    """Admit only the two reviewed source-span full-AST combinations."""
    if method_keyword_separator_schema is None:
        return False
    if method_keyword_separator_schema != METHOD_KEYWORD_SEPARATOR_SCHEMA:
        raise MethodKeywordSeparatorProjectionError(
            f"unknown method keyword separator schema: {method_keyword_separator_schema}"
        )
    if (
        profile != "source-span"
        or def_field_schema != "call-block-full-ast-v1"
        or ast_field_schema != "generic-types-v2"
        or projection_profile is not None
        or method_ivar_assignment_schema not in {None, "method-ivar-assignment-v1"}
    ):
        raise MethodKeywordSeparatorProjectionError(
            "method-keyword-separator-v1 requires source-span, call-block-full-ast-v1 Def, "
            "generic-types-v2 AST, and no comparison-only profile"
        )
    if other_selectors and any(value is not None for value in other_selectors.values()):
        selected = sorted(name for name, value in other_selectors.items() if value is not None)
        raise MethodKeywordSeparatorProjectionError(
            f"method-keyword-separator-v1 does not compose with selectors: {selected}"
        )
    return True


def horizontal_only(value: bytes) -> bool:
    return all(byte in (0x20, 0x09) for byte in value)


def marker_suffix_gap(value: bytes) -> bool:
    """Match the marker corridor: horizontal trivia, one comma, then space/LF."""
    comma = value.find(b",")
    return (
        comma >= 0
        and horizontal_only(value[:comma])
        and all(byte in (0x20, 0x09, 0x0A) for byte in value[comma + 1:])
    )


_CANDIDATE_NODE_KEYS = {
    "ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children",
}


def validate_candidate_marker(source: bytes, raw: dict[str, Any]) -> tuple[int, int]:
    if type(source) is not bytes or type(raw) is not dict or set(raw) != _CANDIDATE_NODE_KEYS:
        raise MethodKeywordSeparatorProjectionError("candidate marker is not an exact source-tree node")
    span = raw.get("span")
    if (
        raw.get("kind") != "MethodKeywordSeparator"
        or type(raw.get("ref")) is not int
        or type(span) is not list
        or len(span) != 2
        or any(type(part) is not int for part in span)
        or raw.get("name") is not None
        or raw.get("value") is not None
        or raw.get("call_form") is not None
        or raw.get("name_span") is not None
        or raw.get("path_is_absolute") is not False
        or raw.get("is_struct") is not False
        or raw.get("is_abstract") is not False
        or raw.get("visibility") is not None
        or raw.get("end_span") is not None
        or raw.get("integer_literal") is not None
        or raw.get("header_span") is not None
        or type(raw.get("children")) is not list
        or raw.get("children") != []
    ):
        raise MethodKeywordSeparatorProjectionError("candidate MethodKeywordSeparator is not a metadata-free leaf")
    start, end = span
    if not 0 <= start < end <= len(source) or end != start + 1 or source[start:end] != b"*":
        raise MethodKeywordSeparatorProjectionError("candidate MethodKeywordSeparator is not the exact source `*` byte")
    return start, end


def _is_pin_marker_identity(node: Any) -> bool:
    """Identify the empty named Arg sentinel independently of its exact shape."""
    return (
        type(node) is dict
        and node.get("kind") == "Crystal::Arg"
        and type(node.get("fields")) is dict
        and type(node["fields"].get("name")) is str
        and node["fields"].get("name") == ""
        and type(node["fields"].get("external_name")) is str
        and node["fields"].get("external_name") == ""
    )


def _is_pin_marker_arg(node: Any) -> bool:
    fields = node.get("fields") if type(node) is dict else None
    return (
        _is_pin_marker_identity(node)
        and set(node) == _PIN_MARKER_NODE_KEYS
        and type(fields) is dict
        and set(fields) == {
            "name", "external_name", "has_default_value", "has_restriction", "has_annotations"
        }
        and type(fields["name"]) is str
        and fields["name"] == ""
        and type(fields["external_name"]) is str
        and fields["external_name"] == ""
        and type(fields["has_default_value"]) is bool
        and fields["has_default_value"] is False
        and type(fields["has_restriction"]) is bool
        and fields["has_restriction"] is False
        and type(fields["has_annotations"]) is bool
        and fields["has_annotations"] is False
        and node.get("children") == []
        and node.get("end_location") is None
        and node.get("name_location") is None
    )


def _byte_offset(location: Any, label: str) -> int:
    if type(location) is not dict or type(location.get("byte_offset")) is not int:
        raise MethodKeywordSeparatorProjectionError(f"{label} has no exact Pin byte location")
    return location["byte_offset"]


def validate_pin_ast(ast: Any, source: bytes | None, schema: str | None) -> None:
    if schema not in {None, METHOD_KEYWORD_SEPARATOR_SCHEMA}:
        raise MethodKeywordSeparatorProjectionError(f"unknown method keyword separator schema: {schema}")
    if type(ast) is not dict:
        if schema is not None:
            raise MethodKeywordSeparatorProjectionError("method keyword separator requires a Pin AST")
        return

    definitions: list[dict[str, Any]] = []
    pending: list[Any] = [ast]
    while pending:
        value = pending.pop()
        if type(value) is dict:
            if value.get("kind") == "Crystal::Def":
                definitions.append(value)
            pending.extend(value.values())
        elif type(value) is list:
            pending.extend(value)

    # Identify the empty-name sentinel at its owning Def position without
    # relying on any of the shape booleans that the strict check validates.
    marker_arg_candidates: list[dict[str, Any]] = []
    for definition in definitions:
        children = definition.get("children")
        if type(children) is not list:
            continue
        for child in children:
            if type(child) is dict and _is_pin_marker_identity(child.get("node")):
                marker_arg_candidates.append(child["node"])

    if schema is None:
        if marker_arg_candidates:
            raise MethodKeywordSeparatorProjectionError(
                "Crystal::Arg keyword-only marker requires method-keyword-separator-v1"
            )
        return
    if type(source) is not bytes:
        raise MethodKeywordSeparatorProjectionError("method keyword separator requires exact source bytes")
    if len(marker_arg_candidates) != 1 or not _is_pin_marker_arg(marker_arg_candidates[0]):
        raise MethodKeywordSeparatorProjectionError(
            "method-keyword-separator-v1 requires exactly one exact Pin keyword-only marker Arg"
        )

    marker = marker_arg_candidates[0]
    marker_start = _byte_offset(marker.get("location"), "Pin keyword-only marker")
    if not 0 <= marker_start < len(source) or source[marker_start:marker_start + 1] != b"*":
        raise MethodKeywordSeparatorProjectionError("Pin keyword-only marker location does not point at source `*`")

    owners: list[tuple[dict[str, Any], int, list[dict[str, Any]]]] = []
    for definition in definitions:
        fields = definition.get("fields")
        children = definition.get("children")
        if type(fields) is not dict or type(children) is not list:
            raise MethodKeywordSeparatorProjectionError("Pin Def has malformed fields or children")
        splat_index = fields.get("splat_index")
        args_by_index: dict[int, dict[str, Any]] = {}
        for child in children:
            if type(child) is not dict or type(child.get("edge")) is not str:
                raise MethodKeywordSeparatorProjectionError("Pin Def has a malformed child edge")
            match = re.fullmatch(r"args\[(0|[1-9][0-9]*)\]", child["edge"])
            if match is None:
                continue
            index = int(match.group(1))
            node = child.get("node")
            if index in args_by_index or type(node) is not dict:
                raise MethodKeywordSeparatorProjectionError("Pin Def has duplicate or malformed argument edges")
            args_by_index[index] = node
        if _is_exact_int(splat_index):
            ordered = [args_by_index[index] for index in range(len(args_by_index)) if index in args_by_index]
            if len(ordered) != len(args_by_index):
                raise MethodKeywordSeparatorProjectionError("Pin Def argument indices are not dense")
            owners.append((definition, splat_index, ordered))

    if len(owners) != 1:
        raise MethodKeywordSeparatorProjectionError("Pin AST must have one Def owning the keyword-only marker")
    definition, splat_index, ordered_args = owners[0]
    if (
        not 0 <= splat_index < len(ordered_args)
        or ordered_args[splat_index] is not marker
        or splat_index >= len(ordered_args) - 1
    ):
        raise MethodKeywordSeparatorProjectionError("Pin Def splat_index does not identify a non-final marker Arg")
    next_start = _byte_offset(ordered_args[splat_index + 1].get("location"), "Pin named suffix argument")
    if not marker_suffix_gap(source[marker_start + 1:next_start]):
        raise MethodKeywordSeparatorProjectionError("Pin marker is not followed by the exact admitted comma corridor")


def _is_exact_int(value: Any) -> bool:
    return type(value) is int
