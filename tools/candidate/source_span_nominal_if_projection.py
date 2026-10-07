"""Source-owned validator for nominal method If statements with an explicit else.

The selector admits only the legacy block-control layout already understood by
the frontend validator.  It derives the marker from the complete source and
candidate child spans; a selector string or an `else` substring is not proof.
"""

from __future__ import annotations

from typing import Any


SCHEMA = "nominal-if-else-v1"

_COMMON_FIELDS = {
    "ref",
    "kind",
    "span",
    "path_is_absolute",
    "is_struct",
    "is_abstract",
    "children",
}


class NominalIfProjectionError(ValueError):
    """Raised when the candidate does not own the selected If/else source form."""


def _fail(message: str) -> None:
    raise NominalIfProjectionError(message)


def _span(projector: Any, raw: Any, where: str) -> tuple[int, int]:
    if not isinstance(raw, dict):
        _fail(f"{where} is not a candidate node")
    value = raw.get("span")
    if (
        not isinstance(value, list)
        or len(value) != 2
        or not all(type(item) is int for item in value)
        or value[0] < 0
        or value[1] < value[0]
        or value[1] > len(projector.source)
    ):
        _fail(f"{where} has an invalid source span")
    return value[0], value[1]


def _children(raw: Any, where: str) -> list[dict[str, Any]]:
    if not isinstance(raw, dict) or not isinstance(raw.get("children"), list):
        _fail(f"{where} has no child list")
    children = raw["children"]
    if not all(isinstance(child, dict) for child in children):
        _fail(f"{where} has a malformed child")
    return children


def _kind(raw: Any) -> str | None:
    return raw.get("kind") if isinstance(raw, dict) else None


def _identifier_byte(byte: int) -> bool:
    return (
        byte >= 0x80
        or byte in {0x21, 0x3F, 0x5F}
        or 0x30 <= byte <= 0x39
        or 0x41 <= byte <= 0x5A
        or 0x61 <= byte <= 0x7A
    )


def _keyword(projector: Any, span: tuple[int, int], spelling: bytes, where: str) -> None:
    start, end = span
    source = projector.source
    if (
        start < 0
        or end > len(source)
        or end - start != len(spelling)
        or source[start:end] != spelling
        or (start > 0 and _identifier_byte(source[start - 1]))
        or (end < len(source) and _identifier_byte(source[end]))
    ):
        _fail(f"{where} must own its exact source keyword token")


def _skip_control_separators(source: bytes, start: int, finish: int) -> int | None:
    """Skip control trivia, requiring each bounded line comment to terminate."""
    if not 0 <= start <= finish <= len(source):
        return None
    cursor = start
    while cursor < finish:
        byte = source[cursor]
        if byte in (0x20, 0x09, 0x0A, 0x3B):  # space, tab, LF, semicolon
            cursor += 1
        elif byte == 0x0D:
            if cursor + 1 >= finish or source[cursor + 1] != 0x0A:
                return None
            cursor += 2
        elif byte == 0x23:  # line comment
            cursor += 1
            while cursor < finish and source[cursor] != 0x0A:
                cursor += 1
            if cursor == finish:
                # The target is not a lexical token if a comment can consume
                # the entire bounded corridor without reaching its newline.
                return None
        else:
            return cursor
    return cursor


def _has_required_control_separator(source: bytes, start: int, finish: int) -> bool:
    """Require the parser's newline/semicolon boundary, not horizontal trivia."""
    if _skip_control_separators(source, start, finish) != finish:
        return False
    cursor = start
    separated = False
    while cursor < finish:
        byte = source[cursor]
        if byte in (0x20, 0x09):
            cursor += 1
        elif byte == 0x0A or byte == 0x3B:
            separated = True
            cursor += 1
        elif byte == 0x0D:
            if cursor + 1 >= finish or source[cursor + 1] != 0x0A:
                return False
            separated = True
            cursor += 2
        elif byte == 0x23:
            cursor += 1
            while cursor < finish and source[cursor] != 0x0A:
                cursor += 1
            if cursor == finish:
                return False
        else:
            return False
    return separated


def _empty_then_nop(raw: dict[str, Any], span: tuple[int, int]) -> bool:
    return (
        _kind(raw) == "Nop"
        and span[0] == span[1]
        and set(raw) == _COMMON_FIELDS
        and all(raw.get(flag) is False for flag in ("path_is_absolute", "is_struct", "is_abstract"))
        and raw.get("children") == []
    )


def _skip_syntax_trivia(projector: Any, start: int, finish: int, where: str) -> None:
    if projector._skip_syntax_trivia(start, finish) != finish:
        _fail(f"{where} is not source trivia")


def validate_explicit_else(projector: Any, raw: Any) -> tuple[dict[str, Any], int]:
    """Validate one direct block If and return its exact Pin fields and marker byte."""
    if not isinstance(raw, dict) or raw.get("kind") != "If":
        _fail("nominal-if-else-v1 reached a non-If node")
    expected_fields = _COMMON_FIELDS | {"end_span"}
    if set(raw) != expected_fields:
        _fail("If has unexpected candidate metadata")
    if any(raw.get(flag) is not False for flag in ("path_is_absolute", "is_struct", "is_abstract")):
        _fail("If has unexpected candidate flags")

    children = _children(raw, "If")
    if len(children) != 3 or _kind(children[2]) == "Nop":
        _fail("explicit-else projection requires condition, then, and authored else children")
    control_start, control_end = _span(projector, raw, "If")
    condition_span = _span(projector, children[0], "If condition")
    then_span = _span(projector, children[1], "If then body")
    else_span = _span(projector, children[2], "If else body")

    end_value = raw.get("end_span")
    if (
        not isinstance(end_value, list)
        or len(end_value) != 2
        or not all(type(item) is int for item in end_value)
    ):
        _fail("If has no valid end_span")
    end_span = (end_value[0], end_value[1])
    if end_span[1] <= end_span[0] or end_span[1] != control_end:
        _fail("If end_span does not own the control endpoint")
    _keyword(projector, (control_start, control_start + 2), b"if", "If keyword")
    _keyword(projector, end_span, b"end", "If end keyword")

    empty_then = _empty_then_nop(children[1], then_span)
    if not (
        control_start < condition_span[0] < condition_span[1]
        <= then_span[0] <= then_span[1]
        <= else_span[0] < else_span[1]
        <= end_span[0]
        and (then_span[0] < then_span[1] or empty_then)
    ):
        _fail("If children are not source ordered with a nonempty else body")
    _skip_syntax_trivia(
        projector,
        control_start + len(b"if"),
        condition_span[0],
        "If keyword/condition boundary",
    )
    source = projector.source
    if not _has_required_control_separator(source, condition_span[1], then_span[0]):
        _fail("If condition/then boundary lacks a required newline or semicolon")

    ending_start = end_span[0]
    marker_start = then_span[1] if empty_then else _skip_control_separators(source, then_span[1], ending_start)
    if marker_start is None or marker_start >= ending_start:
        _fail("If then body has no source-owned else marker")
    if empty_then and then_span[0] != marker_start:
        _fail("empty If then Nop must be anchored at the source-owned else marker")
    if not empty_then and not _has_required_control_separator(source, then_span[1], marker_start):
        _fail("If then/else boundary lacks a required newline or semicolon")
    marker_span = (marker_start, marker_start + len(b"else"))
    _keyword(projector, marker_span, b"else", "If else marker")
    if not _has_required_control_separator(source, marker_span[1], else_span[0]):
        _fail("If else marker/body boundary lacks a required newline or semicolon")
    if not _has_required_control_separator(source, else_span[1], ending_start):
        _fail("If else body/end boundary lacks a required newline or semicolon")

    return {"ternary": False, "else_location": projector.positions.at(marker_start)}, marker_start


def validate_pin_else_location(value: Any) -> bool:
    """Check the Pin Location shape for a non-null If else_location field."""
    return (
        isinstance(value, dict)
        and set(value) == {"filename", "line", "column", "byte_offset"}
        and value.get("filename") == "<source>"
        and type(value.get("line")) is int
        and value["line"] >= 1
        and type(value.get("column")) is int
        and value["column"] >= 1
        and type(value.get("byte_offset")) is int
        and value["byte_offset"] >= 0
    )
