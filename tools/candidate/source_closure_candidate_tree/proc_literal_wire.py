"""Narrow source-bound transport checks for the ProcLiteral node family.

This validates v4 wire topology and delimiter/source relationships. It does
not repeat parser ownership policy, type checking, normalization, or AST parity.
"""
from __future__ import annotations

from typing import Any


PROC_KINDS = {
    "ProcLiteral",
    "ProcLiteralArrow",
    "ProcLiteralParameter",
    "ProcLiteralBody",
}
_HORIZONTAL = b" \t"


class ProcLiteralWireError(ValueError):
    pass


def _metadata_is_empty(node: dict[str, Any], *, parameter: bool = False) -> None:
    if not parameter and (node["name"] is not None or node["name_span"] is not None):
        raise ProcLiteralWireError("Proc-family structural node carries name metadata")
    for field in ("value", "call_form", "visibility", "end_span", "integer_literal", "header_span"):
        if node[field] is not None:
            raise ProcLiteralWireError(f"Proc-family node carries unexpected {field}")
    for field in ("path_is_absolute", "is_struct", "is_abstract"):
        if node[field] is not False:
            raise ProcLiteralWireError(f"Proc-family node carries unexpected {field}")
    if node["block_parameters"] != []:
        raise ProcLiteralWireError("Proc-family node carries block parameters")
    if parameter:
        if type(node["name"]) is not str or not node["name"]:
            raise ProcLiteralWireError("ProcLiteralParameter has no exact name")
        raw_name_span = node["name_span"]
        if type(raw_name_span) is not dict:
            raise ProcLiteralWireError("ProcLiteralParameter has no name span")
        start = raw_name_span.get("start_byte")
        end = raw_name_span.get("end_byte")
        if type(start) is not int or type(end) is not int or start < 0 or end <= start:
            raise ProcLiteralWireError("ProcLiteralParameter has an invalid name span")


def _horizontal_only(source: bytes, start: int, end: int) -> bool:
    return 0 <= start <= end <= len(source) and all(byte in _HORIZONTAL for byte in source[start:end])


def _skip_horizontal(source: bytes, cursor: int, end: int) -> int:
    while cursor < end and source[cursor] in _HORIZONTAL:
        cursor += 1
    return cursor


def _expect(source: bytes, offset: int, token: bytes, limit: int, label: str) -> int:
    if offset < 0 or offset + len(token) > limit or source[offset : offset + len(token)] != token:
        raise ProcLiteralWireError(f"ProcLiteral source is missing {label}")
    return offset + len(token)


def _validate_parameter(
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    spans: list[tuple[int, int]],
    parameter_index: int,
    source: bytes,
) -> None:
    parameter = nodes[parameter_index]
    _metadata_is_empty(parameter, parameter=True)
    parameter_start, parameter_end = spans[parameter_index]
    if len(child_slots[parameter_index]) != 1:
        raise ProcLiteralWireError("ProcLiteralParameter must have exactly one type child")
    raw_name_span = parameter["name_span"]
    name_start = raw_name_span["start_byte"]
    name_end = raw_name_span["end_byte"]
    if name_start != parameter_start or name_end > parameter_end or parameter_end > len(source):
        raise ProcLiteralWireError("ProcLiteralParameter name is outside its source layout")
    if source[name_start:name_end] != parameter["name"].encode("utf-8"):
        raise ProcLiteralWireError("ProcLiteralParameter name does not match source bytes")

    type_index = child_slots[parameter_index][0]
    type_node = nodes[type_index]
    type_start, type_end = spans[type_index]
    if type_start <= name_end or type_end != parameter_end:
        raise ProcLiteralWireError("ProcLiteralParameter type does not follow its name")
    colon = source.find(b":", name_end, type_start)
    if colon < 0 or not _horizontal_only(source, name_end, colon) or not _horizontal_only(
        source, colon + 1, type_start
    ):
        raise ProcLiteralWireError("ProcLiteralParameter restriction has unsupported trivia")

    if type_node["kind"] == "Path":
        return
    if type_node["kind"] != "NilableType":
        raise ProcLiteralWireError("ProcLiteralParameter type is outside the v4 Path subset")
    type_children = child_slots[type_index]
    if len(type_children) != 1 or nodes[type_children[0]]["kind"] != "Path":
        raise ProcLiteralWireError("ProcLiteralParameter nilable type is not one Path")
    path_start, path_end = spans[type_children[0]]
    if path_start != type_start or path_end + 1 != type_end or source[path_end:type_end] != b"?":
        raise ProcLiteralWireError("ProcLiteralParameter nilable type source is not exact")


def _validate_proc(
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    spans: list[tuple[int, int]],
    proc_index: int,
    source: bytes,
) -> None:
    proc = nodes[proc_index]
    _metadata_is_empty(proc)
    proc_start, proc_end = spans[proc_index]
    children = child_slots[proc_index]
    if len(children) < 3:
        raise ProcLiteralWireError("ProcLiteral requires Arrow, a Parameter, and Body")
    arrow_index, body_index = children[0], children[-1]
    parameter_indices = children[1:-1]
    arrow, body = nodes[arrow_index], nodes[body_index]
    _metadata_is_empty(arrow)
    _metadata_is_empty(body)
    if arrow["kind"] != "ProcLiteralArrow" or body["kind"] != "ProcLiteralBody":
        raise ProcLiteralWireError("ProcLiteral children are not ordered Arrow, Parameters, Body")
    arrow_start, arrow_end = spans[arrow_index]
    body_start, body_end = spans[body_index]
    if len(child_slots[arrow_index]) != 0 or len(child_slots[body_index]) != 1:
        raise ProcLiteralWireError("ProcLiteral Arrow/Body child shape is invalid")
    if proc_start != arrow_start or proc_end != body_end:
        raise ProcLiteralWireError("ProcLiteral span does not cover Arrow through Body")
    if arrow_end - arrow_start != 2 or source[arrow_start:arrow_end] != b"->":
        raise ProcLiteralWireError("ProcLiteralArrow is not the exact adjacent `->` token")
    if body_end - body_start < 2 or source[body_start : body_start + 1] != b"{":
        raise ProcLiteralWireError("ProcLiteralBody has no exact opening brace")
    if source[body_end - 1 : body_end] != b"}":
        raise ProcLiteralWireError("ProcLiteralBody has no exact closing brace")
    if any(marker in source[proc_start:proc_end] for marker in (b"\n", b"\r", b"#")):
        raise ProcLiteralWireError("ProcLiteral source crosses a line or comment boundary")

    cursor = _skip_horizontal(source, arrow_end, body_start)
    cursor = _expect(source, cursor, b"(", body_start, "opening parameter parenthesis")
    cursor = _skip_horizontal(source, cursor, body_start)
    for position, parameter_index in enumerate(parameter_indices):
        parameter_start, parameter_end = spans[parameter_index]
        if nodes[parameter_index]["kind"] != "ProcLiteralParameter" or parameter_start != cursor:
            raise ProcLiteralWireError("ProcLiteralParameter is not source-adjacent in order")
        _validate_parameter(nodes, child_slots, spans, parameter_index, source)
        cursor = _skip_horizontal(source, parameter_end, body_start)
        if position + 1 < len(parameter_indices):
            cursor = _expect(source, cursor, b",", body_start, "parameter comma")
            cursor = _skip_horizontal(source, cursor, body_start)
        else:
            cursor = _expect(source, cursor, b")", body_start, "closing parameter parenthesis")
            cursor = _skip_horizontal(source, cursor, body_start)
    if cursor != body_start:
        raise ProcLiteralWireError("ProcLiteralBody is not adjacent to the parameter list")

    expression_index = child_slots[body_index][0]
    expression_start, expression_end = spans[expression_index]
    if (
        expression_start <= body_start
        or expression_end >= body_end
        or not _horizontal_only(source, body_start + 1, expression_start)
        or not _horizontal_only(source, expression_end, body_end - 1)
    ):
        raise ProcLiteralWireError("ProcLiteralBody does not contain one exact braced expression")


def validate_proc_literal_wire(
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    spans: list[tuple[int, int]],
    source_bytes: bytes,
) -> None:
    """Validate v4 Proc-family topology and exact source delimiter layout."""
    if type(source_bytes) is not bytes:
        raise ProcLiteralWireError("ProcLiteral validation requires exact source bytes")
    if len(nodes) != len(child_slots) or len(nodes) != len(spans):
        raise ProcLiteralWireError("ProcLiteral validation inputs have inconsistent counts")
    parents: list[tuple[int, int] | None] = [None] * len(nodes)
    for parent_index, children in enumerate(child_slots):
        for slot, child_index in enumerate(children):
            if type(child_index) is not int or not 0 <= child_index < len(nodes):
                raise ProcLiteralWireError("ProcLiteral topology contains an invalid child ref")
            if parents[child_index] is not None:
                raise ProcLiteralWireError("ProcLiteral helper node has multiple parents")
            parents[child_index] = (parent_index, slot)

    helper_kinds = PROC_KINDS - {"ProcLiteral"}
    for index, node in enumerate(nodes):
        kind = node.get("kind")
        if kind == "ProcLiteral":
            _validate_proc(nodes, child_slots, spans, index, source_bytes)
        elif kind in helper_kinds:
            parent = parents[index]
            if parent is None or nodes[parent[0]].get("kind") != "ProcLiteral":
                raise ProcLiteralWireError(f"{kind} is orphaned from a ProcLiteral")
            owner_children = child_slots[parent[0]]
            slot = parent[1]
            if kind == "ProcLiteralArrow" and slot != 0:
                raise ProcLiteralWireError("ProcLiteralArrow is not the first child")
            if kind == "ProcLiteralParameter" and not 0 < slot < len(owner_children) - 1:
                raise ProcLiteralWireError("ProcLiteralParameter is outside ordered parameter slots")
            if kind == "ProcLiteralBody" and slot != len(owner_children) - 1:
                raise ProcLiteralWireError("ProcLiteralBody is not the final child")
