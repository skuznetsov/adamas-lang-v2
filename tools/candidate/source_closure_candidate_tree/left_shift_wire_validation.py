"""Source-owned validation for ordinary infix ``<<`` wire nodes.

This bounded scanner is not a Crystal lexer. It admits only the lexical
surface listed in ``docs/LEFT_SHIFT_CALL_SYNTAX_SDD.md`` and refuses
ambiguous constructs. It validates active source-token ownership against a
candidate Call node and its spans, not parser ownership, Pin parity, or
runtime semantics.
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Any


MAX_SOURCE_BYTES = 64 * 1024
MAX_NESTING = 64
HORIZONTAL = b" \t"


class LeftShiftWireError(ValueError):
    """An active source ``<<`` token has no exact binary Call owner."""


@dataclass(frozen=True)
class ShiftToken:
    start: int
    end: int
    interpolation_depth: int


def _fail(message: str) -> None:
    raise LeftShiftWireError(message)


def _identifier_start(byte: int) -> bool:
    return byte == 95 or byte >= 128 or 65 <= byte <= 90 or 97 <= byte <= 122


def _identifier_continue(byte: int) -> bool:
    return _identifier_start(byte) or 48 <= byte <= 57


def _skip_char(source: bytes, index: int) -> int:
    """Return after one single-quoted Char, honoring escaped apostrophes."""
    index += 1
    while index < len(source):
        byte = source[index]
        if byte in (10, 13):
            _fail("newline inside a single-quoted Char is outside this scanner profile")
        if byte == 92:
            if index + 1 >= len(source):
                _fail("unterminated Char escape in left-shift source scan")
            index += 2
            continue
        if byte == 39:
            return index + 1
        index += 1
    _fail("unterminated Char in left-shift source scan")


def _skip_string(source: bytes, index: int, interpolation_depth: int) -> tuple[int, list[ShiftToken]]:
    """Skip a double string while scanning active code in ``#{...}``."""
    if interpolation_depth >= MAX_NESTING:
        _fail("left-shift scanner interpolation depth exceeds 64")
    index += 1
    found: list[ShiftToken] = []
    while index < len(source):
        byte = source[index]
        if byte == 92:
            if index + 1 >= len(source):
                _fail("unterminated string escape in left-shift source scan")
            index += 2
            continue
        if byte == 34:
            return index + 1, found
        if byte == 35 and index + 1 < len(source) and source[index + 1] == 123:
            nested, tokens = _scan_code(
                source,
                index + 2,
                interpolation_depth=interpolation_depth + 1,
                stop_at_interpolation_end=True,
            )
            found.extend(tokens)
            index = nested
            continue
        index += 1
    _fail("unterminated double-quoted string in left-shift source scan")


def _scan_code(
    source: bytes,
    index: int,
    *,
    interpolation_depth: int,
    stop_at_interpolation_end: bool,
) -> tuple[int, list[ShiftToken]]:
    """Scan one code region; interpolation braces are counted lexically."""
    if interpolation_depth > MAX_NESTING:
        _fail("left-shift scanner interpolation depth exceeds 64")
    tokens: list[ShiftToken] = []
    brace_depth = 0
    previous: bytes | None = None
    while index < len(source):
        byte = source[index]

        if byte in (32, 9, 10, 13, 12):
            index += 1
            continue
        if byte == 35:
            newline = source.find(b"\n", index + 1)
            index = len(source) if newline < 0 else newline + 1
            continue
        if byte == 39:
            index = _skip_char(source, index)
            previous = b"<literal>"
            continue
        if byte == 34:
            index, nested_tokens = _skip_string(source, index, interpolation_depth)
            tokens.extend(nested_tokens)
            previous = b"<literal>"
            continue
        if byte == 96:
            _fail("command literals are outside the left-shift scanner profile")
        if byte == 37:
            _fail("percent literals and percent operators are outside the left-shift scanner profile")
        if byte == 47:
            if source.startswith(b"//=", index) or source.startswith(b"///", index):
                _fail("slash operator form is outside the left-shift scanner profile")
            if source.startswith(b"//", index):
                previous = b"//"
                index += 2
                continue
            _fail("ambiguous slash/regex context is outside the left-shift scanner profile")
        if source.startswith(b"{{", index):
            _fail("macro interpolation is outside the left-shift scanner profile")

        if stop_at_interpolation_end:
            if byte == 125:
                if brace_depth == 0:
                    return index + 1, tokens
                brace_depth -= 1
                previous = b"}"
                index += 1
                continue
            if byte == 123:
                brace_depth += 1
                if brace_depth > MAX_NESTING:
                    _fail("left-shift scanner brace depth exceeds 64")

        if byte == 60 and source.startswith(b"<<", index):
            if source.startswith(b"<<=", index):
                _fail("compound <<= is outside the ordinary left-shift wire profile")
            if source.startswith(b"<<<", index):
                _fail("triple <<< is outside the ordinary left-shift wire profile")
            if source.startswith(b"<<-", index):
                _fail("heredoc <<- is outside the ordinary left-shift wire profile")
            if previous in {b".", b"def"}:
                _fail("selector/operator-definition << is outside the binary Call profile")
            tokens.append(ShiftToken(index, index + 2, interpolation_depth))
            index += 2
            previous = b"<<"
            continue

        if _identifier_start(byte):
            end = index + 1
            while end < len(source) and _identifier_continue(source[end]):
                end += 1
            previous = source[index:end]
            index = end
            continue

        if byte == 123:
            previous = b"{"
        elif byte == 125:
            previous = b"}"
        elif byte == 46:
            previous = b"."
        elif byte == 59:
            previous = b";"
        else:
            previous = bytes((byte,))
        index += 1

    if stop_at_interpolation_end:
        _fail("unterminated string interpolation in left-shift source scan")
    return index, tokens


def scan_left_shift_tokens(source_bytes: bytes) -> list[ShiftToken]:
    """Return active ordinary ``<<`` tokens under the closed byte profile."""
    if type(source_bytes) is not bytes:
        _fail("left-shift scan requires exact source bytes")
    if len(source_bytes) > MAX_SOURCE_BYTES:
        _fail("left-shift source exceeds the independent 64 KiB scanner bound")
    _, tokens = _scan_code(
        source_bytes,
        0,
        interpolation_depth=0,
        stop_at_interpolation_end=False,
    )
    return tokens


def _neutral(node: dict[str, Any]) -> bool:
    return (
        node.get("value") is None
        and node.get("path_is_absolute") is False
        and node.get("is_struct") is False
        and node.get("is_abstract") is False
        and node.get("visibility") is None
        and node.get("end_span") is None
        and node.get("integer_literal") is None
        and node.get("header_span") is None
        and node.get("block_parameters") == []
    )


def _name_span(node: dict[str, Any], source_size: int) -> tuple[int, int] | None:
    value = node.get("name_span")
    if type(value) is not dict or set(value) != {"revision_ref", "start_byte", "end_byte"}:
        return None
    start = value.get("start_byte")
    end = value.get("end_byte")
    if (
        value.get("revision_ref") != "r0"
        or type(start) is not int
        or type(end) is not int
        or start < 0
        or end <= start
        or end > source_size
    ):
        return None
    return start, end


def _validate_owner(
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    spans: list[tuple[int, int]],
    source: bytes,
    token: ShiftToken,
    owner: int,
) -> None:
    node = nodes[owner]
    label = f"nodes[{owner}]"
    if node.get("kind") != "Call" or node.get("call_form") != "Operator" or node.get("name") != "<<":
        _fail(f"{label} does not retain the exact Call/Operator `<<` shape")
    if not _neutral(node):
        _fail(f"{label} carries unrelated metadata")
    if _name_span(node, len(source)) != (token.start, token.end):
        _fail(f"{label}.name_span is not the exact active two-byte << token")
    if source[token.start:token.end] != b"<<":
        _fail(f"{label}.name_span does not spell <<")
    children = child_slots[owner]
    if len(children) != 2:
        _fail(f"{label} must own exactly two ordered operands")
    left_index, right_index = children
    left_start, left_end = spans[left_index]
    right_start, right_end = spans[right_index]
    if left_start >= left_end or right_start >= right_end or left_end > right_start:
        _fail(f"{label} operands are not source ordered")
    if spans[owner] != (left_start, right_end):
        _fail(f"{label} span does not exactly cover both operands")
    if not left_end <= token.start or token.end > right_start:
        _fail(f"{label} token is outside its operand corridor")
    if not all(byte in HORIZONTAL for byte in source[left_end:token.start]):
        _fail(f"{label} left operand corridor is not horizontal-only")
    if not all(byte in HORIZONTAL for byte in source[token.end:right_start]):
        _fail(f"{label} right operand corridor is not horizontal-only")


def validate_left_shift_wire(
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    spans: list[tuple[int, int]],
    source_bytes: bytes,
) -> None:
    """Require bijective active-source-token to Call/Operator node ownership."""
    if type(source_bytes) is not bytes:
        _fail("left-shift validation requires exact source bytes")
    if type(nodes) is not list or len(nodes) != len(child_slots) or len(nodes) != len(spans):
        _fail("left-shift validation inputs have inconsistent node counts")

    # This helper is called for every Complete V5 tree, including trees whose
    # operator subtree was erased. Avoid lexing unrelated source unless bytes
    # or a surviving node field actually claim this operator family.
    raw_marker = b"<<" in source_bytes
    has_node_claim = any(
        type(node) is dict
        and (
            node.get("name") == "<<"
            or (
                (claimed := _name_span(node, len(source_bytes))) is not None
                and source_bytes[claimed[0]:claimed[1]] == b"<<"
            )
        )
        for node in nodes
    )
    if not raw_marker and not has_node_claim:
        return

    tokens = scan_left_shift_tokens(source_bytes)
    token_ranges = {(token.start, token.end): token for token in tokens}
    owners_by_token: dict[tuple[int, int], list[int]] = {key: [] for key in token_ranges}
    claimed_nodes: set[int] = set()

    for index, node in enumerate(nodes):
        if type(node) is not dict:
            _fail(f"nodes[{index}] is not a source-owned object")
        claimed = _name_span(node, len(source_bytes))
        if node.get("name") == "<<" or (claimed is not None and source_bytes[claimed[0]:claimed[1]] == b"<<"):
            claimed_nodes.add(index)
        if claimed in owners_by_token:
            owners_by_token[claimed].append(index)

    for token in tokens:
        key = (token.start, token.end)
        owners = owners_by_token[key]
        if len(owners) != 1:
            _fail(f"active << token at byte {token.start} has {len(owners)} candidate owners")
        owner = owners[0]
        _validate_owner(nodes, child_slots, spans, source_bytes, token, owner)
        if owner not in claimed_nodes:
            _fail(f"active << token at byte {token.start} has no explicit Call name claim")

    matched = {index for owners in owners_by_token.values() for index in owners}
    if claimed_nodes != matched:
        _fail("a node claims << without exactly one active source token")
