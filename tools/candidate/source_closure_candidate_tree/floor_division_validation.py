"""Source-authenticated shape checks for binary ``//`` v4 Call nodes.

This helper validates transport shape and exact source ownership. It does not
grant parser ownership or Pin parity; the selected source-span projector
performs the latter against the complete captured AST.
"""
from __future__ import annotations

from typing import Any


_HORIZONTAL = b" \t"


class FloorDivisionWireError(ValueError):
    """A ``//`` Call node is not an exact source-bound binary operator."""


def _metadata_is_neutral(node: dict[str, Any]) -> bool:
    return (
        node["value"] is None
        and node["path_is_absolute"] is False
        and node["is_struct"] is False
        and node["is_abstract"] is False
        and node["visibility"] is None
        and node["end_span"] is None
        and node["integer_literal"] is None
        and node["header_span"] is None
        and node["block_parameters"] == []
    )


def _horizontal_only(source: bytes, start: int, end: int) -> bool:
    return 0 <= start <= end <= len(source) and all(byte in _HORIZONTAL for byte in source[start:end])


def _valid_span(value: Any, source_size: int, label: str) -> tuple[int, int]:
    if type(value) is not dict:
        raise FloorDivisionWireError(f"{label} is missing its exact source range")
    start = value.get("start_byte")
    end = value.get("end_byte")
    if (
        type(start) is not int or type(end) is not int
        or start < 0 or end <= start or end > source_size
    ):
        raise FloorDivisionWireError(f"{label} has an invalid non-empty source range")
    return start, end


def _validate_call(
    node: dict[str, Any],
    index: int,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    spans: list[tuple[int, int]],
    source: bytes,
) -> None:
    label = f"nodes[{index}]"
    if node.get("kind") != "Call" or node.get("call_form") != "Operator" or node.get("name") != "//":
        raise FloorDivisionWireError(f"{label} names `//` without the exact Call/Operator shape")
    if not _metadata_is_neutral(node):
        raise FloorDivisionWireError(f"{label} floor-division Call carries unrelated metadata")

    children = child_slots[index]
    if len(children) != 2:
        raise FloorDivisionWireError(f"{label} floor-division Call must have exactly two ordered operands")
    left_index, right_index = children
    left_start, left_end = spans[left_index]
    right_start, right_end = spans[right_index]
    call_start, call_end = spans[index]
    if left_start >= left_end or right_start >= right_end or left_end > right_start:
        raise FloorDivisionWireError(f"{label} floor-division operands are not source ordered")
    if (call_start, call_end) != (left_start, right_end):
        raise FloorDivisionWireError(f"{label} floor-division span does not cover both operands exactly")

    operator_start, operator_end = _valid_span(node.get("name_span"), len(source), f"{label}.name_span")
    if operator_end != operator_start + 2 or source[operator_start:operator_end] != b"//":
        raise FloorDivisionWireError(f"{label} name_span is not the exact two-byte `//` token")
    if not left_end <= operator_start or operator_end > right_start:
        raise FloorDivisionWireError(f"{label} name_span is outside its operand corridor")
    if not _horizontal_only(source, left_end, operator_start) or not _horizontal_only(
        source, operator_end, right_start
    ):
        raise FloorDivisionWireError(f"{label} floor-division operand gaps are not horizontal-only")

    # These spellings are different lexer/AST forms, not this binary Call.
    # Reject them even if a forged child range tries to make the suffix appear
    # to be an ordinary operand.
    if operator_end < len(source) and source[operator_end] in b"/=":
        raise FloorDivisionWireError(f"{label} floor-division token continues as another operator")


def _claims_floor_division(
    node: dict[str, Any],
    index: int,
    child_slots: list[list[int]],
    spans: list[tuple[int, int]],
    source: bytes,
) -> bool:
    """Recognize floor division from immutable source as well as mutable claims."""
    name_span = node.get("name_span")
    if isinstance(name_span, dict):
        span_start = name_span.get("start_byte")
        span_end = name_span.get("end_byte")
    elif isinstance(name_span, list) and len(name_span) == 2:
        span_start, span_end = name_span
    else:
        span_start = span_end = None

    span_claims_floor_division = (
        type(span_start) is int
        and type(span_end) is int
        and 0 <= span_start < span_end <= len(source)
        and source[span_start:span_end] == b"//"
    )
    if node.get("name") == "//" or span_claims_floor_division:
        return True

    children = child_slots[index]
    if len(children) != 2:
        return False
    child_ranges = [spans[child_index] for child_index in children]
    if any(
        type(start) is not int
        or type(end) is not int
        or start < 0
        or end <= start
        or end > len(source)
        for start, end in child_ranges
    ):
        return False
    first, second = sorted(child_ranges)
    if first[1] > second[0]:
        return False

    corridor = source[first[1]:second[0]]
    operator_start = corridor.find(b"//")
    if operator_start < 0 or corridor.find(b"//", operator_start + 2) >= 0:
        return False
    operator_end = operator_start + 2
    return all(byte in _HORIZONTAL for byte in corridor[:operator_start]) and all(
        byte in _HORIZONTAL for byte in corridor[operator_end:]
    )


def validate_floor_division_wire(
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    spans: list[tuple[int, int]],
    source_bytes: bytes,
) -> None:
    """Validate nodes claiming ``//`` or owning its source operand corridor."""
    if type(source_bytes) is not bytes:
        raise FloorDivisionWireError("floor-division validation requires exact source bytes")
    if len(nodes) != len(child_slots) or len(nodes) != len(spans):
        raise FloorDivisionWireError("floor-division validation inputs have inconsistent counts")
    for index, node in enumerate(nodes):
        if _claims_floor_division(node, index, child_slots, spans, source_bytes):
            _validate_call(node, index, nodes, child_slots, spans, source_bytes)
