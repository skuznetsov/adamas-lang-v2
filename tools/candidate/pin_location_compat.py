"""Replay the pinned parser's measured signed-decimal location quirk.

Candidate spans remain source-owned byte ranges. This compatibility layer only
adjusts the projected Pin location points after an authenticated adjacent
decimal RHS replay event.
"""

from __future__ import annotations

from dataclasses import dataclass
import re
from typing import Any


_ASCII_DECIMAL = re.compile(rb"[0-9]+\Z")


@dataclass(frozen=True)
class SignedDecimalReplay:
    line: int
    digit_start: int
    digit_count: int


def leading_decimal_replay(
    source: bytes,
    operator_end: int,
    raw: dict[str, Any],
    span_of,
    child_kind,
) -> SignedDecimalReplay | None:
    """Find the source-authentic first decimal atom of an admitted RHS spine.

    The caller has already authenticated the binary +/- operator token. The
    only traversed shapes are a decimal literal, a product Operator's receiver,
    or a receiver-postfix Call's receiver. An adjacent unsupported token is a
    hard projection failure rather than silently losing Pin's location replay.
    """
    if not 0 <= operator_end < len(source) or not 0x30 <= source[operator_end] <= 0x39:
        return None

    node = raw
    while True:
        kind = child_kind(node)
        node_span = span_of(node)
        if kind == "NumberLiteral":
            start, end = node_span
            token = source[start:end]
            if start != operator_end or not _ASCII_DECIMAL.fullmatch(token):
                raise ValueError("adjacent signed RHS must begin with one exact ASCII decimal literal")
            literal = node.get("integer_literal")
            if not isinstance(literal, dict) or literal.get("kind") != "Decimal" or literal.get("raw_spelling") != token.decode("ascii"):
                raise ValueError("adjacent signed RHS decimal literal lacks exact decimal source metadata")
            line = source.count(b"\n", 0, start) + 1
            line_start = source.rfind(b"\n", 0, start) + 1
            line_end = source.find(b"\n", start)
            if line_end < 0:
                line_end = len(source)
            if any(byte >= 0x80 for byte in source[line_start:line_end]):
                raise ValueError("signed-decimal location replay is not qualified for an eventful non-ASCII line")
            return SignedDecimalReplay(line, start, len(token))

        if kind != "Call":
            raise ValueError("adjacent signed RHS has an unsupported leading-decimal wrapper")
        form = node.get("call_form")
        children = node.get("children")
        if not isinstance(children, list) or not children:
            raise ValueError("adjacent signed RHS wrapper has no receiver child")
        # Candidate wires store raw child nodes directly in source order. The
        # projected AST's {edge, node} wrappers are produced later by emit();
        # inspecting those here would reject every product/receiver spine.
        first = children[0]
        if not isinstance(first, dict):
            raise ValueError("adjacent signed RHS wrapper has a malformed receiver child")
        if form == "Operator" and node.get("name") != "*":
            raise ValueError("adjacent signed RHS Operator wrapper is not a product")
        elif form not in {"Operator", "Receiver", "ReceiverParenthesized"}:
            raise ValueError("adjacent signed RHS Call wrapper is outside the admitted receiver/product spine")
        node = first


def apply_signed_decimal_replays(
    projected_ast: dict[str, Any],
    source: bytes,
    events: list[SignedDecimalReplay],
) -> None:
    """Adjust projected AST location coordinates by source-authenticated events."""
    if not events:
        return
    ordered = sorted(events, key=lambda event: (event.line, event.digit_start))
    previous_line: int | None = None
    previous_end = -1
    previous_key: tuple[int, int] | None = None
    for event in ordered:
        if event.line < 1 or event.digit_start < 0 or event.digit_count < 1:
            raise ValueError("invalid signed-decimal location replay event")
        token = source[event.digit_start:event.digit_start + event.digit_count]
        if not _ASCII_DECIMAL.fullmatch(token):
            raise ValueError("signed-decimal event does not cover ASCII digits")
        actual_line = source.count(b"\n", 0, event.digit_start) + 1
        if actual_line != event.line:
            raise ValueError("signed-decimal replay event line disagrees with source bytes")
        line_start = source.rfind(b"\n", 0, event.digit_start) + 1
        line_end = source.find(b"\n", event.digit_start)
        if line_end < 0:
            line_end = len(source)
        if any(byte >= 0x80 for byte in source[line_start:line_end]):
            raise ValueError("signed-decimal location replay is not qualified for an eventful non-ASCII line")
        current = (event.line, event.digit_start)
        if previous_key == current:
            raise ValueError("duplicate signed-decimal replay event")
        if previous_line == event.line and event.digit_start < previous_end:
            raise ValueError("overlapping signed-decimal replay events")
        previous_key = current
        previous_line = event.line
        previous_end = event.digit_start + event.digit_count

    def walk(value: Any) -> None:
        if isinstance(value, dict):
            if set(value) == {"filename", "line", "column", "byte_offset"}:
                line = value["line"]
                offset = value["byte_offset"]
                column = value["column"]
                if type(line) is not int or type(offset) is not int or type(column) is not int:
                    raise ValueError("projected AST location has invalid coordinate types")
                shift = sum(
                    event.digit_count
                    for event in ordered
                    if event.line == line and event.digit_start <= offset
                )
                value["column"] = column + shift
                value["byte_offset"] = offset + shift
                return
            for child in value.values():
                walk(child)
        elif isinstance(value, list):
            for child in value:
                walk(child)

    walk(projected_ast)
