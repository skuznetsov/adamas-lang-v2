"""Source-authentic projection checks for binary ``//`` Call nodes.

The helper is selected only by ``floor-division-v1``. It does not expand the
normalizer's generic binary-operator set or infer a parser result.
"""

from __future__ import annotations

from typing import Any


_HORIZONTAL = b" \t"


class FloorDivisionProjectionError(ValueError):
    """A candidate ``//`` Call does not own one exact binary source token."""


def _span(raw: Any, label: str) -> tuple[int, int]:
    if type(raw) is not dict:
        raise FloorDivisionProjectionError(f"{label} must be a candidate node")
    value = raw.get("span")
    if (
        not isinstance(value, list)
        or len(value) != 2
        or any(type(part) is not int for part in value)
        or value[0] < 0
        or value[1] <= value[0]
    ):
        raise FloorDivisionProjectionError(f"{label} has a malformed source span")
    return value[0], value[1]


def project_name_span(source: bytes, raw: dict[str, Any]) -> tuple[int, int]:
    """Validate a binary floor-division Call and return its exact token span."""
    if type(source) is not bytes:
        raise FloorDivisionProjectionError("floor-division projection requires exact source bytes")
    if (
        type(raw) is not dict
        or raw.get("kind") != "Call"
        or raw.get("call_form") != "Operator"
        or raw.get("name") != "//"
        or raw.get("path_is_absolute") is not False
        or raw.get("is_struct") is not False
        or raw.get("is_abstract") is not False
        or raw.get("value") is not None
        or raw.get("integer_literal") is not None
        or raw.get("end_span") is not None
        or raw.get("visibility") is not None
        or raw.get("header_span") is not None
        or raw.get("block_parameters", []) != []
    ):
        raise FloorDivisionProjectionError("floor division requires a neutral Call/Operator node named //")

    children = raw.get("children")
    if not isinstance(children, list) or len(children) != 2 or any(type(child) is not dict for child in children):
        raise FloorDivisionProjectionError("floor division requires exactly two ordered operands")
    call_start, call_end = _span(raw, "Call")
    left_start, left_end = _span(children[0], "left operand")
    right_start, right_end = _span(children[1], "right operand")
    if not (call_start == left_start and call_end == right_end and left_end <= right_start):
        raise FloorDivisionProjectionError("floor-division operands do not match the Call's ordered source envelope")
    if call_end > len(source):
        raise FloorDivisionProjectionError("floor-division Call span extends beyond its source")

    name_span = raw.get("name_span")
    if (
        not isinstance(name_span, list)
        or len(name_span) != 2
        or any(type(part) is not int for part in name_span)
    ):
        raise FloorDivisionProjectionError("floor-division Call requires its exact two-byte name_span")
    operator_start, operator_end = name_span
    if (
        operator_start < left_end
        or operator_end != operator_start + 2
        or operator_end > right_start
        or operator_end > len(source)
        or source[operator_start:operator_end] != b"//"
    ):
        raise FloorDivisionProjectionError("floor-division name_span must own exactly the source token //")
    if any(byte not in _HORIZONTAL for byte in source[left_end:operator_start]):
        raise FloorDivisionProjectionError("floor-division left operand gap must contain horizontal whitespace only")
    if any(byte not in _HORIZONTAL for byte in source[operator_end:right_start]):
        raise FloorDivisionProjectionError("floor-division right operand gap must contain horizontal whitespace only")
    if operator_end < len(source) and source[operator_end] in b"/=":
        raise FloorDivisionProjectionError("floor-division token cannot continue as /// or //=")
    return operator_start, operator_end
