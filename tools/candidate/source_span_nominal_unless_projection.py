"""Source-owned validator for nominal method Unless statements with an else.

This helper authenticates only the candidate Unless node's source geometry.
The caller must establish the active owner/profile permission before calling
it; the selector alone does not authorize an Unless branch.
"""

from __future__ import annotations

from typing import Any


SCHEMA = "nominal-unless-else-v1"

_COMMON_FIELDS = {
    "ref",
    "kind",
    "span",
    "path_is_absolute",
    "is_struct",
    "is_abstract",
    "children",
}


class NominalUnlessProjectionError(ValueError):
    """Raised when the candidate does not own the selected Unless/else form."""


def _fail(message: str) -> None:
    raise NominalUnlessProjectionError(message)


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


def _codepoint_width(source: bytes, offset: int) -> int:
    first = source[offset]
    if first < 0x80:
        return 1
    if first < 0xE0:
        return 2
    if first < 0xF0:
        return 3
    return 4


def _skip_plain_string(source: bytes, start: int) -> int | None:
    cursor = start + 1
    while cursor < len(source):
        byte = source[cursor]
        if byte == ord('"'):
            return cursor + 1
        if byte in (0, 0x0A, 0x0D, ord("\\")):
            return None
        if byte == ord("#") and cursor + 1 < len(source) and source[cursor + 1] in b"{@$":
            return None
        cursor += _codepoint_width(source, cursor)
    return None


def _authored_keyword(projector: Any, start: int, spelling: bytes, where: str) -> None:
    """Require a keyword offset reached by a bounded source-origin scan.

    This is deliberately not a second parser: it only proves the selected
    bytes are not inside a comment or supported plain string. Unknown lexical
    forms before the target fail closed.
    """
    source = projector.source
    _keyword(projector, (start, start + len(spelling)), spelling, where)
    try:
        source.decode("utf-8")
    except UnicodeDecodeError:
        _fail(f"{where} source is not valid UTF-8")

    cursor = 0
    while cursor < start:
        byte = source[cursor]
        if byte == ord("#"):
            if source.startswith(b"#<loc:", cursor):
                _fail(f"{where} follows unsupported source metadata")
            end = cursor + 1
            while end < len(source) and source[end] not in (0x0A, 0x0D):
                if source[end] == 0:
                    _fail(f"{where} follows an unsupported NUL byte")
                end += _codepoint_width(source, end)
            if end >= len(source):
                _fail(f"{where} is inside or follows an unterminated line comment")
            if source[end] == 0x0D:
                if end + 1 >= len(source) or source[end + 1] != 0x0A:
                    _fail(f"{where} follows a non-CRLF carriage return")
                end += 1
            if start < end + 1:
                _fail(f"{where} is inside a line comment")
            cursor = end + 1
            continue
        if byte == ord('"'):
            end = _skip_plain_string(source, cursor)
            if end is None:
                _fail(f"{where} follows an unsupported or unterminated string")
            if start < end:
                _fail(f"{where} is inside a string")
            cursor = end
            continue
        if (
            byte in (ord("'"), ord("%"), ord("/"), ord("\\"), ord("`"))
            or source.startswith(b"<<", cursor)
            or source.startswith(b"{{", cursor)
        ):
            _fail(f"{where} follows an unsupported lexical form")
        if byte == 0:
            _fail(f"{where} follows an unsupported NUL byte")
        if byte == 0x0D:
            if cursor + 1 >= start or source[cursor + 1] != 0x0A:
                _fail(f"{where} follows a non-CRLF carriage return")
            cursor += 2
            continue
        width = _codepoint_width(source, cursor)
        if cursor + width > start:
            _fail(f"{where} begins inside a UTF-8 codepoint")
        cursor += width

    if cursor != start:
        _fail(f"{where} offset is not an authored source boundary")


def _skip_control_separators(source: bytes, start: int, finish: int) -> int | None:
    """Skip complete LF/CRLF, semicolon, horizontal, and line-comment trivia."""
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
                # Without the newline the bounded target could be comment text.
                return None
        else:
            return cursor
    return cursor


def _has_required_control_separator(source: bytes, start: int, finish: int) -> bool:
    """Require a newline or semicolon in an otherwise complete trivia gap."""
    if _skip_control_separators(source, start, finish) != finish:
        return False
    cursor = start
    separated = False
    while cursor < finish:
        byte = source[cursor]
        if byte in (0x20, 0x09):
            cursor += 1
        elif byte in (0x0A, 0x3B):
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
    """Validate an explicit-else Unless and return its Pin fields/marker byte."""
    if not isinstance(raw, dict) or raw.get("kind") != "Unless":
        _fail("nominal-unless-else-v1 reached a non-Unless node")
    expected_fields = _COMMON_FIELDS | {"end_span"}
    if set(raw) != expected_fields:
        _fail("Unless has unexpected candidate metadata")
    if any(raw.get(flag) is not False for flag in ("path_is_absolute", "is_struct", "is_abstract")):
        _fail("Unless has unexpected candidate flags")

    children = _children(raw, "Unless")
    if len(children) != 3 or _kind(children[2]) == "Nop":
        _fail("explicit-else projection requires condition, then, and authored else children")
    control_start, control_end = _span(projector, raw, "Unless")
    condition_span = _span(projector, children[0], "Unless condition")
    then_span = _span(projector, children[1], "Unless then body")
    else_span = _span(projector, children[2], "Unless else body")

    end_value = raw.get("end_span")
    if (
        not isinstance(end_value, list)
        or len(end_value) != 2
        or not all(type(item) is int for item in end_value)
    ):
        _fail("Unless has no valid end_span")
    end_span = (end_value[0], end_value[1])
    if end_span[1] <= end_span[0] or end_span[1] != control_end:
        _fail("Unless end_span does not own the control endpoint")
    _authored_keyword(projector, control_start, b"unless", "Unless keyword")
    _keyword(projector, end_span, b"end", "Unless end keyword")

    empty_then = _empty_then_nop(children[1], then_span)
    if not (
        control_start < condition_span[0] < condition_span[1]
        <= then_span[0] <= then_span[1]
        <= else_span[0] < else_span[1]
        <= end_span[0]
        and (then_span[0] < then_span[1] or empty_then)
    ):
        _fail("Unless children are not source ordered with a nonempty else body")
    _skip_syntax_trivia(
        projector,
        control_start + len(b"unless"),
        condition_span[0],
        "Unless keyword/condition boundary",
    )
    source = projector.source
    if not _has_required_control_separator(source, condition_span[1], then_span[0]):
        _fail("Unless condition/then boundary lacks a required newline or semicolon")

    ending_start = end_span[0]
    marker_start = then_span[1] if empty_then else _skip_control_separators(source, then_span[1], ending_start)
    if marker_start is None or marker_start >= ending_start:
        _fail("Unless then body has no source-owned else marker")
    if empty_then and then_span[0] != marker_start:
        _fail("empty Unless then Nop must be anchored at the source-owned else marker")
    if not empty_then and not _has_required_control_separator(source, then_span[1], marker_start):
        _fail("Unless then/else boundary lacks a required newline or semicolon")
    marker_span = (marker_start, marker_start + len(b"else"))
    _keyword(projector, marker_span, b"else", "Unless else marker")
    if not _has_required_control_separator(source, marker_span[1], else_span[0]):
        _fail("Unless else marker/body boundary lacks a required newline or semicolon")
    if not _has_required_control_separator(source, else_span[1], ending_start):
        _fail("Unless else body/end boundary lacks a required newline or semicolon")

    return {"else_location": projector.positions.at(marker_start)}, marker_start


def validate_pin_else_location(value: Any) -> bool:
    """Check Pin's non-null Location shape; this does not prove source ownership."""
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
