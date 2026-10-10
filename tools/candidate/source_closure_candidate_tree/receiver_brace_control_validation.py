"""Source-first validation for the narrow postfix receiver-brace control lane.

This module does not change the v4 wire. It discovers the authored postfix
control and brace boundary from bytes, then requires the candidate tree to
retain the direct If/Unless -> CallWithBlock -> [receiver Call, Block] shape.
The admitted Block body is one existing-grammar Call or the measured
two-comparison And expression. It is not a general brace-block parser.
"""
from __future__ import annotations

from bisect import bisect_left
from dataclasses import dataclass
import importlib.util
from pathlib import Path
import re
import sys
from typing import Any


class ReceiverBraceControlError(ValueError):
    """A postfix receiver-brace source fact is missing or inconsistent."""


@dataclass(frozen=True)
class _Token:
    text: bytes
    start: int
    end: int
    line: int
    can_end: bool
    member: bool


@dataclass(frozen=True)
class ReceiverBraceControlFact:
    keyword: str
    keyword_start_byte: int
    keyword_end_byte: int
    condition_start_byte: int
    condition_end_byte: int
    receiver_start_byte: int
    receiver_end_byte: int
    method_name_start_byte: int
    method_name_end_byte: int
    brace_start_byte: int
    brace_end_byte: int
    header_start_byte: int
    header_end_byte: int
    parameter_name: str
    parameter_start_byte: int
    parameter_end_byte: int
    body_start_byte: int
    body_end_byte: int
    call_segments: tuple[tuple[bytes, int, int], ...]


@dataclass(frozen=True)
class ReceiverBraceControlPlan:
    controls_by_id: dict[int, ReceiverBraceControlFact]
    wrappers_by_id: dict[int, ReceiverBraceControlFact]
    blocks_by_id: dict[int, ReceiverBraceControlFact]
    facts: tuple[ReceiverBraceControlFact, ...]


_IDENTIFIER_BYTES = rb"(?:[A-Za-z_]|[^\x00-\x7f])(?:[A-Za-z0-9_]|[^\x00-\x7f])*"
# Match the completed-tree validator's admitted HexUInt8 spelling. The parser
# transiently strips underscores, but SyntaxSourceLayout rejects them before
# a SyntaxTree is admitted; the projection guard follows that immutable-tree
# boundary rather than parser-internal normalization.
_HEX_UINT8_BYTES = rb"0[xX][0-9A-Fa-f]+_u8"
_CALL_FORMS = frozenset({
    "Operator", "Implicit", "ParenthesizedDirect", "ImplicitArguments",
    "NominalProperty", "Receiver", "ReceiverParenthesized",
    "ReceiverParenthesizedShorthand", "IndexRead", "IndexReadSafe", "IndexWrite",
})
_OPERATORS = frozenset({"+", "-", "*", "&", "<", "<=", ">", ">=", "==", "!=", "//"})


def _fail(message: str) -> None:
    raise ReceiverBraceControlError(message)


def _valid_identifier_text(value: str) -> bool:
    if not value:
        return False
    codepoints = [ord(character) for character in value]
    first = codepoints[0]
    if not (first == 0x5F or 0x41 <= first <= 0x5A or 0x61 <= first <= 0x7A or first > 0x9F):
        return False
    return all(
        codepoint == 0x5F or 0x41 <= codepoint <= 0x5A or 0x61 <= codepoint <= 0x7A or
        0x30 <= codepoint <= 0x39 or codepoint > 0x9F
        for codepoint in codepoints[1:]
    )


def _hex_uint8_value(spelling: bytes) -> int | None:
    if re.fullmatch(_HEX_UINT8_BYTES, spelling) is None:
        return None
    digits = spelling[2:-3]
    normalized = digits.lstrip(b"0") or b"0"
    # Since the completed-tree domain is 0..255, any more than two
    # significant hexadecimal digits is already out of range. This also
    # keeps hostile 64 KiB leading-zero literals cheap to inspect.
    if len(normalized) > 2:
        return None
    try:
        value = int(normalized, 16)
    except ValueError:
        return None
    return value if 0 <= value <= 255 else None


def _id_start(byte: int) -> bool:
    return byte == 0x5F or 0x41 <= byte <= 0x5A or 0x61 <= byte <= 0x7A or byte >= 0x80


def _id_part(byte: int) -> bool:
    return _id_start(byte) or 0x30 <= byte <= 0x39


def _codepoint_width(source: bytes, offset: int) -> int:
    first = source[offset]
    if first < 0x80:
        return 1
    if first < 0xE0:
        return 2
    if first < 0xF0:
        return 3
    return 4


def _identifier_codepoint_ok(source: bytes, offset: int, *, start: bool) -> bool:
    width = _codepoint_width(source, offset)
    value = ord(source[offset:offset + width].decode("utf-8", "strict"))
    if start:
        return value == 0x5F or 0x41 <= value <= 0x5A or 0x61 <= value <= 0x7A or value > 0x9F
    return _identifier_codepoint_ok(source, offset, start=True) or 0x30 <= value <= 0x39


def _identifier(source: bytes, cursor: int) -> tuple[bytes, int] | None:
    if cursor >= len(source) or not _identifier_codepoint_ok(source, cursor, start=True):
        return None
    start = cursor
    cursor += _codepoint_width(source, cursor)
    while cursor < len(source) and _identifier_codepoint_ok(source, cursor, start=False):
        cursor += _codepoint_width(source, cursor)
    if cursor < len(source) and source[cursor] in (ord("?"), ord("!")):
        if source[cursor] != ord("!") or cursor + 1 >= len(source) or source[cursor + 1] != ord("="):
            cursor += 1
    return source[start:cursor], cursor


def _skip_quoted(source: bytes, cursor: int, quote: int) -> int:
    cursor += 1
    while cursor < len(source):
        byte = source[cursor]
        if byte == quote:
            return cursor + 1
        if byte == ord("\\"):
            cursor += 2
            continue
        cursor += 1
    # An unterminated quote cannot authenticate a later brace/control marker.
    return len(source)


def _lex(source: bytes) -> list[_Token]:
    if type(source) is not bytes:
        _fail("receiver-brace indexing requires exact source bytes")
    try:
        source.decode("utf-8", "strict")
    except UnicodeDecodeError as error:
        raise ReceiverBraceControlError("source is not strict UTF-8 while indexing receiver-brace controls") from error

    result: list[_Token] = []
    cursor = 0
    line = 0
    while cursor < len(source):
        byte = source[cursor]
        if byte in (0x20, 0x09, 0x0C):
            cursor += 1
            continue
        if byte in (0x0A, 0x0D):
            if byte == 0x0D and (cursor + 1 >= len(source) or source[cursor + 1] != 0x0A):
                _fail("bare carriage return is outside the receiver-brace byte profile")
            cursor += 2 if byte == 0x0D else 1
            line += 1
            continue
        if byte == ord("#"):
            while cursor < len(source) and source[cursor] not in (0x0A, 0x0D):
                cursor += 1
            continue
        start = cursor
        member = False
        if byte in (ord('"'), ord("'")):
            cursor = _skip_quoted(source, cursor, byte)
            text = b"<literal>"
            can_end = True
        elif byte == ord("@"):  # Existing ivar spellings must not expose suffix keywords.
            cursor += 1
            if cursor < len(source) and source[cursor] == ord("@"):
                cursor += 1
            if cursor < len(source) and _id_start(source[cursor]):
                cursor += 1
                while cursor < len(source) and _id_part(source[cursor]):
                    cursor += 1
            text = b"<literal>"
            can_end = True
        elif _identifier_codepoint_ok(source, cursor, start=True):
            found = _identifier(source, cursor)
            assert found is not None
            text, cursor = found
            previous_text = result[-1].text if result else b""
            member = previous_text in {b".", b"::", b":"}
            can_end = text not in {
                b"if", b"unless", b"while", b"until", b"then", b"else", b"elsif",
                b"end", b"do", b"when", b"class", b"def",
            }
            # The existing control parser admits value-less transfer/return
            # statements before postfix If/Unless (for example `return if`).
            if text in {b"return", b"break", b"next"}:
                can_end = True
        elif 0x30 <= byte <= 0x39:
            cursor += 1
            while cursor < len(source) and (0x30 <= source[cursor] <= 0x39 or _id_part(source[cursor]) or source[cursor] in b"._"):
                cursor += 1
            text = b"<literal>"
            can_end = True
        else:
            if source.startswith(b"::", cursor):
                text = b"::"
                cursor += 2
            elif source.startswith(b"=>", cursor) or source.startswith(b"&&", cursor) or source.startswith(b"||", cursor):
                text = source[cursor:cursor + 2]
                cursor += 2
            else:
                text = bytes((byte,))
                cursor += 1
            can_end = text in {b")", b"]", b"}"}
        token = _Token(text, start, cursor, line, can_end, member)
        result.append(token)
    return result


def _matching_brace(source: bytes, opening: int) -> int | None:
    depth = 0
    cursor = opening
    while cursor < len(source):
        byte = source[cursor]
        if byte in (ord('"'), ord("'")):
            cursor = _skip_quoted(source, cursor, byte)
            continue
        if byte == ord("#"):
            while cursor < len(source) and source[cursor] not in (0x0A, 0x0D):
                cursor += 1
            continue
        if byte == ord("{"):
            depth += 1
        elif byte == ord("}"):
            depth -= 1
            if depth == 0:
                return cursor + 1
            if depth < 0:
                return None
        cursor += 1
    return None


def _source_fact_after_control(
    source: bytes, keyword: _Token, tokens: list[_Token], token_starts: list[int],
) -> ReceiverBraceControlFact | None:
    cursor = _skip_horizontal(source, keyword.end, len(source))
    condition_start = cursor
    if cursor >= len(source) or not _identifier_codepoint_ok(source, cursor, start=True):
        return None
    while cursor < len(source):
        byte = source[cursor]
        if byte in (0x0A, 0x0D, ord(";")):
            return None
        if byte == ord("#"):
            return None
        if byte in (ord('"'), ord("'")):
            cursor = _skip_quoted(source, cursor, byte)
            continue
        if byte == ord("{"):
            brace_start = cursor
            header_cursor = _skip_horizontal(source, brace_start + 1, len(source))
            if header_cursor >= len(source) or source[header_cursor] != ord("|"):
                matched = _matching_brace(source, brace_start)
                if matched is None:
                    return None
                cursor = matched
                continue
            header_start = header_cursor
            parameter_start = _skip_horizontal(source, header_cursor + 1, len(source))
            parameter = _identifier(source, parameter_start)
            if parameter is None or parameter[0].endswith((b"?", b"!")):
                matched = _matching_brace(source, brace_start)
                if matched is None:
                    return None
                cursor = matched
                continue
            parameter_end = parameter[1]
            header_cursor = _skip_horizontal(source, parameter_end, len(source))
            if header_cursor >= len(source) or source[header_cursor] != ord("|"):
                matched = _matching_brace(source, brace_start)
                if matched is None:
                    return None
                cursor = matched
                continue
            header_end = header_cursor + 1
            brace_end = _matching_brace(source, brace_start)
            if brace_end is None:
                return None
            body_start = _skip_horizontal(source, header_end, brace_end - 1)
            body_end = brace_end - 1
            while body_end > body_start and source[body_end - 1] in (0x20, 0x09):
                body_end -= 1
            if body_start >= body_end:
                cursor = brace_end
                continue
            body = source[body_start:body_end]
            if b"\n" in body or b"\r" in body or b"\n" in source[header_end:body_end] or b"\r" in source[header_end:body_end]:
                cursor = brace_end
                continue
            # The opening brace is itself a lexer token at this byte. Select
            # the prior significant token (the receiver method name), not the
            # brace token that begins the callback.
            call_token_index = bisect_left(token_starts, brace_start) - 1
            if call_token_index < 1 or tokens[call_token_index].end > brace_start:
                cursor = brace_end
                continue
            method_token = tokens[call_token_index]
            dot_token = tokens[call_token_index - 1]
            if (
                not method_token.text
                or not _identifier_codepoint_ok(source, method_token.start, start=True)
                or not method_token.member
                or dot_token.text != b"."
                or any(byte not in (0x20, 0x09) for byte in source[method_token.end:brace_start])
                or not _valid_method_identifier(source[method_token.start:method_token.end])
            ):
                cursor = brace_end
                continue
            method_name = source[method_token.start:method_token.end]
            call_segments = ((method_name, method_token.start, method_token.end),)
            return ReceiverBraceControlFact(
                keyword=keyword.text.decode("ascii"),
                keyword_start_byte=keyword.start,
                keyword_end_byte=keyword.end,
                condition_start_byte=condition_start,
                condition_end_byte=brace_end,
                receiver_start_byte=condition_start,
                receiver_end_byte=method_token.start,
                method_name_start_byte=method_token.start,
                method_name_end_byte=method_token.end,
                brace_start_byte=brace_start,
                brace_end_byte=brace_end,
                header_start_byte=header_start,
                header_end_byte=header_end,
                parameter_name=parameter[0].decode("utf-8"),
                parameter_start_byte=parameter_start,
                parameter_end_byte=parameter_end,
                body_start_byte=body_start,
                body_end_byte=body_end,
                call_segments=call_segments,
            )
        cursor += 1
    return None


def discover_source_facts(source: bytes) -> tuple[ReceiverBraceControlFact, ...]:
    """Find source-authored postfix If/Unless receiver-brace facts only."""
    tokens = _lex(source)
    token_starts = [token.start for token in tokens]
    facts: list[ReceiverBraceControlFact] = []
    for index, token in enumerate(tokens):
        if token.member or token.text not in {b"if", b"unless"}:
            continue
        if index == 0:
            continue
        previous = tokens[index - 1]
        if previous.line != token.line or not previous.can_end:
            continue
        # A colon symbol and member-access keyword are not statement controls.
        if token.start and source[token.start - 1] in (ord("."), ord(":")):
            continue
        if token.end < len(source) and source[token.end] in (ord("?"), ord("!")):
            continue
        fact = _source_fact_after_control(source, token, tokens, token_starts)
        if fact is not None:
            facts.append(fact)
    facts.sort(key=lambda item: item.keyword_start_byte)
    return tuple(facts)


def source_has_receiver_brace_control(source: bytes) -> bool:
    return bool(discover_source_facts(source))


def _valid_method_identifier(value: bytes) -> bool:
    """Accept an authored Crystal method identifier including ?/! suffixes."""
    if not value:
        return False
    base = value[:-1] if value.endswith((b"?", b"!")) else value
    try:
        return _valid_identifier_text(base.decode("utf-8", "strict"))
    except UnicodeDecodeError:
        return False


def _call_name_matches_source(
    source: bytes,
    form: Any,
    name: Any,
    name_span: tuple[int, int] | None,
    child_spans: list[tuple[int, int]],
    body_span: tuple[int, int],
    child_facts: list[tuple[str, Any]] | None = None,
) -> bool:
    """Authenticate an existing CallForm's name, arity, and source envelope."""
    if form not in _CALL_FORMS or not isinstance(name, str):
        return False
    start, end = body_span
    if not 0 <= start < end <= len(source):
        return False
    if child_facts is not None and len(child_facts) != len(child_spans):
        return False
    # Direct Var children are source names, not just typed labels. This is
    # needed for strict-wire trees, where a changed Var.name can otherwise
    # retain a valid span and still look like the same CallForm.
    if child_facts is not None:
        for (kind, child_name), (child_start, child_end) in zip(child_facts, child_spans):
            if kind == "Var":
                if (not isinstance(child_name, str) or child_start >= child_end or
                        source[child_start:child_end] != child_name.encode("utf-8") or
                        not _valid_identifier_text(child_name)):
                    return False

    if name_span is not None:
        name_start, name_end = name_span
        if not start <= name_start <= name_end <= end:
            return False
        if name_start < name_end:
            if source[name_start:name_end] != name.encode("utf-8"):
                return False
        elif form in {"IndexRead", "IndexReadSafe", "IndexWrite"}:
            if name not in {"[]", "[]?", "[]="} or name_start >= end or source[name_start:name_start + 1] != b"[":
                return False
        else:
            return False
    elif form == "Operator":
        if name not in {"+", "-"} or len(child_spans) != 1:
            return False
    elif form not in {"IndexRead", "IndexReadSafe", "IndexWrite"}:
        # The immutable tree uses a null name span only for unary +/- Calls
        # and the existing bracket-call forms.
        return False

    if form == "Operator":
        if name not in _OPERATORS:
            return False
        if len(child_spans) == 1:
            if (name_span is not None or name not in {"+", "-"} or
                    source[start:start + len(name)] != name.encode("ascii")):
                return False
            child_start, child_end = child_spans[0]
            return start + len(name) <= child_start <= child_end == end and all(
                byte in (0x20, 0x09) for byte in source[start + len(name):child_start]
            )
        if len(child_spans) != 2 or name_span is None:
            return False
        (left_start, left_end), (right_start, right_end) = child_spans
        op_start, op_end = name_span
        if (left_start != start or right_end != end or left_end > op_start or
                op_end > right_start or source[op_start:op_end] != name.encode("ascii")):
            return False
        if name == "//" and (op_end < len(source) and source[op_end] in (ord("/"), ord("="))):
            return False
        return (_skip_syntax_trivia(source, left_end, op_start) == op_start and
                _skip_syntax_trivia(source, op_end, right_start) == right_start)

    if form in {"IndexRead", "IndexReadSafe", "IndexWrite"}:
        expected_name = {"IndexRead": "[]", "IndexReadSafe": "[]?", "IndexWrite": "[]="}[form]
        expected_arity = 3 if form == "IndexWrite" else 2
        if name != expected_name or len(child_spans) != expected_arity or name_span is None:
            return False
        bracket_start = name_span[0]
        receiver_start, receiver_end = child_spans[0]
        index_start, index_end = child_spans[1]
        if (name_span[0] != name_span[1] or receiver_start != start or
                receiver_end != bracket_start or bracket_start >= end or
                source[bracket_start:bracket_start + 1] != b"[" or
                index_start <= bracket_start or index_start >= index_end):
            return False
        if _skip_syntax_trivia(source, bracket_start + 1, index_start) != index_start:
            return False
        if form == "IndexWrite":
            value_start, value_end = child_spans[2]
            close = _skip_syntax_trivia(source, index_end, end)
            if (close is None or close >= end or source[close:close + 1] != b"]" or
                    value_start <= close or value_start >= value_end or value_end != end or
                    _skip_horizontal(source, close + 1, value_start) is None):
                return False
            equals = _skip_horizontal(source, close + 1, value_start)
            if (equals is None or equals >= value_start or source[equals:equals + 1] != b"=" or
                    (equals + 1 < len(source) and source[equals + 1] == ord("=")) or
                    _skip_syntax_trivia(source, index_end, close) != close or
                    _skip_horizontal(source, equals + 1, value_start) != value_start):
                return False
            return True
        safe = form == "IndexReadSafe"
        close = end - (2 if safe else 1)
        if (close <= bracket_start + 1 or index_end > close or
                source[close:close + 1] != b"]" or
                _skip_syntax_trivia(source, index_end, close) != close):
            return False
        if safe:
            return source[close + 1:end] == b"?"
        return end == close + 1

    if not _valid_method_identifier(name.encode("utf-8")) or name_span is None or name_span[0] == name_span[1]:
        return False
    name_start, name_end = name_span
    if not _valid_call_name_layout(source, form, name, child_spans, body_span, name_span):
        return False
    return source[name_start:name_end] == name.encode("utf-8")


def _skip_horizontal(source: bytes, start: int, end: int) -> int | None:
    if start > end:
        return None
    cursor = start
    while cursor < end and source[cursor] in (0x20, 0x09):
        cursor += 1
    return cursor


def _skip_syntax_trivia(source: bytes, start: int, end: int) -> int | None:
    if start > end:
        return None
    cursor = start
    while cursor < end:
        byte = source[cursor]
        if byte in (0x20, 0x09, 0x0A):
            cursor += 1
        elif byte == 0x0D:
            if cursor + 1 >= end or source[cursor + 1] != 0x0A:
                return None
            cursor += 2
        elif byte == ord("#"):
            cursor += 1
            while cursor < end and source[cursor] != 0x0A:
                cursor += 1
            if cursor == end:
                return None
        else:
            return cursor
    return cursor


def _matching_close(source: bytes, opening: int, end: int, left: int, right: int) -> int | None:
    expected = [right]
    cursor = opening + 1
    pairs = {ord("("): ord(")"), ord("["): ord("]"), ord("{"): ord("}")}
    while cursor < end:
        byte = source[cursor]
        if byte in (ord('"'), ord("'")):
            cursor = _skip_quoted(source, cursor, byte)
            continue
        if byte == ord("#"):
            while cursor < end and source[cursor] not in (0x0A, 0x0D):
                cursor += 1
            continue
        if byte in pairs:
            expected.append(pairs[byte])
        elif byte in (ord(")"), ord("]"), ord("}")):
            if not expected or expected[-1] != byte:
                return None
            expected.pop()
            if not expected:
                return cursor if byte == right else None
        cursor += 1
    return None


def _valid_direct_arguments(
    source: bytes, start_after_name: int, end: int, child_spans: list[tuple[int, int]],
) -> bool:
    opening = _skip_syntax_trivia(source, start_after_name, end)
    if opening is None or opening >= end or source[opening] != ord("(") or source[end - 1:end] != b")":
        return False
    closing = _matching_close(source, opening, end, ord("("), ord(")"))
    if closing != end - 1:
        return False
    cursor = opening + 1
    if not child_spans:
        return _skip_syntax_trivia(source, cursor, closing) == closing
    for index, (child_start, child_end) in enumerate(child_spans):
        if (child_start >= child_end or child_start < cursor or child_end > closing or
                _skip_syntax_trivia(source, cursor, child_start) != child_start):
            return False
        cursor = child_end
        if index + 1 < len(child_spans):
            comma = _skip_horizontal(source, cursor, closing)
            if comma is None or comma >= closing or source[comma:comma + 1] != b",":
                return False
            cursor = comma + 1
    tail = _skip_syntax_trivia(source, cursor, closing)
    if tail == closing:
        return True
    comma = _skip_horizontal(source, cursor, closing)
    return (comma is not None and comma < closing and source[comma:comma + 1] == b"," and
            _skip_horizontal(source, comma + 1, closing) == closing)


def _valid_receiver_gap(source: bytes, receiver_end: int, name_start: int) -> bool:
    dot = _skip_syntax_trivia(source, receiver_end, name_start)
    if dot is None or dot >= name_start or source[dot:dot + 1] != b".":
        return False
    return _skip_syntax_trivia(source, dot + 1, name_start) == name_start


def _valid_call_name_layout(
    source: bytes, form: str, name: str, child_spans: list[tuple[int, int]],
    body_span: tuple[int, int], name_span: tuple[int, int],
) -> bool:
    start, end = body_span
    name_start, name_end = name_span
    if form == "Implicit":
        return not child_spans and (start, end) == (name_start, name_end)
    if form == "ParenthesizedDirect":
        return start == name_start and _valid_direct_arguments(source, name_end, end, child_spans)
    if form == "ImplicitArguments":
        if len(child_spans) != 1:
            return False
        child_start, child_end = child_spans[0]
        return (start == name_start and end == child_end and name_end < child_start and
                _skip_horizontal(source, name_end, child_start) == child_start)
    if form == "NominalProperty":
        if name != "property" or start != name_start:
            return False
        if not child_spans:
            return end == name_end
        first_start, first_end = child_spans[0]
        if end != child_spans[-1][1] or not name_end < first_start or _skip_horizontal(source, name_end, first_start) != first_start:
            return False
        cursor = first_end
        for child_start, child_end in child_spans[1:]:
            if child_start >= child_end:
                return False
            comma = _skip_syntax_trivia(source, cursor, child_start)
            if comma is None or comma >= child_start or source[comma:comma + 1] != b"," or _skip_syntax_trivia(source, comma + 1, child_start) != child_start:
                return False
            cursor = child_end
        return True
    if form == "Receiver":
        if len(child_spans) != 1:
            return False
        receiver_start, receiver_end = child_spans[0]
        return start == receiver_start and end == name_end and _valid_receiver_gap(source, receiver_end, name_start)
    if form in {"ReceiverParenthesized", "ReceiverParenthesizedShorthand"}:
        if not child_spans:
            return False
        receiver_start, receiver_end = child_spans[0]
        if start != receiver_start or not _valid_receiver_gap(source, receiver_end, name_start):
            return False
        args = child_spans[1:]
        if form == "ReceiverParenthesizedShorthand":
            if len(args) != 1:
                return False
        return _valid_direct_arguments(source, name_end, end, args)
    return False


def _validate_raw_call_subtree(projector: Any, root: dict[str, Any]) -> None:
    """Authenticate every Call/Var and refuse nested block ownership nodes."""
    pending = [root]
    seen: set[int] = set()
    while pending:
        node = pending.pop()
        identity = id(node)
        if identity in seen:
            _fail("receiver-brace Call subtree contains cyclic or shared descendants")
        seen.add(identity)
        kind = _raw_kind(projector, node)
        if kind in {"Block", "CallWithBlock", "ShorthandBlock"}:
            _fail("receiver-brace Call subtree cannot contain a nested Block, CallWithBlock, or ShorthandBlock")
        children = _raw_children(projector, node)
        span = _raw_span(projector, node)
        if kind == "Var":
            name = node.get("name")
            if (not isinstance(name, str) or not _valid_identifier_text(name) or
                    projector.source[span[0]:span[1]] != name.encode("utf-8")):
                _fail("receiver-brace Call/Var subtree differs from source-authenticated geometry")
        elif kind == "Call":
            name_span_value = node.get("name_span")
            name_span = None if name_span_value is None else _raw_span(projector, node, "name_span")
            child_spans = [_raw_span(projector, child) for child in children]
            child_facts = [(_raw_kind(projector, child), child.get("name")) for child in children]
            if not _call_name_matches_source(
                projector.source, node.get("call_form"), node.get("name"), name_span,
                child_spans, span, child_facts,
            ):
                _fail("receiver-brace Call/Var subtree differs from source-authenticated geometry")
        pending.extend(children)


def _validate_wire_call_subtree(nodes, child_slots, spans, source, root_index: int) -> None:
    """Authenticate every strict-wire Call/Var and reject nested block nodes."""
    pending = [root_index]
    seen: set[int] = set()
    while pending:
        index = pending.pop()
        if index in seen:
            _fail("strict wire receiver-brace Call subtree contains cyclic descendants")
        seen.add(index)
        node = nodes[index]
        kind = node.get("kind")
        if kind in {"Block", "CallWithBlock", "ShorthandBlock"}:
            _fail("strict wire receiver-brace Call subtree cannot contain a nested Block, CallWithBlock, or ShorthandBlock")
        children = child_slots[index]
        if kind == "Var":
            name = node.get("name")
            start, end = spans[index]
            if (not isinstance(name, str) or not _valid_identifier_text(name) or
                    source[start:end] != name.encode("utf-8")):
                _fail("receiver-brace Call/Var subtree differs from source-authenticated geometry")
        elif kind == "Call":
            name_span_value = node.get("name_span")
            name_span = None
            if name_span_value is not None:
                if not isinstance(name_span_value, dict):
                    _fail("strict wire Call name_span must be a source range or null")
                name_start = name_span_value.get("start_byte")
                name_end = name_span_value.get("end_byte")
                if type(name_start) is not int or type(name_end) is not int:
                    _fail("strict wire Call name_span must contain exact byte offsets")
                name_span = (name_start, name_end)
            child_spans = [spans[child] for child in children]
            child_facts = [(nodes[child].get("kind"), nodes[child].get("name")) for child in children]
            if not _call_name_matches_source(
                source, node.get("call_form"), node.get("name"), name_span,
                child_spans, spans[index], child_facts,
            ):
                _fail("receiver-brace Call/Var subtree differs from source-authenticated geometry")
        pending.extend(children)


def _raw_span(projector: Any, node: dict[str, Any], field: str = "span") -> tuple[int, int]:
    return projector._span(node, field)


def _raw_kind(projector: Any, node: dict[str, Any]) -> str:
    return projector._child_kind(node)


def _raw_children(projector: Any, node: dict[str, Any]) -> list[dict[str, Any]]:
    return projector._children(node)


def _prepare_raw_owner_route(projector: Any, root: dict[str, Any]):
    helper = _load_elsif_helper()
    raw_nodes: list[dict[str, Any]] = []
    pending = [root]
    seen: set[int] = set()
    while pending:
        raw = pending.pop()
        if id(raw) in seen:
            _fail("receiver-brace owner tree is cyclic or shares a candidate node")
        seen.add(id(raw))
        raw_nodes.append(raw)
        pending.extend(reversed(_raw_children(projector, raw)))
    raw_index = {id(raw): index for index, raw in enumerate(raw_nodes)}
    wire_nodes = [
        helper._projector_node_row(raw, projector.source, f"receiver-brace owner node {index}")
        for index, raw in enumerate(raw_nodes)
    ]
    child_slots = [
        [raw_index[id(child)] for child in _raw_children(projector, raw)]
        for raw in raw_nodes
    ]
    for row, children in zip(wire_nodes, child_slots):
        row["children"] = children
    parents, parent_slots = helper._parent_tables(child_slots)
    try:
        tokens = helper._scan_tokens(projector.source, force_index=True)
        controls, def_ends, frames = helper._build_source_controls(tokens)
        maps = helper._source_maps(tokens, controls, frames, def_ends)
    except (ValueError, AssertionError) as error:
        raise ReceiverBraceControlError("method owner source cannot be authenticated by the bounded control index") from error
    return (helper, raw_nodes, raw_index, wire_nodes, child_slots, parents, parent_slots,
            tokens, controls, maps, def_ends)


def _raw_owner_route(projector: Any, control: dict[str, Any], prepared: Any) -> None:
    (helper, _raw_nodes, raw_index, wire_nodes, child_slots, parents, parent_slots,
     tokens, controls, maps, def_ends) = prepared
    control_index = raw_index[id(control)]
    # This lane never crosses an ordinary do/end callback or another
    # CallWithBlock, even though the shared method-route helper supports those
    # independent callback corridors for other projection families.
    current = control_index
    while True:
        parent = parents[current]
        if parent < 0:
            _fail("postfix receiver-brace control must be owned by an admitted method statement body")
        if wire_nodes[parent].get("kind") in {"Block", "CallWithBlock"}:
            _fail("postfix receiver-brace control cannot cross an enclosing callback")
        if wire_nodes[parent].get("kind") == "MethodBody":
            break
        current = parent
    if not helper._statement_route_to_method(
        control_index, wire_nodes, child_slots, parents, parent_slots,
        projector.source, len(projector.source), tokens, controls, maps, def_ends,
    ):
        _fail("postfix receiver-brace control must be owned by an admitted nominal method")


def _validate_raw_receiver_chain(projector: Any, call: dict[str, Any], fact: ReceiverBraceControlFact) -> None:
    name = fact.call_segments[0][0]
    if (
        _raw_kind(projector, call) != "Call"
        or call.get("call_form") != "Receiver"
        or call.get("name") != name.decode("utf-8")
        or _raw_span(projector, call) != (fact.condition_start_byte, fact.method_name_end_byte)
        or _raw_span(projector, call, "name_span") != (
            fact.method_name_start_byte, fact.method_name_end_byte,
        )
        or len(_raw_children(projector, call)) != 1
    ):
        _fail("postfix receiver-brace condition must retain its exact direct receiver Call")
    _validate_raw_call_subtree(projector, call)


def _validate_raw_body(projector: Any, block: dict[str, Any], fact: ReceiverBraceControlFact) -> None:
    body_children = _raw_children(projector, block)
    if len(body_children) != 1:
        _fail("receiver-brace Block must contain exactly one nonempty supported body expression")
    body = body_children[0]
    body_span = _raw_span(projector, body)
    if body_span != (fact.body_start_byte, fact.body_end_byte):
        _fail("receiver-brace Block body span must match its source-authenticated same-line body")
    source_body = projector.source[fact.body_start_byte:fact.body_end_byte]
    parameter = fact.parameter_name.encode("utf-8")
    if _raw_kind(projector, body) == "Call":
        call_span = _raw_span(projector, body)
        if call_span != (fact.body_start_byte, fact.body_end_byte):
            _fail("receiver-brace body Call must be one complete source-authenticated Call expression")
        _validate_raw_call_subtree(projector, body)
        return
    if _raw_kind(projector, body) != "And":
        _fail("receiver-brace body must be one ordinary Call or the measured comparison And")
    pattern = re.fullmatch(
        rb"(" + _IDENTIFIER_BYTES + rb")[ \t]*(>=)[ \t]*(" + _HEX_UINT8_BYTES + rb")[ \t]*&&[ \t]*"
        rb"(" + _IDENTIFIER_BYTES + rb")[ \t]*(<=)[ \t]*(" + _HEX_UINT8_BYTES + rb")",
        source_body,
    )
    children = _raw_children(projector, body)
    if pattern is None or pattern.group(1) != parameter or pattern.group(4) != parameter or len(children) != 2:
        _fail("receiver-brace And must be the exact ordered parameter-bound UInt8 range predicate")
    for index, (expected_operator, name_group, op_group, literal_group) in enumerate((
        (b">=", 1, 2, 3),
        (b"<=", 4, 5, 6),
    )):
        operator = children[index]
        operator_children = _raw_children(projector, operator)
        literal_spelling = pattern.group(literal_group)
        literal_value = _hex_uint8_value(literal_spelling)
        literal_start = pattern.start(literal_group)
        literal_end = pattern.end(literal_group)
        operator_start = fact.body_start_byte + pattern.start(op_group)
        operator_end = fact.body_start_byte + pattern.end(op_group)
        variable_start = fact.body_start_byte + pattern.start(name_group)
        variable_end = fact.body_start_byte + pattern.end(name_group)
        if (_raw_kind(projector, operator) != "Call" or operator.get("call_form") != "Operator" or
                operator.get("name") != expected_operator.decode("ascii") or len(operator_children) != 2 or
                _raw_span(projector, operator) != (variable_start, fact.body_start_byte + literal_end) or
                _raw_kind(projector, operator_children[0]) != "Var" or
                operator_children[0].get("name") != fact.parameter_name or
                _raw_span(projector, operator_children[0]) != (variable_start, variable_end) or
                _raw_span(projector, operator, "name_span") != (operator_start, operator_end)):
            _fail("receiver-brace comparison must bind its operator and left Var to source bytes")
        literal = operator_children[1]
        payload = literal.get("integer_literal")
        if (_raw_kind(projector, literal) != "NumberLiteral" or not isinstance(payload, dict) or
                payload.get("kind") != "HexUInt8" or payload.get("raw_spelling") != literal_spelling.decode("ascii") or
                type(payload.get("value")) is not int or payload.get("value") != literal_value or
                projector.source[fact.body_start_byte + literal_start:fact.body_start_byte + literal_end] != literal_spelling or
                _raw_span(projector, literal) != (fact.body_start_byte + literal_start, fact.body_start_byte + literal_end)):
            _fail("receiver-brace comparison right operand must be its exact source-owned HexUInt8 literal")


def validate_raw_fact(projector: Any, control: dict[str, Any], wrapper: dict[str, Any], fact: ReceiverBraceControlFact) -> None:
    control_children = _raw_children(projector, control)
    wrapper_children = _raw_children(projector, wrapper)
    if (_raw_kind(projector, control) != fact.keyword.title() or len(control_children) != 3 or
            control_children[0] is not wrapper or _raw_kind(projector, wrapper) != "CallWithBlock" or
            len(wrapper_children) != 2):
        _fail("source-authenticated postfix condition must retain direct If/Unless -> CallWithBlock -> [Call, Block]")
    call, block = wrapper_children
    if _raw_kind(projector, call) != "Call" or _raw_kind(projector, block) != "Block":
        _fail("source-authenticated receiver-brace wrapper must retain its receiver Call and Block")
    if _raw_span(projector, wrapper) != (fact.condition_start_byte, fact.condition_end_byte):
        _fail("CallWithBlock span must match the source-authenticated brace condition")
    if _raw_span(projector, block) != (fact.brace_start_byte, fact.brace_end_byte):
        _fail("Block span must match the source-authenticated opening and closing braces")
    if _raw_span(projector, block, "end_span") != (fact.brace_end_byte - 1, fact.brace_end_byte):
        _fail("Block end_span must be the independently matched closing brace")
    if _raw_span(projector, block, "header_span") != (fact.header_start_byte, fact.header_end_byte):
        _fail("Block header_span must match its source-authenticated simple pipe header")
    parameters = block.get("block_parameters")
    if (not isinstance(parameters, list) or len(parameters) != 1 or
            not isinstance(parameters[0], dict) or set(parameters[0]) != {"name", "name_span"} or
            parameters[0].get("name") != fact.parameter_name or
            _raw_span(projector, {"span": parameters[0].get("name_span")}) !=
            (fact.parameter_start_byte, fact.parameter_end_byte)):
        _fail("Block must retain the exact one-name source-authenticated parameter")
    _validate_raw_receiver_chain(projector, call, fact)
    if _raw_span(projector, call) != (fact.receiver_start_byte, fact.method_name_end_byte):
        _fail("receiver Call span must stop at the authored method name before the brace")
    then_end = _raw_span(projector, control_children[1])[1]
    if then_end > fact.keyword_start_byte or fact.keyword_end_byte >= fact.condition_start_byte:
        _fail("postfix control body and condition must surround the authored keyword")
    gap = projector.source[then_end:fact.condition_start_byte]
    if re.fullmatch(rb"[ \t]+" + fact.keyword.encode("ascii") + rb"[ \t]+", gap) is None:
        _fail("postfix control condition must follow its body through the exact authored keyword")
    if (_raw_span(projector, control) != (_raw_span(projector, control_children[1])[0], fact.condition_end_byte) or
            control.get("end_span") is not None or
            _raw_kind(projector, control_children[2]) != "Nop" or
            _raw_children(projector, control_children[2]) or
            _raw_span(projector, control_children[2]) != (fact.condition_end_byte, fact.condition_end_byte)):
        _fail("postfix control span and absent else slot must match the source-owned form")
    _validate_raw_body(projector, block, fact)


def build_receiver_brace_control_plan(source: bytes, root: dict[str, Any], projector: Any) -> ReceiverBraceControlPlan:
    facts = discover_source_facts(source)
    if not facts:
        return ReceiverBraceControlPlan({}, {}, {}, ())
    controls: dict[int, ReceiverBraceControlFact] = {}
    wrappers: dict[int, ReceiverBraceControlFact] = {}
    blocks: dict[int, ReceiverBraceControlFact] = {}
    prepared_owner_route = _prepare_raw_owner_route(projector, root)
    nodes = prepared_owner_route[1]
    raw_index = prepared_owner_route[2]
    matching_by_key: dict[tuple[str, int, int], list[tuple[dict[str, Any], dict[str, Any]]]] = {}
    for node in nodes:
        kind = _raw_kind(projector, node)
        if kind not in {"If", "Unless"}:
            continue
        children = _raw_children(projector, node)
        if len(children) != 3 or _raw_kind(projector, children[0]) != "CallWithBlock":
            continue
        wrapper_span = _raw_span(projector, children[0])
        key = (kind, wrapper_span[0], wrapper_span[1])
        matching_by_key.setdefault(key, []).append((node, children[0]))
    for fact in facts:
        matching = matching_by_key.get(
            (fact.keyword.title(), fact.condition_start_byte, fact.condition_end_byte),
            [],
        )
        if len(matching) != 1:
            _fail("authored postfix receiver-brace control is missing or duplicated in the candidate tree")
        control, wrapper = matching[0]
        validate_raw_fact(projector, control, wrapper, fact)
        _raw_owner_route(projector, control, prepared_owner_route)
        controls[id(control)] = fact
        wrappers[id(wrapper)] = fact
        blocks[id(_raw_children(projector, wrapper)[1])] = fact
    return ReceiverBraceControlPlan(controls, wrappers, blocks, facts)


def _load_elsif_helper():
    module_name = "_adamas_receiver_brace_elsif_source_owner"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    helper_path = Path(__file__).with_name("elsif_chain_validation.py")
    spec = importlib.util.spec_from_file_location(module_name, helper_path)
    if spec is None or spec.loader is None:
        _fail("cannot load the bounded method-owner source index")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(module_name, None)
        raise
    return module


def fact_for_control(plan: ReceiverBraceControlPlan | None, raw: dict[str, Any]) -> ReceiverBraceControlFact | None:
    return None if plan is None else plan.controls_by_id.get(id(raw))


def fact_for_wrapper(plan: ReceiverBraceControlPlan | None, raw: dict[str, Any]) -> ReceiverBraceControlFact | None:
    return None if plan is None else plan.wrappers_by_id.get(id(raw))


def validate_receiver_brace_control_wire(
    nodes: list[dict[str, Any]], child_slots: list[list[int]], spans: list[tuple[int, int]], source_bytes: bytes,
) -> None:
    facts = discover_source_facts(source_bytes)
    if not facts:
        return
    parents: list[int] = [-1] * len(nodes)
    parent_slots: list[int] = [-1] * len(nodes)
    for parent, children in enumerate(child_slots):
        for slot, child in enumerate(children):
            if parents[child] != -1:
                _fail("receiver-brace source guard received shared candidate topology")
            parents[child] = parent
            parent_slots[child] = slot
    owner_source_index = _prepare_wire_owner_index(source_bytes)
    for fact in facts:
        matches = [
            index for index, node in enumerate(nodes)
            if node.get("kind") == fact.keyword.title()
            and len(child_slots[index]) == 3
            and nodes[child_slots[index][0]].get("kind") == "CallWithBlock"
            and spans[child_slots[index][0]] == (fact.condition_start_byte, fact.condition_end_byte)
        ]
        if len(matches) != 1:
            _fail("source-authenticated postfix receiver-brace control is erased or retagged in the strict wire")
        control_index = matches[0]
        condition_index, then_index, else_index = child_slots[control_index]
        wrapper_children = child_slots[condition_index]
        if (
            len(wrapper_children) != 2
            or nodes[wrapper_children[0]].get("kind") != "Call"
            or nodes[wrapper_children[1]].get("kind") != "Block"
        ):
            _fail("strict wire postfix condition must retain CallWithBlock->[Call, Block]")
        call_index, block_index = wrapper_children
        _validate_wire_condition_call(nodes, child_slots, spans, call_index, fact, source_bytes)
        block_children = child_slots[block_index]
        block = nodes[block_index]
        if (spans[condition_index] != (fact.condition_start_byte, fact.condition_end_byte) or
                spans[block_index] != (fact.brace_start_byte, fact.brace_end_byte) or
                block.get("end_span") != _wire_range(fact.brace_end_byte - 1, fact.brace_end_byte) or
                block.get("header_span") != _wire_range(fact.header_start_byte, fact.header_end_byte) or
                not isinstance(block.get("block_parameters"), list) or
                len(block["block_parameters"]) != 1):
            _fail("strict wire Block spans/header/closing delimiter differ from immutable source facts")
        parameter = block["block_parameters"][0]
        if (not isinstance(parameter, dict) or set(parameter) != {"name", "name_span"} or
                parameter.get("name") != fact.parameter_name or
                parameter.get("name_span") != _wire_range(fact.parameter_start_byte, fact.parameter_end_byte)):
            _fail("strict wire Block parameter differs from immutable source facts")
        _validate_wire_body(nodes, child_slots, spans, source_bytes, block_children, fact)
        if (
            nodes[else_index].get("kind") != "Nop"
            or nodes[control_index].get("end_span") is not None
            or child_slots[else_index]
            or spans[else_index] != (fact.condition_end_byte, fact.condition_end_byte)
            or spans[control_index] != (spans[then_index][0], fact.condition_end_byte)
            or spans[then_index][1] > fact.keyword_start_byte
            or fact.keyword_end_byte >= fact.condition_start_byte
        ):
            _fail("strict wire postfix control span/body/else slot is not source-authenticated")
        gap = source_bytes[spans[then_index][1]:fact.condition_start_byte]
        if re.fullmatch(rb"[ \t]+" + fact.keyword.encode("ascii") + rb"[ \t]+", gap) is None:
            _fail("strict wire postfix marker does not match the authored control keyword")
        _validate_wire_method_owner(
            nodes, child_slots, parents, parent_slots, control_index, owner_source_index,
        )


def _wire_range(start: int, end: int) -> dict[str, Any]:
    return {"revision_ref": "r0", "start_byte": start, "end_byte": end}


def _validate_wire_condition_call(nodes, child_slots, spans, call_index, fact, source):
    name = fact.call_segments[0][0].decode("utf-8")
    call = nodes[call_index]
    if (
        call.get("kind") != "Call"
        or call.get("call_form") != "Receiver"
        or call.get("name") != name
        or call.get("name_span") != _wire_range(fact.method_name_start_byte, fact.method_name_end_byte)
        or spans[call_index] != (fact.condition_start_byte, fact.method_name_end_byte)
        or len(child_slots[call_index]) != 1
    ):
        _fail("strict wire condition must retain the exact source-authenticated direct receiver Call")
    _validate_wire_call_subtree(nodes, child_slots, spans, source, call_index)


def _validate_wire_body(nodes, child_slots, spans, source, body_children, fact):
    if len(body_children) != 1:
        _fail("strict wire receiver-brace Block must have one supported body node")
    body_index = body_children[0]
    if spans[body_index] != (fact.body_start_byte, fact.body_end_byte):
        _fail("strict wire receiver-brace body span differs from its immutable source fact")
    body = source[fact.body_start_byte:fact.body_end_byte]
    parameter = fact.parameter_name.encode("utf-8")
    if nodes[body_index].get("kind") == "Call":
        _validate_wire_call_subtree(nodes, child_slots, spans, source, body_index)
        return
    match = re.fullmatch(
        rb"(" + _IDENTIFIER_BYTES + rb")[ \t]*(>=)[ \t]*(" + _HEX_UINT8_BYTES + rb")[ \t]*&&[ \t]*"
        rb"(" + _IDENTIFIER_BYTES + rb")[ \t]*(<=)[ \t]*(" + _HEX_UINT8_BYTES + rb")", body,
    )
    operators = child_slots[body_index]
    if match is None or match.group(1) != parameter or match.group(4) != parameter or nodes[body_index].get("kind") != "And" or len(operators) != 2:
        _fail("strict wire And is not the exact parameter-bound UInt8 range predicate")
    for operator_index, name_group, op_group, literal_group in (
        (operators[0], 1, 2, 3), (operators[1], 4, 5, 6),
    ):
        children = child_slots[operator_index]
        variable_start = fact.body_start_byte + match.start(name_group)
        variable_end = fact.body_start_byte + match.end(name_group)
        operator_span = _wire_range(fact.body_start_byte + match.start(op_group), fact.body_start_byte + match.end(op_group))
        literal_start = fact.body_start_byte + match.start(literal_group)
        literal_end = fact.body_start_byte + match.end(literal_group)
        literal_spelling = match.group(literal_group)
        expected_value = _hex_uint8_value(literal_spelling)
        if (nodes[operator_index].get("kind") != "Call" or nodes[operator_index].get("call_form") != "Operator" or
                nodes[operator_index].get("name") != match.group(op_group).decode("ascii") or
                nodes[operator_index].get("name_span") != operator_span or len(children) != 2 or
                spans[operator_index] != (variable_start, literal_end)):
            _fail("strict wire comparison Call operator/source range is inconsistent")
        variable, literal = children
        if (nodes[variable].get("kind") != "Var" or nodes[variable].get("name") != fact.parameter_name or
                spans[variable] != (variable_start, variable_end)):
            _fail("strict wire comparison left operand is not the exact Block parameter")
        payload = nodes[literal].get("integer_literal")
        if (nodes[literal].get("kind") != "NumberLiteral" or spans[literal] != (literal_start, literal_end) or
                source[literal_start:literal_end] != match.group(literal_group) or
                not isinstance(payload, dict) or payload.get("kind") != "HexUInt8" or
                payload.get("raw_spelling") != literal_spelling.decode("ascii") or
                payload.get("value") != {"type": "Int64", "decimal": str(expected_value)}):
            _fail("strict wire comparison right operand is not the exact source-owned HexUInt8 literal")


def _prepare_wire_owner_index(source):
    helper = _load_elsif_helper()
    try:
        tokens = helper._scan_tokens(source, force_index=True)
        controls, def_ends, frames = helper._build_source_controls(tokens)
        maps = helper._source_maps(tokens, controls, frames, def_ends)
    except (ValueError, AssertionError) as error:
        raise ReceiverBraceControlError("strict wire method owner is outside the bounded source-index grammar") from error
    return helper, source, tokens, controls, maps, def_ends


def _validate_wire_method_owner(nodes, child_slots, parents, parent_slots, control_index, owner_source_index):
    current = control_index
    while True:
        parent = parents[current]
        if parent < 0:
            _fail("strict wire postfix control has no nominal method owner")
        kind = nodes[parent].get("kind")
        if kind in {"Block", "CallWithBlock"}:
            _fail("strict wire postfix receiver-brace control cannot cross an enclosing callback")
        if kind == "MethodBody":
            break
        current = parent
    helper, source, tokens, controls, maps, def_ends = owner_source_index
    if not helper._statement_route_to_method(
        control_index, nodes, child_slots, parents, parent_slots,
        source, len(source),
        tokens, controls, maps, def_ends,
    ):
        _fail("strict wire postfix control must be owned by an admitted nominal method statement body")


