"""Source-first validation for assignment-RHS prefix If values.

The v4 transport is unchanged. This module discovers every authored
``local = if`` occurrence and authenticates it through either the narrow
direct-self nominal lane or the historical generic root/FunctionDef lane.
Legacy facts validate source/tree ownership but never enter feature maps. The
projection selector is not consulted here.
"""
from __future__ import annotations

from bisect import bisect_left
from dataclasses import dataclass
import importlib.util
from pathlib import Path
import sys
import unicodedata
from typing import Any


class AssignmentRhsIfWireError(ValueError):
    """An assignment-RHS If source family is incomplete or mismatched."""


@dataclass(frozen=True)
class _Token:
    text: bytes
    start: int
    end: int
    line_before: bool
    member: bool


@dataclass
class _Branch:
    token_index: int
    kind: bytes
    boundary_index: int | None = None


@dataclass
class _Control:
    opener_index: int
    branches: list[_Branch]
    else_index: int | None = None
    end_index: int | None = None
    invalid_else: bool = False


@dataclass
class _Frame:
    kind: bytes
    opener_index: int
    control: _Control | None = None
    end_index: int | None = None


@dataclass(frozen=True)
class AssignmentRhsIfOccurrence:
    assignment_start_byte: int
    target_start_byte: int
    target_end_byte: int
    target_name: str
    equals_start_byte: int
    equals_end_byte: int
    if_start_byte: int


@dataclass(frozen=True)
class AssignmentRhsIfControlFact:
    start_byte: int
    end_byte: int
    keyword_start_byte: int
    keyword_end_byte: int
    condition_start_byte: int
    condition_end_byte: int
    then_start_byte: int
    then_end_byte: int
    else_start_byte: int
    else_end_byte: int
    else_value_start_byte: int
    else_value_end_byte: int
    end_start_byte: int
    end_end_byte: int
    parent_if_start_byte: int | None
    parent_arm_slot: int | None


@dataclass(frozen=True)
class AssignmentRhsIfSourceFact:
    assignment_start_byte: int
    assignment_end_byte: int
    target_start_byte: int
    target_end_byte: int
    target_name: str
    equals_start_byte: int
    equals_end_byte: int
    rhs_if_start_byte: int
    rhs_if_end_byte: int
    controls: tuple[AssignmentRhsIfControlFact, ...]


@dataclass(frozen=True)
class LegacyAssignmentRhsIfSourceFact:
    assignment_start_byte: int
    target_end_byte: int
    target_name: str
    equals_start_byte: int
    equals_end_byte: int
    rhs_if_start_byte: int
    rhs_if_end_byte: int
    if_keyword_start_byte: int
    if_keyword_end_byte: int
    else_keyword_start_byte: int
    else_keyword_end_byte: int
    end_start_byte: int
    end_end_byte: int
    function_body: bool
    function_def_start_byte: int | None


@dataclass(frozen=True)
class AssignmentRhsIfPlan:
    assignments_by_index: dict[int, AssignmentRhsIfSourceFact]
    controls_by_index: dict[int, AssignmentRhsIfControlFact]
    assignments_by_id: dict[int, AssignmentRhsIfSourceFact]
    controls_by_id: dict[int, AssignmentRhsIfControlFact]


_OPENERS = frozenset({
    b"unless", b"while", b"until", b"case", b"begin", b"def", b"class",
    b"module", b"struct", b"enum", b"lib", b"macro", b"select", b"for", b"fun",
})
_DECLARATION_PREFIXES = frozenset({b"private", b"protected", b"public", b"abstract"})
_LINE_CONTINUATIONS = frozenset({
    b".", b"::", b",", b"=", b"+", b"-", b"*", b"/", b"%", b"&",
    b"//", b"|", b"^", b"~", b"<", b">", b"!", b"?", b"(", b"[", b"{",
})
_KEYWORDS = frozenset({
    b"abstract", b"alias", b"as", b"asm", b"begin", b"break", b"case", b"class",
    b"def", b"do", b"else", b"elsif", b"end", b"ensure", b"enum", b"extend",
    b"false", b"for", b"fun", b"if", b"in", b"include", b"instance_sizeof",
    b"is_a?", b"lib", b"macro", b"module", b"next", b"nil", b"of", b"out",
    b"pointerof", b"private", b"protected", b"public", b"require", b"rescue",
    b"responds_to?", b"return", b"select", b"self", b"sizeof", b"struct", b"super",
    b"then", b"true", b"type", b"typeof", b"unless", b"until", b"when", b"while",
    b"with", b"yield",
})
_PAIRS = (b"::", b"=>", b"==", b"!=", b">=", b"<=", b"&&", b"||", b"//", b"<<", b">>")
_PERCENT_LITERAL_TYPES = frozenset(b"qQwWiIxr")
_ASSIGNMENT_PREFIX_OPERATORS = frozenset({
    b"+", b"-", b"*", b"/", b"%", b"&", b"|", b"^", b"<", b">",
    b"<<", b">>", b"&&", b"||", b"//",
})
_FORBIDDEN_EXPRESSION_CONTROLS = frozenset({
    b"if", b"unless", b"elsif", b"else", b"end", b"then", b"while",
    b"until", b"case", b"when", b"begin", b"rescue", b"ensure", b"for",
    b"select", b"return", b"break", b"next", b"def", b"class", b"module",
    b"struct", b"enum", b"lib", b"macro", b"do", b"yield", b"with",
})
_FORBIDDEN_EXPRESSION_NODES = frozenset({
    "Assign", "OpAssign", "If", "Unless", "While", "Until", "Case",
    "CaseWhen", "Begin", "Rescue", "Ensure", "For", "Select", "Return",
    "Break", "Next",
})


def _fail(message: str) -> None:
    raise AssignmentRhsIfWireError(message)


def _codepoint_width(source: bytes, cursor: int) -> int:
    byte = source[cursor]
    if byte < 0x80:
        return 1
    if byte < 0xE0:
        return 2
    if byte < 0xF0:
        return 3
    return 4


def _identifier_start(source: bytes, cursor: int) -> bool:
    if cursor >= len(source):
        return False
    width = _codepoint_width(source, cursor)
    try:
        value = ord(source[cursor:cursor + width].decode("utf-8", "strict"))
    except UnicodeDecodeError:
        return False
    return value == 0x5F or 0x41 <= value <= 0x5A or 0x61 <= value <= 0x7A or value > 0x9F


def _identifier_part(source: bytes, cursor: int) -> bool:
    if cursor >= len(source):
        return False
    width = _codepoint_width(source, cursor)
    try:
        value = ord(source[cursor:cursor + width].decode("utf-8", "strict"))
    except UnicodeDecodeError:
        return False
    return (
        value == 0x5F or 0x41 <= value <= 0x5A or 0x61 <= value <= 0x7A
        or 0x30 <= value <= 0x39 or value > 0x9F
    )


def _skip_quoted(source: bytes, cursor: int, quote: int) -> int:
    triple = source.startswith(bytes((quote,)) * 3, cursor)
    delimiter = bytes((quote,)) * (3 if triple else 1)
    cursor += len(delimiter)
    while cursor < len(source):
        if source.startswith(delimiter, cursor):
            return cursor + len(delimiter)
        if source[cursor] == ord("\\"):
            cursor += 2
            continue
        cursor += 1
    # Malformed literals are handled by the parser. For source-first family
    # discovery, mask their remainder so keyword-looking bytes stay inert.
    return len(source)


def _ascii_identifier_byte(byte: int) -> bool:
    return (
        0x30 <= byte <= 0x39 or 0x41 <= byte <= 0x5A
        or 0x61 <= byte <= 0x7A or byte == 0x5F
    )


def _skip_percent_literal(source: bytes, cursor: int) -> int | None:
    """Skip the common paired and unpaired Crystal percent-literal forms."""
    start = cursor
    cursor += 1
    if cursor < len(source) and source[cursor] in _PERCENT_LITERAL_TYPES:
        cursor += 1
    if cursor >= len(source) or source[cursor] in b" \t\r\n" or _ascii_identifier_byte(source[cursor]):
        return None
    opening = source[cursor]
    closing = {ord("("): ord(")"), ord("["): ord("]"), ord("{"): ord("}"), ord("<"): ord(">")}.get(opening, opening)
    depth = 1
    cursor += 1
    while cursor < len(source):
        byte = source[cursor]
        if byte == ord("\\"):
            cursor += 2
            continue
        if opening != closing and byte == opening:
            depth += 1
        elif byte == closing:
            depth -= 1
            if depth == 0:
                return cursor + 1
        cursor += 1
    # An unclosed literal cannot expose a later assignment/control marker.
    return len(source) if cursor >= start else None


def _skip_regex(source: bytes, cursor: int) -> int | None:
    cursor += 1
    in_class = False
    while cursor < len(source):
        byte = source[cursor]
        if byte == ord("\\"):
            cursor += 2
            continue
        if byte == ord("["):
            in_class = True
        elif byte == ord("]"):
            in_class = False
        elif byte == ord("/") and not in_class:
            cursor += 1
            while cursor < len(source) and source[cursor] in b"imx":
                cursor += 1
            return cursor
        cursor += 1
    return None


def _can_end(token: _Token | None) -> bool:
    if token is None:
        return False
    text = token.text
    if text in {b"<literal>", b")", b"]", b"}"}:
        return True
    if text in {b"return", b"break", b"next"}:
        return True
    return bool(text) and (
        (text[0] == ord("<") and text == b"<literal>")
        or _identifier_start(text, 0)
    ) and text not in {
        b"if", b"unless", b"while", b"until", b"then", b"else", b"elsif", b"end",
        b"do", b"when", b"class", b"def", b"module", b"struct", b"enum", b"case",
        b"begin", b"for", b"select", b"macro", b"lib",
    }


def _lex(source: bytes) -> list[_Token]:
    if type(source) is not bytes:
        _fail("assignment-RHS If validation requires exact source bytes")
    try:
        source.decode("utf-8", "strict")
    except UnicodeDecodeError as error:
        raise AssignmentRhsIfWireError("source is not strict UTF-8 while indexing assignment-RHS If") from error

    tokens: list[_Token] = []
    cursor = 0
    line_before = True
    while cursor < len(source):
        byte = source[cursor]
        if byte in (0x20, 0x09, 0x0C):
            cursor += 1
            continue
        if byte in (0x0A, 0x0D):
            cursor += 2 if byte == 0x0D and cursor + 1 < len(source) and source[cursor + 1] == 0x0A else 1
            line_before = True
            continue
        if byte == ord("#"):
            while cursor < len(source) and source[cursor] not in (0x0A, 0x0D):
                cursor += 1
            continue

        start = cursor
        text: bytes
        if byte in (ord('"'), ord("'")):
            cursor = _skip_quoted(source, cursor, byte)
            text = b"<literal>"
        elif byte == ord("@"):  # Keep keyword-looking ivar suffixes inside one atom.
            cursor += 1
            if cursor < len(source) and source[cursor] == ord("@"):
                cursor += 1
            if cursor < len(source) and _identifier_start(source, cursor):
                cursor += _codepoint_width(source, cursor)
                while cursor < len(source) and _identifier_part(source, cursor):
                    cursor += _codepoint_width(source, cursor)
            text = b"<literal>"
        elif _identifier_start(source, cursor):
            cursor += _codepoint_width(source, cursor)
            while cursor < len(source) and _identifier_part(source, cursor):
                cursor += _codepoint_width(source, cursor)
            if cursor < len(source) and source[cursor] in (ord("?"), ord("!")):
                if source[cursor] != ord("!") or cursor + 1 >= len(source) or source[cursor + 1] != ord("="):
                    cursor += 1
            text = source[start:cursor]
        elif 0x30 <= byte <= 0x39:
            cursor += 1
            while cursor < len(source) and (
                0x30 <= source[cursor] <= 0x39 or _identifier_part(source, cursor)
                or source[cursor] in b"._"
            ):
                cursor += _codepoint_width(source, cursor) if source[cursor] >= 0x80 else 1
            text = b"<literal>"
        elif byte == ord("%") and not _can_end(tokens[-1] if tokens else None):
            skipped = _skip_percent_literal(source, cursor)
            if skipped is not None:
                cursor = skipped
                text = b"<literal>"
            else:
                cursor += 1
                text = b"%"
        elif byte == ord("/") and not source.startswith(b"//", cursor) and not _can_end(tokens[-1] if tokens else None):
            skipped = _skip_regex(source, cursor)
            if skipped is not None:
                cursor = skipped
                text = b"<literal>"
            else:
                cursor += 1
                text = b"/"
        else:
            pair = next((pair for pair in _PAIRS if source.startswith(pair, cursor)), None)
            if pair is not None:
                text = pair
                cursor += len(pair)
            else:
                text = bytes((byte,))
                cursor += 1

        previous = tokens[-1] if tokens else None
        member = previous is not None and previous.text in {b".", b"::", b":"}
        tokens.append(_Token(text, start, cursor, line_before, member))
        line_before = False
    return tokens


def _is_local_name(token: _Token) -> bool:
    if token.member or not token.text or token.text in _KEYWORDS:
        return False
    try:
        value = token.text.decode("utf-8", "strict")
    except UnicodeDecodeError:
        return False
    if value == "_" or value.endswith(("?", "!")):
        return False
    if unicodedata.category(value[0]) in {"Lu", "Lt"}:
        return False
    return _identifier_start(token.text, 0) and all(
        _identifier_part(token.text, cursor)
        for cursor in _iter_codepoint_starts(token.text)
    )


def _iter_codepoint_starts(raw: bytes):
    cursor = 1 if not raw or raw[0] < 0x80 else 2 if raw[0] < 0xE0 else 3 if raw[0] < 0xF0 else 4
    while cursor < len(raw):
        yield cursor
        cursor += 1 if raw[cursor] < 0x80 else 2 if raw[cursor] < 0xE0 else 3 if raw[cursor] < 0xF0 else 4


def _skip_trivia(source: bytes, start: int, end: int) -> int | None:
    cursor = start
    while cursor < end:
        if source[cursor] in (0x20, 0x09, 0x0C, 0x0A):
            cursor += 1
        elif source[cursor] == 0x0D and cursor + 1 < end and source[cursor + 1] == 0x0A:
            cursor += 2
        elif source[cursor] == ord("#"):
            while cursor < end and source[cursor] not in (0x0A, 0x0D):
                cursor += 1
        else:
            return None
    return cursor


def _skip_postfix_horizontal_trivia(source: bytes, start: int, end: int) -> int | None:
    """Accept only horizontal trivia in an existing postfix-If corridor.

    The ordinary assignment-RHS source scanner intentionally accepts newlines
    and comments between tokens. The legacy ``value if condition`` exception
    does not: postfix parsing is line-local, so joining the statement and a
    following prefix ``if`` would authenticate an edge the parser did not
    produce.
    """
    if start < 0 or end < start or end > len(source):
        return None
    cursor = start
    while cursor < end and source[cursor] in (0x20, 0x09, 0x0C):
        cursor += 1
    return cursor if cursor == end else None


def _assignment_occurrences(source: bytes, tokens: list[_Token]) -> tuple[AssignmentRhsIfOccurrence, ...]:
    found: list[AssignmentRhsIfOccurrence] = []
    for index, token in enumerate(tokens):
        if token.text != b"if" or token.member or index < 2:
            continue
        equals = tokens[index - 1]
        target = tokens[index - 2]
        if equals.text != b"=" or not _is_local_name(target):
            continue
        if (source[equals.start:equals.end] != b"=" or
                _skip_trivia(source, target.end, equals.start) != equals.start or
                _skip_trivia(source, equals.end, token.start) != token.start):
            continue
        if equals.start > 0 and source[equals.start - 1] in b"=!<>:" :
            continue
        if equals.end < len(source) and source[equals.end] in b"=>":
            continue
        found.append(AssignmentRhsIfOccurrence(
            assignment_start_byte=target.start,
            target_start_byte=target.start,
            target_end_byte=target.end,
            target_name=target.text.decode("utf-8"),
            equals_start_byte=equals.start,
            equals_end_byte=equals.end,
            if_start_byte=token.start,
        ))
    return tuple(found)


def _statement_position(tokens: list[_Token], index: int) -> bool:
    if index == 0:
        return True
    token = tokens[index]
    previous = tokens[index - 1]
    if previous.text in {b";", b"then", b"else", b"elsif", b"do"}:
        return True
    if previous.text in _DECLARATION_PREFIXES and not previous.member and token.text in _OPENERS | {b"if"}:
        cursor = index - 2
        while cursor >= 0 and tokens[cursor].text in _DECLARATION_PREFIXES and not tokens[cursor].member:
            cursor -= 1
        return token.line_before or cursor < 0 or tokens[cursor].text in {b";", b"then", b"else"}
    if token.line_before:
        return previous.text not in _LINE_CONTINUATIONS
    return False


def _prefix_expression_position(tokens: list[_Token], index: int) -> bool:
    if index == 0:
        return True
    previous = tokens[index - 1]
    # A same-line postfix If/While follows a completed prefix control value.
    # It wraps the preceding expression in the parser tree, but its keyword is
    # not a new prefix frame and must not consume the enclosing def's ``end``.
    if previous.text == b"end" and not tokens[index].line_before:
        return False
    return previous.text in {b"return", b"break", b"next"} or not _can_end(previous)


def _while_header_do(tokens: list[_Token], index: int, stack: list[_Frame]) -> bool:
    if not stack or stack[-1].kind not in {b"while", b"until", b"for"}:
        return False
    opener = stack[-1].opener_index
    for cursor in range(opener + 1, index):
        if tokens[cursor].text in {b";", b"then"}:
            return False
        if (tokens[cursor].line_before and cursor > opener + 1
                and tokens[cursor - 1].text not in _LINE_CONTINUATIONS):
            return False
    return True


def _build_controls(
    tokens: list[_Token], value_if_indices: set[int],
) -> tuple[list[_Control], list[_Frame], dict[int, int], dict[int, tuple[_Frame, ...]]]:
    controls: list[_Control] = []
    frames: list[_Frame] = []
    stack: list[_Frame] = []
    def_ends: dict[int, int] = {}
    candidate_frames: dict[int, tuple[_Frame, ...]] = {}
    for index, token in enumerate(tokens):
        if token.member:
            continue
        text = token.text
        if text == b"if" and (
            index in value_if_indices or _statement_position(tokens, index)
            or _prefix_expression_position(tokens, index)
        ):
            if index in value_if_indices:
                candidate_frames[index] = tuple(stack)
            control = _Control(index, [_Branch(index, b"if")])
            controls.append(control)
            frame = _Frame(b"if", index, control)
            frames.append(frame)
            stack.append(frame)
            continue
        if (text == b"def" and index > 0 and tokens[index - 1].text == b"abstract"
                and not tokens[index - 1].member):
            continue
        if text in _OPENERS and (
            _statement_position(tokens, index)
            or (text == b"while" and _prefix_expression_position(tokens, index))
        ):
            frame = _Frame(text, index)
            frames.append(frame)
            stack.append(frame)
            continue
        if text == b"do":
            if not _while_header_do(tokens, index, stack):
                frame = _Frame(text, index)
                frames.append(frame)
                stack.append(frame)
            continue
        if text == b"elsif":
            if stack and stack[-1].kind == b"if" and stack[-1].control is not None:
                control = stack[-1].control
                control.branches[-1].boundary_index = index
                control.branches.append(_Branch(index, b"elsif"))
            continue
        if text == b"else":
            if stack and stack[-1].kind == b"if" and stack[-1].control is not None:
                control = stack[-1].control
                if control.else_index is None:
                    control.branches[-1].boundary_index = index
                    control.else_index = index
                else:
                    control.invalid_else = True
            continue
        if text == b"end":
            if not stack:
                continue
            frame = stack.pop()
            frame.end_index = index
            if frame.control is not None:
                control = frame.control
                if control.else_index is None:
                    control.branches[-1].boundary_index = index
                control.end_index = index
            if frame.kind == b"def":
                def_ends[frame.opener_index] = index
    return controls, frames, def_ends, candidate_frames


def _validation_module():
    module_name = "_adamas_assignment_rhs_if_elsif_validation"
    module = sys.modules.get(module_name)
    if module is None:
        path = Path(__file__).with_name("elsif_chain_validation.py")
        spec = importlib.util.spec_from_file_location(module_name, path)
        if spec is None or spec.loader is None:
            _fail("cannot load the fixed method-owner validation helper")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except BaseException:
            sys.modules.pop(module_name, None)
            raise
    return module


def _source_control_index(
    tokens: list[_Token], occurrences: tuple[AssignmentRhsIfOccurrence, ...],
) -> tuple[list[_Control], list[_Frame], dict[int, int], dict[int, tuple[_Frame, ...]]]:
    value_if_starts = {occurrence.if_start_byte for occurrence in occurrences}
    value_if_indices = {index for index, token in enumerate(tokens) if token.start in value_if_starts}
    return _build_controls(tokens, value_if_indices)


def _discover_assignment_rhs_if_facts(
    source: bytes,
    tokens: list[_Token] | None = None,
    occurrences: tuple[AssignmentRhsIfOccurrence, ...] | None = None,
    *,
    source_index: tuple[list[_Control], list[_Frame], dict[int, int], dict[int, tuple[_Frame, ...]]] | None = None,
) -> tuple[
    tuple[AssignmentRhsIfOccurrence, ...], tuple[AssignmentRhsIfSourceFact, ...],
    list[_Token], list[_Control], list[_Frame], dict[int, int],
]:
    """Find source facts and return the one-pass lexical maps used to validate them."""
    tokens = _lex(source) if tokens is None else tokens
    occurrences = _assignment_occurrences(source, tokens) if occurrences is None else occurrences
    if not occurrences:
        return (), (), tokens, [], [], {}
    if source_index is None:
        controls, frames, def_ends, _ = _source_control_index(tokens, occurrences)
    else:
        controls, frames, def_ends, _ = source_index
    control_by_opener = {control.opener_index: control for control in controls}
    token_index_by_start = {token.start: index for index, token in enumerate(tokens)}
    token_index_after_end = {token.end: index + 1 for index, token in enumerate(tokens)}
    control_token_indices = [
        index for index, token in enumerate(tokens)
        if token.text in {b"if", b"unless", b"elsif"} and not token.member
    ]
    helper = _validation_module()
    facts: list[AssignmentRhsIfSourceFact] = []
    for occurrence in occurrences:
        root_index = token_index_by_start.get(occurrence.if_start_byte)
        root = control_by_opener.get(root_index) if root_index is not None else None
        if (root is None or root.end_index is None or root.else_index is None
                or root.invalid_else or len(root.branches) != 1):
            _fail("source-authored assignment RHS If is incomplete, has elsif, or lacks its own else/end")

        pending: list[tuple[_Control, int | None, int | None]] = [(root, None, None)]
        seen: set[int] = set()
        source_controls: list[AssignmentRhsIfControlFact] = []
        while pending:
            control, parent_start, parent_slot = pending.pop()
            opener = tokens[control.opener_index]
            if control.opener_index in seen:
                _fail("nested assignment RHS If source control is repeated")
            seen.add(control.opener_index)
            if (control.end_index is None or control.else_index is None or control.invalid_else
                    or len(control.branches) != 1
                    or control.branches[0].boundary_index != control.else_index):
                _fail("nested assignment RHS If must own one explicit else and its matching end")
            end_token = tokens[control.end_index]
            branch = control.branches[0]
            try:
                condition_range, then_range, then_body_index = helper._branch_ranges(tokens, branch)
                else_range = helper._else_body_range(tokens, control)
            except ValueError as error:
                raise AssignmentRhsIfWireError(f"assignment RHS If source boundary is ambiguous: {error}") from error
            then_range = _trim_arm_separators(
                tokens, token_index_by_start, token_index_after_end, then_range,
            )
            if else_range is not None:
                else_range = _trim_arm_separators(
                    tokens, token_index_by_start, token_index_after_end, else_range,
                )
            if else_range is None or then_range[0] == then_range[1] or else_range[0] == else_range[1]:
                _fail("assignment RHS If requires one nonempty expression in both arms")
            else_token = tokens[control.else_index]
            end_range = (end_token.start, end_token.end)
            source_controls.append(AssignmentRhsIfControlFact(
                start_byte=opener.start,
                end_byte=end_token.end,
                keyword_start_byte=opener.start,
                keyword_end_byte=opener.end,
                condition_start_byte=condition_range[0],
                condition_end_byte=condition_range[1],
                then_start_byte=then_range[0],
                then_end_byte=then_range[1],
                else_start_byte=else_token.start,
                else_end_byte=else_token.end,
                else_value_start_byte=else_range[0],
                else_value_end_byte=else_range[1],
                end_start_byte=end_range[0],
                end_end_byte=end_range[1],
                parent_if_start_byte=parent_start,
                parent_arm_slot=parent_slot,
            ))

            for arm_slot, arm_range in ((1, then_range), (2, else_range)):
                arm_start_index = token_index_by_start.get(arm_range[0])
                arm_end_index = token_index_after_end.get(arm_range[1])
                if arm_start_index is None or arm_end_index is None:
                    _fail("assignment RHS If arm boundaries do not align to source tokens")
                control_token_at = bisect_left(control_token_indices, arm_start_index)
                has_control_token = (
                    control_token_at < len(control_token_indices)
                    and control_token_indices[control_token_at] < arm_end_index
                )
                child = control_by_opener.get(arm_start_index)
                if child is None:
                    if has_control_token:
                        _fail("assignment RHS If arm contains a nested control outside a complete value-If")
                    continue
                if child.end_index is None:
                    _fail("nested value-If must be the complete arm expression")
                child_start = tokens[child.opener_index].start
                child_end = tokens[child.end_index].end
                if (child_start, child_end) != arm_range:
                    _fail("nested value-If must own the complete arm range and independent end")
                if child.else_index is None or len(child.branches) != 1:
                    _fail("nested value-If must have one explicit else and no elsif")
                pending.append((child, opener.start, arm_slot))

        source_controls.sort(key=lambda fact: fact.keyword_start_byte)
        root_fact = next((fact for fact in source_controls if fact.keyword_start_byte == occurrence.if_start_byte), None)
        if root_fact is None:
            _fail("assignment RHS If source root did not produce a matched control fact")
        assignment_end = root_fact.end_byte
        facts.append(AssignmentRhsIfSourceFact(
            assignment_start_byte=occurrence.assignment_start_byte,
            assignment_end_byte=assignment_end,
            target_start_byte=occurrence.target_start_byte,
            target_end_byte=occurrence.target_end_byte,
            target_name=occurrence.target_name,
            equals_start_byte=occurrence.equals_start_byte,
            equals_end_byte=occurrence.equals_end_byte,
            rhs_if_start_byte=occurrence.if_start_byte,
            rhs_if_end_byte=assignment_end,
            controls=tuple(source_controls),
        ))
    return occurrences, tuple(facts), tokens, controls, frames, def_ends


def discover_assignment_rhs_if_facts(
    source: bytes,
) -> tuple[tuple[AssignmentRhsIfOccurrence, ...], tuple[AssignmentRhsIfSourceFact, ...]]:
    """Find every source-authored local ``= if`` candidate and complete facts."""
    occurrences, facts, _, _, _, _ = _discover_assignment_rhs_if_facts(source)
    return occurrences, facts


def source_has_assignment_rhs_if(source: bytes) -> bool:
    """Detect the family without reading any candidate or selector fields."""
    return bool(_assignment_occurrences(source, _lex(source)))


def _legacy_frame_context(
    candidate_frames: tuple[_Frame, ...],
) -> tuple[bool, int | None] | None:
    kinds = tuple(frame.kind for frame in candidate_frames)
    if all(kind in {b"if", b"while"} for kind in kinds):
        return False, None
    if (
        kinds and kinds[0] == b"def"
        and all(kind in {b"if", b"while"} for kind in kinds[1:])
    ):
        return True, candidate_frames[0].opener_index
    return None


def _delimiter_stack_before(tokens: list[_Token], index: int) -> list[bytes] | None:
    stack: list[bytes] = []
    pairs = {b")": b"(", b"]": b"[", b"}": b"{"}
    for token in tokens[:index]:
        if token.text in {b"(", b"[", b"{"}:
            stack.append(token.text)
        elif token.text in pairs:
            if not stack or stack.pop() != pairs[token.text]:
                return None
    return stack


def _direct_self_def_opener(
    source: bytes, tokens: list[_Token], opener_index: int,
) -> bool:
    if opener_index + 3 >= len(tokens):
        return False
    opener, receiver, dot, name = tokens[opener_index:opener_index + 4]
    return (
        opener.text == b"def" and receiver.text == b"self" and dot.text == b"."
        and _identifier_start(name.text, 0)
        and source[opener.end:receiver.start].strip(b" \t") == b""
        and source[receiver.end:dot.start].strip(b" \t") == b""
        and source[dot.end:name.start].strip(b" \t") == b""
    )


def _nominal_source_context(
    source: bytes,
    tokens: list[_Token],
    occurrence: AssignmentRhsIfOccurrence,
    candidate_frames: tuple[_Frame, ...],
) -> bool:
    if (
        len(candidate_frames) < 2
        or candidate_frames[-1].kind != b"def"
        or candidate_frames[-2].kind not in {b"class", b"module"}
        or any(frame.kind not in {b"class", b"module"} for frame in candidate_frames[:-2])
    ):
        return False
    target_index = next((i for i, token in enumerate(tokens) if token.start == occurrence.target_start_byte), None)
    if target_index is None or not _statement_position(tokens, target_index):
        return False
    if _delimiter_stack_before(tokens, target_index) != []:
        return False
    return _direct_self_def_opener(source, tokens, candidate_frames[-1].opener_index)


def _nominal_rhs_is_whole_statement(
    tokens: list[_Token], control: _Control,
) -> bool:
    if control.end_index is None:
        return False
    after = control.end_index + 1
    if after >= len(tokens):
        return True
    if tokens[after].text == b";":
        return True
    if tokens[after].text in _LINE_CONTINUATIONS:
        return False
    return (
        tokens[after].line_before
        and tokens[control.end_index].text not in _LINE_CONTINUATIONS
    )


def _legacy_source_fact(
    occurrence: AssignmentRhsIfOccurrence,
    tokens: list[_Token],
    control_by_opener: dict[int, _Control],
    candidate_frames: dict[int, tuple[_Frame, ...]],
) -> LegacyAssignmentRhsIfSourceFact | None:
    token_index_by_start = {token.start: index for index, token in enumerate(tokens)}
    opener_index = token_index_by_start.get(occurrence.if_start_byte)
    if opener_index is None:
        return None
    context = _legacy_frame_context(candidate_frames.get(opener_index, ()))
    if context is None:
        return None
    function_body, function_opener = context
    control = control_by_opener.get(opener_index)
    if (
        control is None or control.end_index is None or control.else_index is None
        or control.invalid_else
        or len(control.branches) != 1 or control.branches[0].boundary_index != control.else_index
    ):
        return None
    opener = tokens[opener_index]
    else_token = tokens[control.else_index]
    end_token = tokens[control.end_index]
    return LegacyAssignmentRhsIfSourceFact(
        assignment_start_byte=occurrence.assignment_start_byte,
        target_end_byte=occurrence.target_end_byte,
        target_name=occurrence.target_name,
        equals_start_byte=occurrence.equals_start_byte,
        equals_end_byte=occurrence.equals_end_byte,
        rhs_if_start_byte=opener.start,
        rhs_if_end_byte=end_token.end,
        if_keyword_start_byte=opener.start,
        if_keyword_end_byte=opener.end,
        else_keyword_start_byte=else_token.start,
        else_keyword_end_byte=else_token.end,
        end_start_byte=end_token.start,
        end_end_byte=end_token.end,
        function_body=function_body,
        function_def_start_byte=tokens[function_opener].start if function_opener is not None else None,
    )


def source_has_nominal_assignment_rhs_if(source: bytes) -> bool:
    """Detect only complete, whole-RHS candidates in direct-self nominal methods."""
    tokens = _lex(source)
    occurrences = _assignment_occurrences(source, tokens)
    if not occurrences:
        return False
    source_index = _source_control_index(tokens, occurrences)
    controls, _, _, candidate_frames = source_index
    control_by_opener = {control.opener_index: control for control in controls}
    for occurrence in occurrences:
        token_index = next((i for i, token in enumerate(tokens) if token.start == occurrence.if_start_byte), None)
        if token_index is None or not _nominal_source_context(
            source, tokens, occurrence, candidate_frames.get(token_index, ()),
        ):
            continue
        control = control_by_opener.get(token_index)
        if control is None or not _nominal_rhs_is_whole_statement(tokens, control):
            continue
        try:
            _, facts, _, _, _, _ = _discover_assignment_rhs_if_facts(
                source, tokens, (occurrence,), source_index=source_index,
            )
        except AssignmentRhsIfWireError:
            continue
        if len(facts) == 1:
            return True
    return False


def _parent_tables(child_slots: list[list[int]]) -> tuple[list[int], list[int]]:
    parents = [-1] * len(child_slots)
    parent_slots = [-1] * len(child_slots)
    for parent, children in enumerate(child_slots):
        for slot, child in enumerate(children):
            if type(child) is not int or not 0 <= child < len(child_slots) or parents[child] != -1:
                _fail("assignment-RHS If owner walk received non-tree child topology")
            parents[child] = parent
            parent_slots[child] = slot
    return parents, parent_slots


def _neutral(node: dict[str, Any]) -> bool:
    return (
        node.get("value") is None and node.get("call_form") is None
        and node.get("name") is None and node.get("name_span") is None
        and node.get("path_is_absolute") is False and node.get("is_struct") is False
        and node.get("is_abstract") is False and node.get("visibility") is None
        and node.get("integer_literal") is None and node.get("header_span") is None
        and node.get("block_parameters") == []
    )


def _span_field(node: dict[str, Any], key: str) -> tuple[int, int] | None:
    value = node.get(key)
    if value is None:
        return None
    if type(value) is not dict or value.get("revision_ref") != "r0":
        return None
    start, end = value.get("start_byte"), value.get("end_byte")
    if type(start) is not int or type(end) is not int or start < 0 or end < start:
        return None
    return start, end


def _source_maps(tokens: list[_Token], controls: list[_Control], frames: list[_Frame], def_ends: dict[int, int]):
    helper = _validation_module()
    return helper._source_maps(tokens, controls, frames, def_ends)


def _tokens_for_range(
    tokens: list[_Token], token_index_by_start: dict[int, int],
    token_index_after_end: dict[int, int], source_range: tuple[int, int], label: str,
) -> tuple[int, int]:
    start, end = source_range
    first = token_index_by_start.get(start)
    after = token_index_after_end.get(end)
    if first is None or after is None or first >= after:
        _fail(f"{label} does not align to a nonempty source expression")
    if tokens[first].start != start or tokens[after - 1].end != end:
        _fail(f"{label} is not an exact token-bounded source expression")
    return first, after


def _trim_arm_separators(
    tokens: list[_Token], token_index_by_start: dict[int, int],
    token_index_after_end: dict[int, int], source_range: tuple[int, int],
) -> tuple[int, int]:
    """Exclude trailing statement separators from a single expression arm."""
    start, end = source_range
    first = token_index_by_start.get(start)
    after = token_index_after_end.get(end)
    if first is None or after is None:
        return source_range
    while first < after and tokens[first].text == b";":
        first += 1
    while after > first and tokens[after - 1].text == b";":
        after -= 1
    if after == first:
        return start, start
    return tokens[first].start, tokens[after - 1].end


def _validate_expression_source_range(
    source: bytes, tokens: list[_Token], token_index_by_start: dict[int, int],
    token_index_after_end: dict[int, int], source_range: tuple[int, int], label: str,
) -> None:
    first, after = _tokens_for_range(
        tokens, token_index_by_start, token_index_after_end, source_range, label,
    )
    for index in range(first, after):
        token = tokens[index]
        if token.text == b"=":
            previous = tokens[index - 1] if index > first else None
            if (previous is None or previous.text not in _ASSIGNMENT_PREFIX_OPERATORS
                    or previous.end != token.start):
                _fail(f"{label} contains an assignment operator outside the admitted value-If form")
            _fail(f"{label} contains a compound assignment operator outside the admitted value-If form")
        if token.text in _FORBIDDEN_EXPRESSION_CONTROLS and not token.member:
            _fail(f"{label} contains a control keyword outside the admitted value-If form")


def _validate_expression_subtree(
    nodes: list[dict[str, Any]], child_slots: list[list[int]], root_index: int,
    label: str,
) -> None:
    stack = [root_index]
    visited: set[int] = set()
    while stack:
        index = stack.pop()
        if index in visited:
            _fail(f"{label} contains a repeated node while checking expression shape")
        visited.add(index)
        kind = nodes[index].get("kind")
        if kind in _FORBIDDEN_EXPRESSION_NODES:
            _fail(f"{label} contains an assignment or control node outside the admitted value-If form")
        stack.extend(reversed(child_slots[index]))


def _authentic_postfix_assignment_if(
    source: bytes,
    tokens: list[_Token],
    token_starts: list[int],
    token_index_by_start: dict[int, int],
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    spans: list[tuple[int, int]],
    assign_index: int,
) -> bool:
    """Preserve the existing source-shaped ``local = value if/unless cond`` form.

    This is a compatibility exception for the pre-existing postfix statement
    corridor, not an admission path for prefix value-If. It is deliberately
    checked from authored bytes as well as the candidate child layout.
    """
    assign = nodes[assign_index]
    assign_children = child_slots[assign_index]
    if assign.get("kind") != "Assign" or len(assign_children) != 2:
        return False
    target_index, control_index = assign_children
    target = nodes[target_index]
    control = nodes[control_index]
    control_children = child_slots[control_index]
    if (
        control.get("kind") not in {"If", "Unless"}
        or control.get("end_span") is not None
        or len(control_children) != 3
        or not _neutral(control)
    ):
        return False
    condition_index, then_index, else_index = control_children
    condition = nodes[condition_index]
    then_body = nodes[then_index]
    else_body = nodes[else_index]
    if (
        target.get("kind") != "Var"
        or not _is_local_name(_Token(
            str(target.get("name", "")).encode("utf-8"), spans[target_index][0],
            spans[target_index][1], False, False,
        ))
        or target.get("name_span") is not None
        or spans[assign_index] != (spans[target_index][0], spans[control_index][1])
        or spans[control_index][0] != spans[then_index][0]
        or spans[control_index][1] != spans[condition_index][1]
        or spans[condition_index][0] <= spans[then_index][0]
        or spans[then_index][0] >= spans[then_index][1]
        or spans[condition_index][0] >= spans[condition_index][1]
        or else_body.get("kind") != "Nop"
        or child_slots[else_index]
        or not _neutral(else_body)
        or spans[else_index] != (spans[condition_index][1], spans[condition_index][1])
    ):
        return False

    target_name = target.get("name")
    if type(target_name) is not str or source[spans[target_index][0]:spans[target_index][1]] != target_name.encode("utf-8"):
        return False
    target_token_index = token_index_by_start.get(spans[target_index][0])
    if target_token_index is None:
        return False
    target_token = tokens[target_token_index]
    if target_token.end != spans[target_index][1] or target_token.text != target_name.encode("utf-8"):
        return False
    equals_index = target_token_index + 1
    if equals_index >= len(tokens):
        return False
    equals = tokens[equals_index]
    if (
        equals.text != b"=" or source[equals.start:equals.end] != b"="
        or _skip_postfix_horizontal_trivia(source, target_token.end, equals.start) != equals.start
        or _skip_postfix_horizontal_trivia(source, equals.end, spans[then_index][0]) != spans[then_index][0]
        or equals.end > spans[then_index][0]
    ):
        return False

    marker_text = b"if" if control["kind"] == "If" else b"unless"
    marker = None
    first = bisect_left(token_starts, spans[then_index][1])
    after = bisect_left(token_starts, spans[condition_index][0])
    for token in tokens[first:after]:
        if token.text == marker_text and not token.member and token.end <= spans[condition_index][0]:
            if marker is not None:
                return False
            marker = token
    return bool(
        marker is not None
        and _skip_postfix_horizontal_trivia(source, spans[then_index][1], marker.start) == marker.start
        and _skip_postfix_horizontal_trivia(source, marker.end, spans[condition_index][0]) == spans[condition_index][0]
    )


_LEGACY_EXPRESSION_PARENT_KINDS = frozenset({
    "Nop", "Expressions", "ExpressionsParen", "NumberLiteral", "Var", "Call",
    "Assign", "OpAssign", "ClassVariable", "BoolLiteral", "If", "While",
    "StringLiteral", "Require", "Path", "InstanceVariable", "ReadInstanceVar",
    "Or", "Return", "And", "Ternary", "NilLiteral", "NilPredicate",
    "NilableCast", "CharLiteral", "Not", "HashLiteral", "ArrayLiteral",
})


def _unique_legacy_if_descendant(
    nodes: list[dict[str, Any]], child_slots: list[list[int]], root_index: int,
    expected_span: tuple[int, int],
) -> int | None:
    pending = [root_index]
    visited: set[int] = set()
    matches: list[int] = []
    while pending:
        index = pending.pop()
        if index in visited:
            _fail("legacy assignment-RHS If tree contains a repeated or cyclic node")
        visited.add(index)
        node = nodes[index]
        if node.get("kind") == "If" and _span_field(node, "span") == expected_span:
            matches.append(index)
        pending.extend(child_slots[index])
    return matches[0] if len(matches) == 1 else None


def _legacy_function_body_owner(
    body_index: int,
    function_def_start_byte: int | None,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    parents: list[int],
    parent_slots: list[int],
    root_index: int,
    tokens: list[_Token],
    def_ends: dict[int, int],
    token_index_by_start: dict[int, int],
) -> bool:
    if function_def_start_byte is None or len(child_slots[body_index]) != 1:
        return False
    function_index = parents[body_index]
    if function_index < 0:
        return False
    function = nodes[function_index]
    function_children = child_slots[function_index]
    if (
        function.get("kind") != "FunctionDef" or len(function_children) != 2
        or function_children[1] != body_index or parent_slots[body_index] != 1
        or nodes[function_children[0]].get("kind") != "FunctionSignature"
    ):
        return False
    opener_index = token_index_by_start.get(function_def_start_byte)
    if opener_index is None or tokens[opener_index].text != b"def":
        return False
    end_index = def_ends.get(opener_index)
    if end_index is None:
        return False
    closing = tokens[end_index]
    if _span_field(function, "span") != (tokens[opener_index].start, closing.end):
        return False
    function_parent = parents[function_index]
    if function_index == root_index:
        return function_parent == -1
    return (
        function_parent == root_index and parent_slots[function_index] >= 0
        and nodes[root_index].get("kind") == "Expressions"
        and function_index in child_slots[root_index]
    )


def _validate_legacy_expression_statement_slot(
    expressions_index: int,
    function_body_expected: bool,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    parents: list[int],
    parent_slots: list[int],
    root_index: int,
    tokens: list[_Token],
    def_ends: dict[int, int],
    token_index_by_start: dict[int, int],
    function_def_start_byte: int | None,
) -> None:
    if expressions_index == root_index:
        if function_body_expected or nodes[expressions_index].get("kind") != "Expressions":
            _fail("legacy assignment-RHS If Expressions root has the wrong source owner")
        return
    parent_index = parents[expressions_index]
    if parent_index < 0:
        _fail("legacy assignment-RHS If statement group is detached")
    parent = nodes[parent_index]
    slot = parent_slots[expressions_index]
    if parent.get("kind") == "FunctionBody":
        if (
            not function_body_expected or slot != 0
            or not _legacy_function_body_owner(
                parent_index, function_def_start_byte, nodes, child_slots, parents,
                parent_slots, root_index, tokens, def_ends, token_index_by_start,
            )
        ):
            _fail("legacy assignment-RHS If FunctionBody is not owned by the typed root FunctionDef")
    elif parent.get("kind") == "If":
        if slot not in {1, 2}:
            _fail("legacy assignment-RHS If Assign is in a generic If condition")
    elif parent.get("kind") == "While":
        if slot != 1:
            _fail("legacy assignment-RHS If Assign is outside a generic While body")
    else:
        _fail("legacy assignment-RHS If statement group is not in a root or control-body slot")


def _validate_legacy_assignment_statement_slot(
    assignment_index: int,
    function_body_expected: bool,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    parents: list[int],
    parent_slots: list[int],
    root_index: int,
    tokens: list[_Token],
    def_ends: dict[int, int],
    token_index_by_start: dict[int, int],
    function_def_start_byte: int | None,
) -> None:
    parent_index = parents[assignment_index]
    if parent_index < 0:
        if function_body_expected or assignment_index != root_index:
            _fail("legacy assignment-RHS If Assign is detached from its generic owner")
        return
    parent_kind = nodes[parent_index].get("kind")
    slot = parent_slots[assignment_index]
    if parent_kind == "Expressions":
        _validate_legacy_expression_statement_slot(
            parent_index, function_body_expected, nodes, child_slots, parents,
            parent_slots, root_index, tokens, def_ends, token_index_by_start,
            function_def_start_byte,
        )
    elif parent_kind == "If":
        if slot not in {1, 2}:
            _fail("legacy assignment-RHS If Assign is in a generic If condition")
    elif parent_kind == "While":
        if slot != 1:
            _fail("legacy assignment-RHS If Assign is outside a generic While body")
    elif parent_kind == "FunctionBody":
        if (
            not function_body_expected or slot != 0
            or not _legacy_function_body_owner(
                parent_index, function_def_start_byte, nodes, child_slots, parents,
                parent_slots, root_index, tokens, def_ends, token_index_by_start,
            )
        ):
            _fail("legacy assignment-RHS If FunctionBody is not owned by the typed root FunctionDef")
    else:
        _fail("legacy assignment-RHS If Assign is not on a generic statement edge")


def _validate_legacy_rhs_path(
    assignment_index: int,
    rhs_if_index: int,
    nodes: list[dict[str, Any]],
    parents: list[int],
    parent_slots: list[int],
) -> None:
    # The source-authenticated prefix If may sit below ordinary wrappers in
    # the assignment value, but cannot be borrowed from a condition edge.
    current_index = rhs_if_index
    visited: set[int] = set()
    reached_rhs_child = False
    while current_index != assignment_index:
        if current_index in visited:
            _fail("legacy assignment-RHS If value path contains a cycle")
        visited.add(current_index)
        parent_index = parents[current_index]
        if parent_index < 0:
            _fail("legacy assignment-RHS If value path is detached from its Assign")
        parent_kind = nodes[parent_index].get("kind")
        slot = parent_slots[current_index]
        if parent_index == assignment_index:
            if slot != 1:
                _fail("legacy assignment-RHS If is not below the Assign value child")
            reached_rhs_child = True
            break
        if parent_kind not in _LEGACY_EXPRESSION_PARENT_KINDS:
            _fail("legacy assignment-RHS If crosses an unsupported value wrapper")
        if parent_kind == "If" and slot not in {1, 2}:
            _fail("legacy assignment-RHS If crosses a value If condition edge")
        if parent_kind == "While" and slot != 1:
            _fail("legacy assignment-RHS If crosses a value While condition edge")
        current_index = parent_index
    if not reached_rhs_child:
        _fail("legacy assignment-RHS If has no exact Assign value path")


def _validate_legacy_owner_path(
    assignment_index: int,
    function_body_expected: bool,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    parents: list[int],
    parent_slots: list[int],
    root_index: int,
    tokens: list[_Token],
    def_ends: dict[int, int],
    token_index_by_start: dict[int, int],
    function_def_start_byte: int | None,
) -> None:
    current_index = assignment_index
    while current_index != root_index:
        parent_index = parents[current_index]
        if parent_index < 0:
            _fail("legacy assignment-RHS If owner path is detached from the generic root")
        parent_kind = nodes[parent_index].get("kind")
        slot = parent_slots[current_index]
        if parent_kind == "FunctionBody":
            if (
                not function_body_expected or slot != 0
                or not _legacy_function_body_owner(
                    parent_index, function_def_start_byte, nodes, child_slots, parents,
                    parent_slots, root_index, tokens, def_ends, token_index_by_start,
                )
            ):
                _fail("legacy assignment-RHS If cannot borrow a FunctionBody owner")
            return
        if parent_kind not in _LEGACY_EXPRESSION_PARENT_KINDS:
            _fail("legacy assignment-RHS If crosses an unsupported generic owner")
        if parent_kind == "If" and slot not in {1, 2}:
            _fail("legacy assignment-RHS If crosses a generic If condition edge")
        if parent_kind == "While" and slot != 1:
            _fail("legacy assignment-RHS If crosses a generic While condition edge")
        current_index = parent_index
    if function_body_expected:
        _fail("legacy FunctionDef source frame reached a generic root without its FunctionBody")


def _source_token_matches(
    source: bytes, tokens: list[_Token], token_index_by_start: dict[int, int],
    start: int, end: int, expected: bytes,
) -> bool:
    token_index = token_index_by_start.get(start)
    if token_index is None:
        return False
    token = tokens[token_index]
    return token.end == end and token.text == expected and source[start:end] == expected


def _validate_legacy_occurrence(
    fact: LegacyAssignmentRhsIfSourceFact,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    spans: list[tuple[int, int]],
    parents: list[int],
    parent_slots: list[int],
    root_index: int,
    source: bytes,
    tokens: list[_Token],
    def_ends: dict[int, int],
    token_index_by_start: dict[int, int],
    assign_indices_by_start: dict[int, list[int]],
    consumed_assigns: set[int],
) -> tuple[int, int]:
    assign_matches = assign_indices_by_start.get(fact.assignment_start_byte, [])
    if len(assign_matches) != 1:
        _fail("source-authored legacy assignment RHS If has no unique candidate Assign node")
    assign_index = assign_matches[0]
    assign = nodes[assign_index]
    children = child_slots[assign_index]
    if (
        assign_index in consumed_assigns or assign.get("kind") != "Assign"
        or spans[assign_index][0] != fact.assignment_start_byte
        or spans[assign_index][1] < fact.rhs_if_end_byte
        or len(children) != 2
    ):
        _fail("legacy assignment-RHS If Assign does not cover its source-authenticated value")
    target_index = children[0]
    target = nodes[target_index]
    target_name = fact.target_name.encode("utf-8")
    if (
        target.get("kind") != "Var" or target.get("name") != fact.target_name
        or spans[target_index] != (fact.assignment_start_byte, fact.target_end_byte)
        or target.get("name_span") is not None
        or source[fact.assignment_start_byte:fact.target_end_byte] != target_name
        or not _source_token_matches(
            source, tokens, token_index_by_start,
            fact.equals_start_byte, fact.equals_end_byte, b"=",
        )
    ):
        _fail("legacy assignment-RHS If target or equals span differs from authored source")

    root_if_index = _unique_legacy_if_descendant(
        nodes, child_slots, children[1], (fact.rhs_if_start_byte, fact.rhs_if_end_byte),
    )
    if (
        root_if_index is None or nodes[root_if_index].get("kind") != "If"
        or spans[root_if_index] != (fact.rhs_if_start_byte, fact.rhs_if_end_byte)
        or nodes[root_if_index].get("end_span") is not None
        or fact.rhs_if_start_byte != fact.if_keyword_start_byte
        or fact.rhs_if_end_byte != fact.end_end_byte
        or not _source_token_matches(
            source, tokens, token_index_by_start,
            fact.if_keyword_start_byte, fact.if_keyword_end_byte, b"if",
        )
        or not _source_token_matches(
            source, tokens, token_index_by_start,
            fact.else_keyword_start_byte, fact.else_keyword_end_byte, b"else",
        )
        or not _source_token_matches(
            source, tokens, token_index_by_start,
            fact.end_start_byte, fact.end_end_byte, b"end",
        )
    ):
        _fail("legacy assignment-RHS If lacks its exact source-authenticated If/else/end span")

    _validate_legacy_assignment_statement_slot(
        assign_index, fact.function_body, nodes, child_slots, parents, parent_slots,
        root_index, tokens, def_ends, token_index_by_start, fact.function_def_start_byte,
    )
    _validate_legacy_rhs_path(assign_index, root_if_index, nodes, parents, parent_slots)
    _validate_legacy_owner_path(
        assign_index, fact.function_body, nodes, child_slots, parents, parent_slots,
        root_index, tokens, def_ends, token_index_by_start, fact.function_def_start_byte,
    )
    return assign_index, root_if_index


def _validate_assignment_rows(
    nodes: list[dict[str, Any]], child_slots: list[list[int]], spans: list[tuple[int, int]], source: bytes,
    occurrences: tuple[AssignmentRhsIfOccurrence, ...] | None = None,
) -> AssignmentRhsIfPlan:
    if type(source) is not bytes or not (len(nodes) == len(child_slots) == len(spans)):
        _fail("assignment-RHS If validation inputs have inconsistent types or lengths")
    tokens = _lex(source)
    occurrences = _assignment_occurrences(source, tokens) if occurrences is None else occurrences
    token_index_by_start = {token.start: index for index, token in enumerate(tokens)}
    token_starts = [token.start for token in tokens]
    # Existing Assign->If shapes without a matching authored local assignment
    # are not source-authenticated by this family.
    if not occurrences:
        for index, node in enumerate(nodes):
            if node.get("kind") == "Assign" and len(child_slots[index]) == 2:
                if nodes[child_slots[index][1]].get("kind") == "If":
                    if not _authentic_postfix_assignment_if(
                        source, tokens, token_starts, token_index_by_start,
                        nodes, child_slots, spans, index,
                    ):
                        _fail("candidate Assign-to-If edge has no authored assignment-RHS If source")
        return AssignmentRhsIfPlan({}, {}, {}, {})
    source_index = _source_control_index(tokens, occurrences)
    controls, frames, def_ends, candidate_frames = source_index
    control_by_opener = {control.opener_index: control for control in controls}
    nominal_occurrences: list[AssignmentRhsIfOccurrence] = []
    legacy_facts: list[LegacyAssignmentRhsIfSourceFact] = []
    for occurrence in occurrences:
        opener_index = token_index_by_start.get(occurrence.if_start_byte)
        if opener_index is None:
            _fail("assignment-RHS If occurrence has no matching source token")
        if (
            _nominal_source_context(
                source, tokens, occurrence, candidate_frames.get(opener_index, ()),
            )
            and _nominal_rhs_is_whole_statement(
                tokens, control_by_opener.get(opener_index, _Control(opener_index, [])),
            )
        ):
            nominal_occurrences.append(occurrence)
            continue
        legacy = _legacy_source_fact(
            occurrence, tokens, control_by_opener, candidate_frames,
        )
        if legacy is None:
            _fail("source-authored assignment RHS If has no admitted nominal or legacy owner route")
        legacy_facts.append(legacy)

    facts: tuple[AssignmentRhsIfSourceFact, ...] = ()
    if nominal_occurrences:
        facts_occ, facts, _, _, _, _ = _discover_assignment_rhs_if_facts(
            source, tokens, tuple(nominal_occurrences), source_index=source_index,
        )
        if facts_occ != tuple(nominal_occurrences) or len(facts) != len(nominal_occurrences):
            _fail("nominal assignment-RHS If source occurrences do not have complete source facts")

    maps = _source_maps(tokens, controls, frames, def_ends)
    parents, parent_slots = _parent_tables(child_slots)
    root_candidates = [index for index, parent in enumerate(parents) if parent < 0]
    if len(root_candidates) != 1:
        _fail("assignment-RHS If owner walk requires one generic tree root")
    root_index = root_candidates[0]
    token_index_by_start = {token.start: index for index, token in enumerate(tokens)}
    token_index_after_end = {token.end: index + 1 for index, token in enumerate(tokens)}
    controls_by_start = {tokens[control.opener_index].start: control for control in controls}
    assign_indices_by_start: dict[int, list[int]] = {}
    for index, node in enumerate(nodes):
        if node.get("kind") == "Assign":
            assign_indices_by_start.setdefault(spans[index][0], []).append(index)
    controls_by_parent: dict[int, dict[int, AssignmentRhsIfControlFact]] = {}
    for fact in facts:
        for control_fact in fact.controls:
            if control_fact.parent_if_start_byte is not None and control_fact.parent_arm_slot is not None:
                controls_by_parent.setdefault(control_fact.parent_if_start_byte, {})[
                    control_fact.parent_arm_slot
                ] = control_fact
    source_size = len(source)

    assignments_by_index: dict[int, AssignmentRhsIfSourceFact] = {}
    controls_by_index: dict[int, AssignmentRhsIfControlFact] = {}
    consumed_assigns: set[int] = set()
    consumed_ifs: set[int] = set()
    for fact in facts:
        assign_matches = assign_indices_by_start.get(fact.assignment_start_byte, [])
        if len(assign_matches) != 1:
            _fail("source-authored assignment RHS If has no unique candidate Assign node")
        assign_index = assign_matches[0]
        assign = nodes[assign_index]
        if assign_index in consumed_assigns or spans[assign_index] != (fact.assignment_start_byte, fact.assignment_end_byte):
            _fail("candidate Assign span does not match the source-authenticated assignment/RHS envelope")
        children = child_slots[assign_index]
        if len(children) != 2:
            _fail("assignment-RHS If Assign must have exact target and value child slots")
        target_index, root_if_index = children
        target = nodes[target_index]
        if (target.get("kind") != "Var" or target.get("name") != fact.target_name
                or spans[target_index] != (fact.target_start_byte, fact.target_end_byte)
                or target.get("name_span") is not None):
            _fail("assignment-RHS If target Var does not match its authored local name/span")
        if (nodes[root_if_index].get("kind") != "If"
                or spans[root_if_index][0] != fact.rhs_if_start_byte):
            _fail("assignment-RHS If must occupy Assign child slot one")
        if (assign.get("value") is not None or assign.get("name") is not None
                or assign.get("call_form") is not None or assign.get("name_span") is not None
                or assign.get("end_span") is not None or assign.get("header_span") is not None
                or assign.get("block_parameters") != []):
            _fail("assignment-RHS If Assign carries unrelated candidate metadata")

        # Only a singleton MethodBody statement or a direct Expressions member
        # is admitted. No control, callback, Case, or nested-expression route
        # is traversed here.
        assign_parent = parents[assign_index]
        if assign_parent < 0:
            _fail("assignment-RHS If Assign is detached from its method body")
        if nodes[assign_parent].get("kind") == "MethodBody":
            if parent_slots[assign_index] != 0 or len(child_slots[assign_parent]) != 1:
                _fail("assignment-RHS If must be the singleton MethodBody statement")
            body_index = assign_parent
        elif nodes[assign_parent].get("kind") == "Expressions":
            body_index = parents[assign_parent]
            if (body_index < 0 or nodes[body_index].get("kind") != "MethodBody"
                    or parent_slots[assign_parent] != 0 or len(child_slots[body_index]) != 1):
                _fail("assignment-RHS If Expressions must be the direct MethodBody statement group")
        else:
            _fail("assignment-RHS If Assign is not a direct MethodBody statement")
        method_index = parents[body_index]
        if (method_index < 0 or nodes[method_index].get("kind") != "MethodDef"
                or parent_slots[body_index] != len(child_slots[method_index]) - 1):
            _fail("assignment-RHS If MethodBody is not the direct final MethodDef child")
        owner_helper = _validation_module()
        method_children = child_slots[method_index]
        method_parent = parents[method_index]
        if (
            len(method_children) != 3
            or nodes[method_children[0]].get("kind") != "MethodSelfReceiver"
            or child_slots[method_children[0]]
            or nodes[method_children[1]].get("kind") != "MethodSignature"
            or method_children[2] != body_index
            or method_parent < 0
            or nodes[method_parent].get("kind") != "NominalBody"
            or not owner_helper._nominal_body_owner(
                method_index, method_parent, nodes, child_slots, parents,
            )
            or not owner_helper._source_def_is_authentic(
                nodes[method_index], source_size, tokens, def_ends, maps,
            )
            or not owner_helper._direct_self_method_source(
                nodes[method_index], nodes[method_children[0]], nodes[method_children[1]],
                source, source_size, tokens, maps, def_ends,
            )
            or not owner_helper._direct_self_signature_is_admitted(
                method_children[1], nodes, child_slots, case_route=True,
            )
        ):
            _fail("assignment-RHS If must reach an admitted direct-self nominal ClassDef/ModuleDef owner")

        pending = [(fact.controls[0], root_if_index)]
        while pending:
            control_fact, node_index = pending.pop()
            if node_index in consumed_ifs:
                _fail("candidate If node is shared by multiple assignment-RHS source controls")
            node = nodes[node_index]
            if (node.get("kind") != "If" or spans[node_index] != (control_fact.start_byte, control_fact.end_byte)
                    or _span_field(node, "end_span") != (control_fact.end_start_byte, control_fact.end_end_byte)
                    or not _neutral(node) or len(child_slots[node_index]) != 3):
                _fail("candidate value-If does not match its source-owned keyword, end, and three child slots")
            token_index = token_index_by_start.get(control_fact.keyword_start_byte)
            source_control = controls_by_start.get(control_fact.keyword_start_byte)
            if (token_index is None or source_control is None or source_control.end_index is None
                    or tokens[token_index].text != b"if" or tokens[token_index].member):
                _fail("candidate value-If has no independently matched source control frame")
            try:
                condition_range, then_range, _ = owner_helper._branch_ranges(
                    tokens, source_control.branches[0],
                )
                else_range = owner_helper._else_body_range(tokens, source_control)
            except ValueError as error:
                raise AssignmentRhsIfWireError(f"value-If source boundary is ambiguous: {error}") from error
            then_range = _trim_arm_separators(
                tokens, token_index_by_start, token_index_after_end, then_range,
            )
            if else_range is not None:
                else_range = _trim_arm_separators(
                    tokens, token_index_by_start, token_index_after_end, else_range,
                )
            if (condition_range != (control_fact.condition_start_byte, control_fact.condition_end_byte)
                    or then_range != (control_fact.then_start_byte, control_fact.then_end_byte)
                    or else_range != (control_fact.else_value_start_byte, control_fact.else_value_end_byte)):
                _fail("source control fact differs from independently derived condition/arm boundaries")
            condition_index, then_index, else_index = child_slots[node_index]
            if (spans[condition_index] != condition_range or spans[then_index] != then_range
                    or spans[else_index] != else_range):
                _fail("candidate value-If condition or arm span differs from authored source bytes")
            if nodes[then_index].get("kind") == "Expressions" or nodes[else_index].get("kind") == "Expressions":
                _fail("assignment-RHS If arm must contain exactly one expression, not an Expressions group")
            _validate_expression_source_range(
                source, tokens, token_index_by_start, token_index_after_end,
                condition_range, "assignment-RHS If condition",
            )
            _validate_expression_subtree(
                nodes, child_slots, condition_index, "assignment-RHS If condition",
            )
            nested_by_slot = controls_by_parent.get(control_fact.keyword_start_byte, {})
            for arm_slot, arm_index, arm_range in (
                (1, then_index, then_range), (2, else_index, else_range),
            ):
                nested_fact = nested_by_slot.get(arm_slot)
                if nested_fact is not None:
                    if (nodes[arm_index].get("kind") != "If"
                            or spans[arm_index] != (nested_fact.start_byte, nested_fact.end_byte)):
                        _fail("nested value-If must be the complete authored parent arm expression")
                    continue
                _validate_expression_source_range(
                    source, tokens, token_index_by_start, token_index_after_end,
                    arm_range, "assignment-RHS If arm",
                )
                _validate_expression_subtree(
                    nodes, child_slots, arm_index, "assignment-RHS If arm",
                )
            consumed_ifs.add(node_index)
            controls_by_index[node_index] = control_fact
            for nested_fact in nested_by_slot.values():
                arm_index = then_index if nested_fact.parent_arm_slot == 1 else else_index if nested_fact.parent_arm_slot == 2 else -1
                if arm_index < 0 or nodes[arm_index].get("kind") != "If" or spans[arm_index][0] != nested_fact.start_byte:
                    _fail("nested value-If must be the complete authored parent arm expression")
                pending.append((nested_fact, arm_index))
        consumed_assigns.add(assign_index)
        assignments_by_index[assign_index] = fact

    legacy_if_indices: set[int] = set()
    for legacy in legacy_facts:
        assign_index, root_if_index = _validate_legacy_occurrence(
            legacy, nodes, child_slots, spans, parents, parent_slots, root_index,
            source, tokens, def_ends, token_index_by_start, assign_indices_by_start,
            consumed_assigns,
        )
        if root_if_index in legacy_if_indices:
            _fail("legacy assignment-RHS If source control is shared by multiple assignments")
        legacy_if_indices.add(root_if_index)
        consumed_assigns.add(assign_index)

    # Retagging an authored Assign/If or creating an unbound value edge cannot
    # hide behind another source family or the absence of this selector.
    expected_if_starts = {occurrence.if_start_byte for occurrence in occurrences}
    for index, node in enumerate(nodes):
        if node.get("kind") == "Assign" and len(child_slots[index]) == 2:
            if nodes[child_slots[index][1]].get("kind") == "If" and index not in consumed_assigns:
                if not _authentic_postfix_assignment_if(
                    source, tokens, token_starts, token_index_by_start,
                    nodes, child_slots, spans, index,
                ):
                    _fail("candidate Assign-to-If edge is not an authenticated assignment-RHS value-If")
        if spans[index][0] in expected_if_starts and node.get("kind") != "If":
            _fail("source-authored assignment RHS If was retagged or erased")
    if len(consumed_ifs) != sum(len(fact.controls) for fact in facts):
        _fail("nominal assignment RHS If family was omitted or incompletely represented")
    if len(legacy_if_indices) != len(legacy_facts):
        _fail("legacy assignment RHS If family was omitted or incompletely represented")
    return AssignmentRhsIfPlan(assignments_by_index, controls_by_index, {}, {})


def validate_assignment_rhs_if_wire(
    nodes: list[dict[str, Any]], child_slots: list[list[int]], spans: list[tuple[int, int]], source_bytes: bytes,
) -> AssignmentRhsIfPlan:
    """Unconditionally reconcile all authored assignment-RHS value-Ifs."""
    return _validate_assignment_rows(nodes, child_slots, spans, source_bytes)


_PROJECTOR_NODE_FIELDS = frozenset({
    "ref", "kind", "span", "name", "value", "call_form", "name_span",
    "path_is_absolute", "is_struct", "is_abstract", "visibility", "end_span",
    "integer_literal", "header_span", "children", "block_parameters",
})
_PROJECTOR_REQUIRED_FIELDS = frozenset({
    "ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children",
})


def validate_assignment_rhs_if_tree(source_bytes: bytes, root: dict[str, Any]) -> AssignmentRhsIfPlan:
    """Validate a raw nested projector tree and return facts by object identity."""
    helper = _validation_module()
    nodes: list[dict[str, Any]] = []
    child_slots: list[list[int]] = []
    spans: list[tuple[int, int]] = []
    raw_by_index: list[dict[str, Any]] = []
    object_index: dict[int, int] = {}
    refs: set[int] = set()
    pending: list[tuple[dict[str, Any], int | None]] = [(root, None)]
    while pending:
        raw, parent = pending.pop()
        if type(raw) is not dict or id(raw) in object_index:
            _fail("projector assignment-RHS If root is not an unshared object tree")
        index = len(nodes)
        object_index[id(raw)] = index
        if not _PROJECTOR_REQUIRED_FIELDS <= raw.keys() or not raw.keys() <= _PROJECTOR_NODE_FIELDS:
            _fail("projector assignment-RHS If node has an unexpected field set")
        if type(raw["ref"]) is not int or raw["ref"] < 0 or raw["ref"] in refs:
            _fail("projector assignment-RHS If candidate refs are invalid or repeated")
        refs.add(raw["ref"])
        row = helper._projector_node_row(raw, source_bytes, f"projector node {index}")
        children = raw["children"]
        if type(children) is not list:
            _fail("projector assignment-RHS If child list is not ordered")
        nodes.append(row)
        raw_by_index.append(raw)
        child_slots.append([])
        span = helper._span(row["span"], len(source_bytes), f"projector node {index} span", empty=raw["kind"] == "Nop")
        spans.append(span)
        if parent is not None:
            child_slots[parent].append(index)
        for child in reversed(children):
            pending.append((child, index))
        if len(nodes) > 100_000:
            _fail("projector assignment-RHS If tree exceeds the existing node cap")
    plan = _validate_assignment_rows(nodes, child_slots, spans, source_bytes)
    return AssignmentRhsIfPlan(
        assignments_by_index=plan.assignments_by_index,
        controls_by_index=plan.controls_by_index,
        assignments_by_id={id(raw_by_index[index]): fact for index, fact in plan.assignments_by_index.items()},
        controls_by_id={id(raw_by_index[index]): fact for index, fact in plan.controls_by_index.items()},
    )
