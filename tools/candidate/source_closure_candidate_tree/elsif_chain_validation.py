"""Source-owned validation for the existing-v4 linked-If ``elsif`` shape.

The candidate wire remains unchanged.  This module independently indexes
authored control keywords, matches each chain's final ``end``, reconciles the
source-derived branch/condition/body ranges with candidate nodes, and requires
the chain root to reach an authenticated method body through statement slots.
It intentionally supports only the byte forms needed by this capability; an
ambiguous lexical form in a source that contains ``elsif`` fails closed.
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Any


class IfChainWireError(ValueError):
    """An If chain is not an authenticated existing-v4 tree shape."""


_IDENTIFIER_START = frozenset(b"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_")
_IDENTIFIER_PART = _IDENTIFIER_START | frozenset(b"0123456789?!")
_OPENERS = frozenset({
    b"unless", b"while", b"until", b"case", b"begin", b"def", b"class",
    b"module", b"struct", b"enum", b"lib", b"macro", b"select", b"for",
})
_DECLARATION_PREFIXES = frozenset({b"private", b"protected", b"public", b"abstract"})
_LINE_CONTINUATIONS = frozenset({
    b".", b"::", b",", b"=", b"+", b"-", b"*", b"/", b"%", b"&",
    b"//", b"|", b"^", b"~", b"<", b">", b"!", b"?", b"(", b"[", b"{",
})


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
    condition_range: tuple[int, int] | None = None
    body_range: tuple[int, int] | None = None


@dataclass
class _Control:
    opener_index: int
    branches: list[_Branch]
    else_index: int | None = None
    end_index: int | None = None


@dataclass
class _Frame:
    kind: bytes
    opener_index: int
    control: _Control | None = None
    end_index: int | None = None


@dataclass(frozen=True)
class _SourceMaps:
    """Constant-time source lookups built once for one wire validation."""

    token_index_by_start: dict[int, int]
    frame_by_opener_kind: dict[tuple[int, bytes], _Frame]
    branch_by_start: dict[int, tuple[_Control, _Branch]]
    branch_position_by_start: dict[int, int]
    def_opener_by_method_start: dict[int, int]


@dataclass(frozen=True)
class IfChainMemberFact:
    """The immutable, source-derived projection facts for one chain If."""

    node_index: int
    start_byte: int
    end_byte: int
    condition_range: tuple[int, int]
    then_range: tuple[int, int]
    else_range: tuple[int, int] | None
    else_location: int | None
    linked_node_index: int | None
    final_end_range: tuple[int, int]
    explicit_else: bool


@dataclass(frozen=True)
class IfChainWirePlan:
    """Validated chain members keyed by their candidate allocation index."""

    members: dict[int, IfChainMemberFact]


def _fail(message: str) -> None:
    raise IfChainWireError(message)


def _identifier_start(byte: int) -> bool:
    return byte >= 0x80 or byte in _IDENTIFIER_START


def _identifier_part(byte: int) -> bool:
    return byte >= 0x80 or byte in _IDENTIFIER_PART


def _skip_quote(source: bytes, cursor: int, quote: int, *, interpolation: bool) -> int:
    start = cursor
    cursor += 1
    while cursor < len(source):
        byte = source[cursor]
        if byte == quote:
            return cursor + 1
        if byte in (0, 0x0A, 0x0D):
            _fail("multiline or NUL quote is outside the elsif source-index profile")
        if byte == ord("\\"):
            cursor += 2
            continue
        if interpolation and byte == ord("#") and cursor + 1 < len(source) and source[cursor + 1] == ord("{"):
            _fail("interpolated strings are outside the elsif source-index profile")
        cursor += 1
    _fail(f"unterminated quoted literal at byte {start}")
    raise AssertionError("unreachable")


def _scan_tokens(source: bytes, *, force_index: bool = False) -> list[_Token]:
    if type(source) is not bytes:
        _fail("If-chain validation requires exact source bytes")
    if not force_index and b"elsif" not in source:
        return []
    try:
        source.decode("utf-8", "strict")
    except UnicodeDecodeError as error:
        raise IfChainWireError("source is not strict UTF-8 while indexing If markers") from error

    tokens: list[_Token] = []
    cursor = 0
    line_before = True
    previous_text: bytes | None = None
    previous_can_end = False
    while cursor < len(source):
        byte = source[cursor]
        if byte in (0x20, 0x09, 0x0C):
            cursor += 1
            continue
        if byte in (0x0A, 0x0D):
            if byte == 0x0D and (cursor + 1 == len(source) or source[cursor + 1] != 0x0A):
                _fail("bare carriage return is outside the elsif source-index profile")
            line_before = True
            cursor += 2 if byte == 0x0D else 1
            continue
        if byte == ord("#"):
            while cursor < len(source) and source[cursor] != 0x0A:
                cursor += 1
            continue
        if byte == ord('"'):
            start = cursor
            cursor = _skip_quote(source, cursor, byte, interpolation=True)
            tokens.append(_Token(b"<literal>", start, cursor, line_before, False))
            line_before = False
            previous_text = b"<literal>"
            previous_can_end = True
            continue
        if byte == ord("'"):
            start = cursor
            cursor = _skip_quote(source, cursor, byte, interpolation=False)
            tokens.append(_Token(b"<literal>", start, cursor, line_before, False))
            line_before = False
            previous_text = b"<literal>"
            previous_can_end = True
            continue
        if byte == ord("%"):
            # The already-admitted binary modulo operator follows an authored
            # expression atom.  Percent-literal introducers start an atom and
            # remain outside this byte-index profile.
            if not previous_can_end:
                _fail("percent syntax is ambiguous in an elsif-bearing source")
            start = cursor
            text = b"%"
            cursor += 1
            member = False
            tokens.append(_Token(text, start, cursor, line_before, member))
            line_before = False
            previous_text = text
            previous_can_end = False
            continue
        if byte == ord("@"):
            # Instance and class variables are expression atoms in existing
            # source-span rows.  Consume the authored identifier as a unit so
            # an embedded keyword-looking suffix cannot become a control.
            start = cursor
            cursor += 1
            if cursor < len(source) and source[cursor] == ord("@"):
                cursor += 1
            if cursor >= len(source) or not _identifier_start(source[cursor]):
                _fail("unsupported @ token in an elsif-bearing source")
            cursor += 1
            while cursor < len(source) and _identifier_part(source[cursor]):
                cursor += 1
            tokens.append(_Token(b"<literal>", start, cursor, line_before, False))
            line_before = False
            previous_text = b"<literal>"
            previous_can_end = True
            continue
        if byte == ord("/") and not previous_can_end:
            _fail("regex syntax is ambiguous in an elsif-bearing source")

        start = cursor
        if byte == ord(":") and not source.startswith(b"::", cursor) and cursor + 1 < len(source) and _identifier_start(source[cursor + 1]):
            cursor += 2
            while cursor < len(source) and _identifier_part(source[cursor]):
                cursor += 1
            text = b"<literal>"
        elif _identifier_start(byte):
            cursor += 1
            while cursor < len(source) and _identifier_part(source[cursor]):
                cursor += 1
            text = source[start:cursor]
        elif ord("0") <= byte <= ord("9"):
            cursor += 1
            while cursor < len(source) and (
                _identifier_part(source[cursor]) or source[cursor] in b"._"
            ):
                cursor += 1
            text = b"<literal>"
        elif source.startswith(b"::", cursor):
            text = b"::"
            cursor += 2
        elif byte == ord("/") and source.startswith(b"//", cursor) and previous_can_end:
            text = b"//"
            cursor += 2
        elif byte in b"()[]{}.,;:=+-*/&|^~<>!?\\":
            text = source[cursor:cursor + 1]
            cursor += 1
        else:
            # UTF-8 bytes in an identifier are consumed as part of that
            # identifier above.  Other syntax here cannot safely establish
            # an authored control-keyword boundary.
            _fail(f"unsupported source token at byte {cursor} in an elsif-bearing source")
        member = previous_text in {b".", b"::"}
        tokens.append(_Token(text, start, cursor, line_before, member))
        line_before = False
        previous_text = text
        previous_can_end = text == b"<literal>" or text in {b")", b"]", b"}"} or (
            bool(text) and _identifier_start(text[0])
        )
    return tokens


def source_has_elsif_chain(source: bytes) -> bool:
    """Detect a complete authored chain without consulting candidate fields."""
    if type(source) is not bytes:
        _fail("If-chain source detection requires exact source bytes")
    tokens = _scan_tokens(source)
    if not tokens:
        return False
    controls, _def_ends, _frames = _build_source_controls(tokens)
    return any(len(control.branches) > 1 and control.end_index is not None for control in controls)


def _block_parameter_close(tokens: list[_Token], close_index: int) -> bool:
    """Recognize the closing pipe of the admitted ``do |a, b|`` header."""
    if close_index < 2 or tokens[close_index].text != b"|":
        return False
    opener = close_index - 1
    while opener >= 0 and close_index - opener <= 32:
        if tokens[opener].text == b"do" and not tokens[opener].member:
            break
        if tokens[opener].text in {b";", b"end", b"then", b"else", b"elsif"}:
            return False
        opener -= 1
    if opener < 0 or tokens[opener].text != b"do":
        return False
    if opener + 1 >= close_index or tokens[opener + 1].text != b"|":
        return False
    params = tokens[opener + 2:close_index]
    if not params:
        return False
    expect_name = True
    for token in params:
        if expect_name:
            if token.text in {b"*", b"&"}:
                continue
            if not token.text or not _identifier_start(token.text[0]) or token.member:
                return False
            expect_name = False
        elif token.text == b",":
            expect_name = True
        else:
            return False
    return not expect_name


def _statement_position(tokens: list[_Token], index: int) -> bool:
    if index == 0:
        return True
    token = tokens[index]
    previous = tokens[index - 1]
    if previous.text in {b";", b"then", b"else", b"elsif", b"do"}:
        return True
    if (
        previous.text in _DECLARATION_PREFIXES
        and not previous.member
        and token.text in _OPENERS
    ):
        return _statement_position(tokens, index - 1)
    if token.line_before:
        if previous.text == b"|" and _block_parameter_close(tokens, index - 1):
            return True
        return previous.text not in _LINE_CONTINUATIONS
    return False


def _assignment_rhs_if_value_position(tokens: list[_Token], index: int) -> bool:
    """Recognize only a bare local ``name = if`` value opener for balancing.

    This does not create an elsif-chain control.  It only keeps the value If's
    closing ``end`` from consuming the enclosing method frame while a later
    statement-level chain is indexed.
    """
    if index < 2 or tokens[index - 1].text != b"=":
        return False
    target = tokens[index - 2]
    return (
        not target.member
        and bool(target.text)
        and _identifier_start(target.text[0])
        and all(_identifier_part(byte) for byte in target.text[1:])
    )


def _while_header_do(tokens: list[_Token], index: int, stack: list[_Frame]) -> bool:
    if not stack or stack[-1].kind not in {b"while", b"until", b"for"}:
        return False
    opener = stack[-1].opener_index
    for cursor in range(opener + 1, index):
        if tokens[cursor].text in {b";", b"then"}:
            return False
        if tokens[cursor].line_before and cursor > opener + 1 and tokens[cursor - 1].text not in _LINE_CONTINUATIONS:
            return False
    return True


def _build_source_controls(tokens: list[_Token]) -> tuple[list[_Control], dict[int, int], list[_Frame]]:
    controls: list[_Control] = []
    stack: list[_Frame] = []
    frames: list[_Frame] = []
    def_ends: dict[int, int] = {}
    for index, token in enumerate(tokens):
        if token.member:
            continue
        text = token.text
        if text == b"if":
            if _statement_position(tokens, index):
                control = _Control(index, [_Branch(index, b"if")])
                controls.append(control)
                frame = _Frame(b"if", index, control)
                frames.append(frame)
                stack.append(frame)
            elif _assignment_rhs_if_value_position(tokens, index):
                # Assignment-value Ifs are not members of the statement-chain
                # selector. Retain only their lexical frame so their `end`
                # cannot close the enclosing def before later elsif chains.
                frame = _Frame(b"if", index)
                frames.append(frame)
                stack.append(frame)
            continue
        if (
            text == b"def" and index > 0
            and tokens[index - 1].text == b"abstract"
            and not tokens[index - 1].member
        ):
            # Abstract declarations have no body-closing `end` in the
            # supported source profile, so they cannot be stack frames.
            continue
        if text in _OPENERS and _statement_position(tokens, index):
            frame = _Frame(text, index)
            frames.append(frame)
            stack.append(frame)
            continue
        if text == b"do":
            if not _while_header_do(tokens, index, stack):
                frame = _Frame(b"do", index)
                frames.append(frame)
                stack.append(frame)
            continue
        if text == b"elsif":
            if not stack or stack[-1].kind != b"if" or stack[-1].control is None:
                _fail("bare elsif marker is not owned by the innermost source If")
            control = stack[-1].control
            if control.else_index is not None:
                _fail("source elsif marker follows a final else arm")
            control.branches[-1].boundary_index = index
            control.branches.append(_Branch(index, b"elsif"))
            continue
        if text == b"else":
            if stack and stack[-1].kind == b"if" and stack[-1].control is not None:
                control = stack[-1].control
                if control.else_index is not None:
                    _fail("source If contains more than one final else marker")
                control.branches[-1].boundary_index = index
                control.else_index = index
            continue
        if text == b"end":
            if not stack:
                _fail("bare end has no source control owner in an elsif-bearing source")
            frame = stack.pop()
            frame.end_index = index
            if frame.control is not None:
                control = frame.control
                if control.else_index is None:
                    control.branches[-1].boundary_index = index
                control.end_index = index
            if frame.kind == b"def":
                def_ends[frame.opener_index] = index
    if stack:
        # A valid source candidate should already be syntactically closed.  A
        # partially understood opener could conceal which end belongs to an
        # elsif chain, so do not derive a permissive plan from it.
        _fail("unmatched source control opener in an elsif-bearing source")
    return controls, def_ends, frames


def _depth_step(text: bytes, depth: list[int]) -> None:
    if text in {b"(", b"[", b"{"}:
        depth[0] += 1
    elif text in {b")", b"]", b"}"}:
        depth[0] -= 1
        if depth[0] < 0:
            _fail("unbalanced source delimiter in an elsif header")


def _branch_ranges(tokens: list[_Token], branch: _Branch) -> tuple[tuple[int, int], tuple[int, int], int]:
    boundary = branch.boundary_index
    if boundary is None:
        _fail("source If branch has no independently matched boundary")
    opener = branch.token_index
    depth = [0]
    separator_index: int | None = None
    body_index: int | None = None
    for cursor in range(opener + 1, boundary):
        token = tokens[cursor]
        previous = tokens[cursor - 1]
        if depth[0] == 0 and token.text == b"then" and not token.member:
            separator_index = cursor
            body_index = cursor + 1
            break
        if depth[0] == 0 and token.text == b";":
            separator_index = cursor
            body_index = cursor + 1
            break
        if (
            depth[0] == 0
            and token.line_before
            and cursor > opener + 1
            and previous.text not in _LINE_CONTINUATIONS
        ):
            separator_index = cursor
            body_index = cursor
            break
        _depth_step(token.text, depth)
    if separator_index is None:
        boundary_token = tokens[boundary]
        previous = tokens[boundary - 1]
        if boundary_token.line_before and previous.text not in _LINE_CONTINUATIONS:
            separator_index = boundary
            body_index = boundary
    if separator_index is None or body_index is None:
        _fail("If condition/body separator is not source-authenticated")
    condition_tokens = tokens[opener + 1:separator_index]
    if not condition_tokens or any(token.text == b";" for token in condition_tokens):
        _fail("If condition is empty or crosses an unsupported statement separator")
    if depth[0] != 0:
        _fail("If condition has unbalanced delimiters")
    body_tokens = tokens[body_index:boundary]
    condition_range = (condition_tokens[0].start, condition_tokens[-1].end)
    if body_tokens:
        body_range = (body_tokens[0].start, body_tokens[-1].end)
    else:
        body_range = (tokens[boundary].start, tokens[boundary].start)
    return condition_range, body_range, body_index


def _else_body_range(tokens: list[_Token], control: _Control) -> tuple[int, int] | None:
    if control.else_index is None or control.end_index is None:
        return None
    body = tokens[control.else_index + 1:control.end_index]
    end_start = tokens[control.end_index].start
    return (body[0].start, body[-1].end) if body else (end_start, end_start)


def _span(value: Any, source_size: int, label: str, *, empty: bool = False) -> tuple[int, int]:
    if type(value) is not dict:
        _fail(f"{label} is missing an exact source byte range")
    start = value.get("start_byte")
    end = value.get("end_byte")
    if (
        type(start) is not int or type(end) is not int or start < 0 or end < start
        or (not empty and start == end) or end > source_size
        or value.get("revision_ref") != "r0"
    ):
        _fail(f"{label} is not a valid row-local source byte range")
    return start, end


def _neutral_if(node: dict[str, Any]) -> bool:
    return (
        node.get("value") is None
        and node.get("call_form") is None
        and node.get("name") is None
        and node.get("name_span") is None
        and node.get("path_is_absolute") is False
        and node.get("is_struct") is False
        and node.get("is_abstract") is False
        and node.get("visibility") is None
        and node.get("integer_literal") is None
        and node.get("header_span") is None
        and node.get("block_parameters") == []
    )


def _parent_tables(child_slots: list[list[int]]) -> tuple[list[int], list[int]]:
    parents = [-1] * len(child_slots)
    parent_slots = [-1] * len(child_slots)
    for parent, children in enumerate(child_slots):
        for slot, child in enumerate(children):
            if type(child) is not int or not 0 <= child < len(child_slots) or parents[child] != -1:
                _fail("If-chain owner walk received non-tree child topology")
            parents[child] = parent
            parent_slots[child] = slot
    return parents, parent_slots


def _source_maps(
    tokens: list[_Token], controls: list[_Control], frames: list[_Frame], def_ends: dict[int, int],
) -> _SourceMaps:
    token_index_by_start = {token.start: index for index, token in enumerate(tokens)}
    frame_by_opener_kind = {(frame.opener_index, frame.kind): frame for frame in frames}
    branch_by_start: dict[int, tuple[_Control, _Branch]] = {}
    branch_position_by_start: dict[int, int] = {}
    for control in controls:
        for branch_position, branch in enumerate(control.branches):
            branch_start = tokens[branch.token_index].start
            branch_by_start[branch_start] = (control, branch)
            branch_position_by_start[branch_start] = branch_position
    def_opener_by_method_start: dict[int, int] = {}
    for opener_index in def_ends:
        token = tokens[opener_index]
        def_opener_by_method_start[token.start] = opener_index
        if (
            opener_index > 0 and tokens[opener_index - 1].text in _DECLARATION_PREFIXES
            and not tokens[opener_index - 1].member
        ):
            def_opener_by_method_start[tokens[opener_index - 1].start] = opener_index
    return _SourceMaps(
        token_index_by_start=token_index_by_start,
        frame_by_opener_kind=frame_by_opener_kind,
        branch_by_start=branch_by_start,
        branch_position_by_start=branch_position_by_start,
        def_opener_by_method_start=def_opener_by_method_start,
    )


def _source_def_is_authentic(
    node: dict[str, Any], source_size: int, tokens: list[_Token],
    def_ends: dict[int, int], maps: _SourceMaps,
) -> bool:
    start, end = _span(node.get("span"), source_size, "MethodDef span")
    if node.get("kind") != "MethodDef":
        return False
    opener = maps.def_opener_by_method_start.get(start)
    if opener is None or opener not in def_ends:
        return False
    closing = tokens[def_ends[opener]]
    return end == closing.end and _span(
        node.get("end_span"), source_size, "MethodDef end_span",
    ) == (closing.start, closing.end)


def _matched_frame(
    node: dict[str, Any],
    expected_kind: bytes,
    source_size: int,
    tokens: list[_Token],
    maps: _SourceMaps,
) -> _Frame | None:
    try:
        start, end = _span(node.get("span"), source_size, f"{expected_kind.decode('ascii')} span")
        raw_end_span = node.get("end_span")
        if raw_end_span is None and expected_kind == b"while":
            end_range = None
        else:
            end_range = _span(raw_end_span, source_size, f"{expected_kind.decode('ascii')} end_span")
    except IfChainWireError:
        return None
    token_index = maps.token_index_by_start.get(start)
    if token_index is None or tokens[token_index].text != expected_kind or tokens[token_index].member:
        return None
    frame = maps.frame_by_opener_kind.get((token_index, expected_kind))
    if frame is None or frame.end_index is None:
        return None
    closing = tokens[frame.end_index]
    if (start, end) != (tokens[token_index].start, closing.end):
        return None
    if end_range is not None and end_range != (closing.start, closing.end):
        return None
    return frame


def _source_call_block_is_authentic(
    call_index: int,
    nodes: list[dict[str, Any]],
    children: list[list[int]],
    source: bytes,
    source_size: int,
    tokens: list[_Token],
    maps: _SourceMaps,
) -> bool:
    if nodes[call_index].get("kind") != "CallWithBlock" or len(children[call_index]) != 2:
        return False
    call_child, block_index = children[call_index]
    if nodes[call_child].get("kind") != "Call" or nodes[block_index].get("kind") != "Block":
        return False
    if len(children[block_index]) != 1:
        return False
    try:
        call_span = _span(nodes[call_child].get("span"), source_size, "callback Call span")
        owner_span = _span(nodes[call_index].get("span"), source_size, "callback CallWithBlock span")
        block_span = _span(nodes[block_index].get("span"), source_size, "callback Block span")
    except IfChainWireError:
        return False
    frame = _matched_frame(nodes[block_index], b"do", source_size, tokens, maps)
    if frame is None or frame.end_index is None:
        return False
    do_token = tokens[frame.opener_index]
    end_token = tokens[frame.end_index]
    if (
        block_span != (do_token.start, end_token.end)
        or call_span[0] != owner_span[0]
        or call_span[1] > block_span[0]
        or owner_span != (call_span[0], block_span[1])
    ):
        return False
    return all(byte in b" \t\r\n\f" for byte in source[call_span[1]:block_span[0]])


def _statement_route_to_method(
    index: int,
    nodes: list[dict[str, Any]],
    children: list[list[int]],
    parents: list[int],
    parent_slots: list[int],
    source: bytes,
    source_size: int,
    tokens: list[_Token],
    controls: list[_Control],
    maps: _SourceMaps,
    def_ends: dict[int, int],
) -> bool:
    current = index
    steps = 0
    reached_case_arm = False
    reached_callback = False
    while steps <= len(nodes):
        parent_index = parents[current]
        if parent_index < 0:
            return False
        parent = nodes[parent_index]
        kind = parent.get("kind")
        slot = parent_slots[current]
        if kind == "Expressions":
            if not children[parent_index]:
                return False
            current = parent_index
            steps += 1
            continue
        if kind in {"If", "Unless"}:
            expected = b"if" if kind == "If" else b"unless"
            if slot not in {1, 2}:
                return False
            if kind == "If":
                if not _matched_if_parent(parent, slot, source_size, tokens, maps):
                    return False
            elif _matched_frame(parent, expected, source_size, tokens, maps) is None:
                return False
            current = parent_index
            steps += 1
            continue
        if kind == "While":
            if slot != 1 or _matched_frame(parent, b"while", source_size, tokens, maps) is None:
                return False
            current = parent_index
            steps += 1
            continue
        if kind == "WhenBody":
            arm_index = parents[parent_index]
            if not (
                slot == 0 and len(children[parent_index]) == 1
                and arm_index >= 0 and nodes[arm_index].get("kind") == "WhenArm"
                and parent_slots[parent_index] == 1 and len(children[arm_index]) == 2
                and nodes[children[arm_index][0]].get("kind") == "WhenHeader"
            ):
                return False
            reached_case_arm = True
            current = parent_index
            steps += 1
            continue
        if kind == "ElseArm":
            case_index = parents[parent_index]
            if not (
                slot == 0 and len(children[parent_index]) == 1
                and case_index >= 0 and nodes[case_index].get("kind") == "Case"
                and parent_slots[parent_index] == len(children[case_index]) - 1
                and parent_slots[parent_index] > 0
            ):
                return False
            reached_case_arm = True
            current = parent_index
            steps += 1
            continue
        if kind == "WhenArm":
            if not (
                slot == 1 and len(children[parent_index]) == 2
                and nodes[children[parent_index][0]].get("kind") == "WhenHeader"
            ):
                return False
            reached_case_arm = True
            current = parent_index
            steps += 1
            continue
        if kind == "Case":
            if slot <= 0 or _matched_frame(parent, b"case", source_size, tokens, maps) is None:
                return False
            reached_case_arm = True
            current = parent_index
            steps += 1
            continue
        if kind == "Block":
            call_index = parents[parent_index]
            if not (
                slot == 0 and len(children[parent_index]) == 1
                and call_index >= 0 and nodes[call_index].get("kind") == "CallWithBlock"
                and len(children[call_index]) == 2 and children[call_index][1] == parent_index
                and parent_slots[parent_index] == 1
                and _matched_frame(parent, b"do", source_size, tokens, maps) is not None
                and _source_call_block_is_authentic(
                    call_index, nodes, children, source, source_size, tokens, maps,
                )
            ):
                return False
            reached_callback = True
            current = call_index
            steps += 1
            continue
        if kind == "MethodBody":
            if slot != 0 or len(children[parent_index]) != 1:
                return False
            method_index = parents[parent_index]
            if method_index < 0 or nodes[method_index].get("kind") != "MethodDef":
                return False
            return _admitted_method_owner(
                method_index, parent_index, nodes, children, parents, parent_slots,
                source, source_size, tokens, maps, def_ends, reached_case_arm, reached_callback,
            )
        return False
    return False


def _matched_if_parent(
    node: dict[str, Any], slot: int, source_size: int, tokens: list[_Token], maps: _SourceMaps,
) -> bool:
    try:
        start, end = _span(node.get("span"), source_size, "If ancestor span")
        end_range = _span(node.get("end_span"), source_size, "If ancestor end_span")
    except IfChainWireError:
        return False
    match = maps.branch_by_start.get(start)
    if match is None:
        return False
    control, branch = match
    if control.end_index is None:
        return False
    closing = tokens[control.end_index]
    if (start, end) != (tokens[branch.token_index].start, closing.end) or end_range != (closing.start, closing.end):
        return False
    if slot == 1:
        return True
    branch_position = maps.branch_position_by_start[start]
    if branch_position + 1 < len(control.branches):
        return control.branches[branch_position + 1].kind == b"elsif"
    return control.else_index is not None


def _admitted_method_owner(
    method_index: int,
    body_index: int,
    nodes: list[dict[str, Any]],
    children: list[list[int]],
    parents: list[int],
    parent_slots: list[int],
    source: bytes,
    source_size: int,
    tokens: list[_Token],
    maps: _SourceMaps,
    def_ends: dict[int, int],
    reached_case_arm: bool,
    reached_callback: bool,
) -> bool:
    method = nodes[method_index]
    method_children = children[method_index]
    if not _source_def_is_authentic(method, source_size, tokens, def_ends, maps):
        return False
    if not method_children or method_children[-1] != body_index:
        return False
    if len(children[body_index]) != 1:
        return False
    if len(method_children) == 2 and nodes[method_children[0]].get("kind") == "MethodSignature":
        member_index = method_index
        owner_parent = parents[method_index]
        if owner_parent < 0:
            return False
        if nodes[owner_parent].get("kind") == "VisibilityModifier":
            wrapper = nodes[owner_parent]
            if not (
                len(children[owner_parent]) == 1 and children[owner_parent][0] == method_index
                and wrapper.get("visibility") in {"Private", "Protected"}
            ):
                return False
            try:
                wrapper_span = _span(wrapper.get("span"), source_size, "visibility wrapper span")
                method_span = _span(method.get("span"), source_size, "wrapped MethodDef span")
            except IfChainWireError:
                return False
            keyword = b"private" if wrapper["visibility"] == "Private" else b"protected"
            wrapper_token_index = maps.token_index_by_start.get(wrapper_span[0])
            if wrapper_token_index is None:
                return False
            wrapper_token = tokens[wrapper_token_index]
            if (
                wrapper_token.text != keyword
                or wrapper_token.end > method_span[0]
                or wrapper_span != (wrapper_token.start, method_span[1])
                or not all(byte in b" \t" for byte in source[wrapper_token.end:method_span[0]])
                or parent_slots[method_index] != 0
            ):
                return False
            member_index = owner_parent
            owner_parent = parents[member_index]
        return _nominal_body_owner(member_index, owner_parent, nodes, children, parents)
    if (
        len(method_children) == 3
        and nodes[method_children[0]].get("kind") == "MethodSelfReceiver"
        and not children[method_children[0]]
        and nodes[method_children[1]].get("kind") == "MethodSignature"
        and _direct_self_method_source(
            method, nodes[method_children[0]], nodes[method_children[1]], source,
            source_size, tokens, maps, def_ends,
        )
        and _direct_self_signature_is_admitted(
            method_children[1], nodes, children, case_route=reached_case_arm,
        )
    ):
        # Existing ordinary direct-self nominal ownership admits a method-body
        # chain without an extra Case or callback corridor.  Case ancestry
        # keeps its narrower signature subset above; callback ancestry has
        # already been authenticated while ascending the statement route.
        return _direct_self_nominal_body_owner(
            method_index, nodes, children, parents, parent_slots,
            source, source_size, tokens, maps,
        )
    return False


def _direct_self_nominal_body_owner(
    method_index: int,
    nodes: list[dict[str, Any]],
    children: list[list[int]],
    parents: list[int],
    parent_slots: list[int],
    source: bytes,
    source_size: int,
    tokens: list[_Token],
    maps: _SourceMaps,
) -> bool:
    owner_member = method_index
    owner_parent = parents[method_index]
    if owner_parent >= 0 and nodes[owner_parent].get("kind") == "VisibilityModifier":
        wrapper = nodes[owner_parent]
        if (
            len(children[owner_parent]) != 1
            or children[owner_parent][0] != method_index
            or wrapper.get("visibility") not in {"Private", "Protected"}
            or parent_slots[method_index] != 0
        ):
            return False
        try:
            wrapper_span = _span(wrapper.get("span"), source_size, "direct-self visibility span")
            method_span = _span(nodes[method_index].get("span"), source_size, "wrapped direct-self MethodDef span")
        except IfChainWireError:
            return False
        keyword = b"private" if wrapper["visibility"] == "Private" else b"protected"
        wrapper_token_index = maps.token_index_by_start.get(wrapper_span[0])
        if wrapper_token_index is None:
            return False
        wrapper_token = tokens[wrapper_token_index]
        if (
            wrapper_token.text != keyword
            or wrapper_span != (wrapper_token.start, method_span[1])
            or wrapper_token.end > method_span[0]
            or not all(byte in b" \t" for byte in source[wrapper_token.end:method_span[0]])
        ):
            return False
        owner_member = owner_parent
        owner_parent = parents[owner_parent]
    return _nominal_body_owner(owner_member, owner_parent, nodes, children, parents)


def _nominal_body_owner(
    member_index: int, body_parent: int, nodes: list[dict[str, Any]],
    children: list[list[int]], parents: list[int],
) -> bool:
    if body_parent < 0 or nodes[body_parent].get("kind") != "NominalBody":
        return False
    if member_index not in children[body_parent]:
        return False
    owner_index = parents[body_parent]
    return (
        owner_index >= 0 and nodes[owner_index].get("kind") in {"ClassDef", "ModuleDef"}
        and children[owner_index] and children[owner_index][-1] == body_parent
    )


def _direct_self_method_source(
    method: dict[str, Any], receiver: dict[str, Any], signature: dict[str, Any],
    source: bytes, source_size: int, tokens: list[_Token], maps: _SourceMaps,
    def_ends: dict[int, int],
) -> bool:
    try:
        method_start, method_end = _span(method.get("span"), source_size, "direct-self MethodDef span")
        receiver_span = _span(receiver.get("span"), source_size, "direct-self receiver span")
        name_span = _span(method.get("name_span"), source_size, "direct-self method name span")
        signature_span = _span(signature.get("span"), source_size, "direct-self signature span")
        end_span = _span(method.get("end_span"), source_size, "direct-self MethodDef end_span")
    except IfChainWireError:
        return False
    if receiver.get("value") != "self" or source[receiver_span[0]:receiver_span[1]] != b"self":
        return False
    name = method.get("name")
    if type(name) is not str or source[name_span[0]:name_span[1]] != name.encode("utf-8"):
        return False
    opener = maps.def_opener_by_method_start.get(method_start)
    receiver_token = maps.token_index_by_start.get(receiver_span[0])
    name_token = maps.token_index_by_start.get(name_span[0])
    if opener is None or receiver_token is None or name_token is None:
        return False
    if tokens[opener].text != b"def" or tokens[receiver_token].text != b"self" or tokens[name_token].text != name.encode("utf-8"):
        return False
    if not (opener < receiver_token < name_token and tokens[opener].end <= receiver_span[0] < receiver_span[1] < name_span[0]):
        return False
    dot = receiver_token + 1
    if dot >= len(tokens) or tokens[dot].text != b"." or dot + 1 != name_token:
        return False
    if not (
        all(byte in b" \t" for byte in source[tokens[opener].end:receiver_span[0]])
        and all(byte in b" \t" for byte in source[receiver_span[1]:tokens[dot].start])
        and all(byte in b" \t" for byte in source[tokens[dot].end:name_span[0]])
        and name_span[1] <= signature_span[0] < signature_span[1]
    ):
        return False
    closing_index = def_ends.get(opener)
    if closing_index is None:
        return False
    closing = tokens[closing_index]
    return method_end == closing.end and end_span == (closing.start, closing.end)


def _direct_self_signature_is_admitted(
    signature_index: int, nodes: list[dict[str, Any]], children: list[list[int]], *, case_route: bool,
) -> bool:
    parts = children[signature_index]
    if not parts:
        return False
    for part_index in parts[:-1]:
        if nodes[part_index].get("kind") != "MethodParameter":
            return False
        if len(children[part_index]) != 1:
            return False
        restriction_index = children[part_index][0]
        restriction = nodes[restriction_index]
        if restriction.get("kind") not in {"Path", "NilableType"}:
            return False
        if case_route and not _valid_case_nilable(restriction_index, children, nodes):
            return False
    result_index = parts[-1]
    result = nodes[result_index]
    if result.get("kind") not in {"Path", "NilableType", "SelfType"}:
        return False
    if result.get("kind") == "SelfType" and len(parts) > 1:
        return False
    return not case_route or _valid_case_nilable(result_index, children, nodes)


def _valid_case_nilable(index: int, children: list[list[int]], nodes: list[dict[str, Any]]) -> bool:
    if nodes[index].get("kind") != "NilableType":
        return True
    return (
        len(children[index]) == 1 and nodes[children[index][0]].get("kind") == "Path"
    )


def _validate_source_if_if_edges(
    nodes: list[dict[str, Any]], child_slots: list[list[int]], spans: list[tuple[int, int]],
    controls: list[_Control], tokens: list[_Token], maps: _SourceMaps,
) -> None:
    controls_by_start = {tokens[control.opener_index].start: control for control in controls if control.end_index is not None}
    for parent_index, node in enumerate(nodes):
        children = child_slots[parent_index]
        if node.get("kind") != "If" or len(children) != 3:
            continue
        child_index = children[2]
        child = nodes[child_index]
        if child.get("kind") != "If":
            continue
        parent_match = maps.branch_by_start.get(spans[parent_index][0])
        if parent_match is None:
            _fail("candidate If-to-If child-two edge lacks a source-matched If frame")
        parent_control, parent_branch = parent_match
        if parent_control.end_index is None:
            _fail("candidate If-to-If child-two edge lacks a source-matched If frame")
        parent_end = tokens[parent_control.end_index]
        if spans[parent_index] != (tokens[parent_branch.token_index].start, parent_end.end):
            _fail("candidate If-to-If parent span differs from its source-matched If frame")
        child_start = spans[child_index][0]
        try:
            if _span(nodes[parent_index].get("end_span"), parent_end.end, "If parent end_span") != (
                parent_end.start, parent_end.end,
            ):
                _fail("candidate If-to-If parent end differs from its source-matched If frame")
        except IfChainWireError:
            _fail("candidate If-to-If parent end differs from its source-matched If frame")
        branch_position = maps.branch_position_by_start[spans[parent_index][0]]
        next_branch = (
            parent_control.branches[branch_position + 1]
            if branch_position + 1 < len(parent_control.branches) else None
        )
        source_link = (
            next_branch is not None
            and next_branch.kind == b"elsif"
            and tokens[next_branch.token_index].start == child_start
        )
        if source_link:
            continue
        # An ordinary If nested in an explicit final else is still the old
        # valid shape, but the nested control must own its independent end.
        if parent_control.else_index is None:
            _fail("candidate If-to-If child-two edge is neither an elsif link nor an authored else body")
        else_index = parent_control.else_index
        expected_start_index = else_index + 1
        if (
            expected_start_index >= parent_control.end_index
            or tokens[expected_start_index].text != b"if"
            or tokens[expected_start_index].start != child_start
            or child_start not in controls_by_start
        ):
            _fail("nested If after explicit else lacks its own source-authenticated control frame")
        child_control = controls_by_start[child_start]
        if child_control.end_index == parent_control.end_index:
            _fail("nested ordinary If after explicit else borrows the outer If end")


def validate_elsif_chain_wire(
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    spans: list[tuple[int, int]],
    source_bytes: bytes,
) -> IfChainWirePlan:
    """Reconcile every authored elsif chain, even when projection is unselected."""
    if type(source_bytes) is not bytes or not (len(nodes) == len(child_slots) == len(spans)):
        _fail("If-chain validation inputs have inconsistent types or lengths")
    has_if_to_if_edge = any(
        node.get("kind") == "If" and len(children) == 3
        and 0 <= children[2] < len(nodes) and nodes[children[2]].get("kind") == "If"
        for node, children in zip(nodes, child_slots, strict=True)
    )
    tokens = _scan_tokens(source_bytes, force_index=has_if_to_if_edge)
    if not tokens:
        return IfChainWirePlan({})
    controls, def_ends, frames = _build_source_controls(tokens)
    maps = _source_maps(tokens, controls, frames, def_ends)
    chains = [control for control in controls if len(control.branches) > 1 and control.end_index is not None]
    if not chains:
        # Even without an elsif control, prevent a fabricated old If->If edge
        # from treating an unrelated literal `end` as a source chain.
        _validate_source_if_if_edges(nodes, child_slots, spans, controls, tokens, maps)
        return IfChainWirePlan({})

    parents, parent_slots = _parent_tables(child_slots)
    source_size = len(source_bytes)
    by_start: dict[int, list[int]] = {}
    for index, node in enumerate(nodes):
        if node.get("kind") == "If":
            by_start.setdefault(spans[index][0], []).append(index)
    facts: dict[int, IfChainMemberFact] = {}
    chain_if_indices: set[int] = set()

    for control in chains:
        assert control.end_index is not None
        end_token = tokens[control.end_index]
        final_end = (end_token.start, end_token.end)
        member_indices: list[int] = []
        branch_facts: list[tuple[_Branch, int, tuple[int, int], tuple[int, int]]] = []
        for branch in control.branches:
            opener = tokens[branch.token_index]
            matches = by_start.get(opener.start, [])
            if len(matches) != 1:
                _fail("source-authored If/elsif keyword has no unique candidate If node")
            node_index = matches[0]
            node = nodes[node_index]
            node_span = spans[node_index]
            if node_span != (opener.start, end_token.end):
                _fail("chain If candidate span differs from its independently matched source envelope")
            if _span(node.get("end_span"), source_size, "chain If end_span") != final_end:
                _fail("if/elsif chain end span must match the source-authenticated final end")
            if source_bytes[final_end[0]:final_end[1]] != b"end":
                _fail("chain end range is not the exact authored end token")
            if not _neutral_if(node):
                _fail("chain If has unrelated candidate metadata")
            if len(child_slots[node_index]) != 3:
                _fail("chain If must have exactly condition, then, and else child slots")
            condition_range, body_range, _body_index = _branch_ranges(tokens, branch)
            condition_index, body_index, else_index = child_slots[node_index]
            if spans[condition_index] != condition_range:
                _fail("candidate If condition does not match its source-owned condition range")
            if spans[body_index] != body_range:
                _fail("candidate If then body does not match its source-owned branch range")
            member_indices.append(node_index)
            branch_facts.append((branch, node_index, condition_range, body_range))
        for position, (branch, node_index, condition_range, body_range) in enumerate(branch_facts):
            child_else = child_slots[node_index][2]
            next_member = member_indices[position + 1] if position + 1 < len(member_indices) else None
            if next_member is not None:
                if child_else != next_member or spans[child_else][0] != tokens[control.branches[position + 1].token_index].start:
                    _fail("source elsif marker is not represented by the direct candidate If child-two edge")
                else_location = tokens[control.branches[position + 1].token_index].start
                else_range = spans[next_member]
            elif control.else_index is not None:
                else_range = _else_body_range(tokens, control)
                assert else_range is not None
                if spans[child_else] != else_range:
                    _fail("terminal chain else child does not match the source-owned final else body")
                else_location = tokens[control.else_index].start
            else:
                nop = nodes[child_else]
                nop_span = spans[child_else]
                if (
                    nop.get("kind") != "Nop"
                    or nop_span != (end_token.start, end_token.start)
                    or child_slots[child_else]
                    or not _neutral_if(nop)
                ):
                    _fail("terminal no-else chain member lacks its exact source-end Nop anchor")
                else_range = None
                else_location = None
            facts[node_index] = IfChainMemberFact(
                node_index=node_index,
                start_byte=tokens[branch.token_index].start,
                end_byte=end_token.end,
                condition_range=condition_range,
                then_range=body_range,
                else_range=else_range,
                else_location=else_location,
                linked_node_index=next_member,
                final_end_range=final_end,
                explicit_else=control.else_index is not None,
            )
            chain_if_indices.add(node_index)

        root_index = member_indices[0]
        if not _statement_route_to_method(
            root_index, nodes, child_slots, parents, parent_slots,
            source_bytes, source_size, tokens, controls, maps, def_ends,
        ):
            _fail("source-authenticated chain root does not reach a valid MethodBody statement owner")

    # A source marker is authoritative even if the candidate erased/retyped
    # the node.  The exact marker offsets are the non-root branch starts.
    owned_marker_offsets = {
        tokens[branch.token_index].start
        for control in chains
        for branch in control.branches[1:]
    }
    for token_index, token in enumerate(tokens):
        if token.text == b"elsif" and not token.member and token.start not in owned_marker_offsets:
            _fail("bare source elsif marker is not part of a matched chain")
    _validate_source_if_if_edges(nodes, child_slots, spans, controls, tokens, maps)

    # Any child-two edge claiming an elsif node must be one of the exact links
    # just authenticated above; this catches unrelated-parent borrowing.
    for parent_index, children in enumerate(child_slots):
        if nodes[parent_index].get("kind") != "If" or len(children) != 3:
            continue
        child_index = children[2]
        if spans[child_index][0] in owned_marker_offsets:
            expected = facts.get(parent_index)
            if expected is None or expected.linked_node_index != child_index:
                _fail("candidate child-two edge borrows an authored elsif member from another parent")

    return IfChainWirePlan(facts)


_PROJECTOR_NODE_FIELDS = frozenset({
    "ref", "kind", "span", "name", "value", "call_form", "name_span",
    "path_is_absolute", "is_struct", "is_abstract", "visibility", "end_span",
    "integer_literal", "header_span", "children", "block_parameters",
})
_PROJECTOR_REQUIRED_FIELDS = frozenset({
    "ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children",
})


def _projector_range(
    value: Any, source_bytes: bytes, label: str, *, empty: bool = True,
) -> dict[str, Any]:
    """Validate an emitted [start, end] range before making its row-local form."""
    if (
        type(value) is not list or len(value) != 2
        or type(value[0]) is not int or type(value[1]) is not int
    ):
        _fail(f"{label} is not an exact projector byte-range array")
    start, end = value
    if (
        start < 0 or end < start or end > len(source_bytes)
        or (not empty and start == end)
    ):
        _fail(f"{label} is outside its permitted source byte range")
    normalized = {"revision_ref": "r0", "start_byte": start, "end_byte": end}
    _span(normalized, len(source_bytes), label, empty=empty)
    return normalized


def _projector_node_row(raw: dict[str, Any], source_bytes: bytes, label: str) -> dict[str, Any]:
    """Adapt one nested source-span node without weakening strict wire rows."""
    if not _PROJECTOR_REQUIRED_FIELDS <= raw.keys() or not raw.keys() <= _PROJECTOR_NODE_FIELDS:
        _fail(f"{label} does not have the exact nested projector node fields")
    if type(raw["ref"]) is not int or raw["ref"] < 0:
        _fail(f"{label}.ref is not a nonnegative candidate identity")
    kind = raw["kind"]
    if type(kind) is not str:
        _fail(f"{label}.kind is not a string")
    if any(type(raw[field]) is not bool for field in ("path_is_absolute", "is_struct", "is_abstract")):
        _fail(f"{label} has a non-boolean explicit node flag")
    children = raw["children"]
    if type(children) is not list:
        _fail(f"{label}.children is not an ordered array")

    row: dict[str, Any] = {
        "ref": raw["ref"],
        "kind": kind,
        "span": _projector_range(
            raw["span"], source_bytes, f"{label}.span", empty=kind == "Nop",
        ),
        "name": raw.get("name"),
        "value": raw.get("value"),
        "call_form": raw.get("call_form"),
        "path_is_absolute": raw["path_is_absolute"],
        "is_struct": raw["is_struct"],
        "is_abstract": raw["is_abstract"],
        "visibility": raw.get("visibility"),
        "integer_literal": raw.get("integer_literal"),
        # These nested references stay as authored objects.  Their separately
        # derived slot table is the only topology consumed by the validator.
        "children": children,
    }
    for field in ("name", "value", "call_form", "visibility"):
        value = row[field]
        if value is not None and type(value) is not str:
            _fail(f"{label}.{field} is neither null nor a string")
    if "name_span" in raw:
        row["name_span"] = (
            None if raw["name_span"] is None else
            _projector_range(raw["name_span"], source_bytes, f"{label}.name_span")
        )
    else:
        row["name_span"] = None
    if "end_span" in raw:
        row["end_span"] = (
            None if raw["end_span"] is None else
            _projector_range(raw["end_span"], source_bytes, f"{label}.end_span")
        )
    else:
        row["end_span"] = None
    if "header_span" in raw:
        row["header_span"] = (
            None if raw["header_span"] is None else
            _projector_range(raw["header_span"], source_bytes, f"{label}.header_span")
        )
    else:
        row["header_span"] = None
    parameters = raw.get("block_parameters", [])
    if type(parameters) is not list:
        _fail(f"{label}.block_parameters is not an ordered array")
    normalized_parameters: list[dict[str, Any]] = []
    for index, parameter in enumerate(parameters):
        if (
            type(parameter) is not dict
            or parameter.keys() != {"name", "name_span"}
            or type(parameter["name"]) is not str
        ):
            _fail(f"{label}.block_parameters[{index}] has an invalid exact shape")
        normalized_parameters.append({
            "name": parameter["name"],
            "name_span": _projector_range(
                parameter["name_span"], source_bytes,
                f"{label}.block_parameters[{index}].name_span",
            ),
        })
    row["block_parameters"] = normalized_parameters
    return row


def validate_elsif_chain_tree(source_bytes: bytes, root: dict[str, Any]) -> IfChainWirePlan:
    """Validate a nested projector tree and return facts tied to node identity."""
    if type(source_bytes) is not bytes:
        _fail("projector If-chain validation requires exact source bytes")
    candidate_nodes: list[dict[str, Any]] = []
    rows: list[dict[str, Any]] = []
    child_slots: list[list[int]] = []
    spans: list[tuple[int, int]] = []
    object_slots: dict[int, int] = {}
    candidate_refs: set[int] = set()
    pending: list[tuple[dict[str, Any], int | None]] = [(root, None)]
    # Iterative pre-order flattening keeps this guard independent of host
    # recursion limits and rejects reused object identities.
    while pending:
        raw, parent = pending.pop()
        if type(raw) is not dict or id(raw) in object_slots:
            _fail("projector If-chain root is not an unshared object tree")
        index = len(rows)
        object_slots[id(raw)] = index
        if not _PROJECTOR_REQUIRED_FIELDS <= raw.keys() or not raw.keys() <= _PROJECTOR_NODE_FIELDS:
            _fail("projector If-chain node does not have the exact nested node fields")
        if type(raw["ref"]) is not int or raw["ref"] < 0:
            _fail(f"projector node {index}.ref is not a nonnegative candidate identity")
        if raw["ref"] in candidate_refs:
            _fail("projector If-chain tree repeats a candidate identity")
        candidate_refs.add(raw["ref"])
        row = _projector_node_row(raw, source_bytes, f"projector node {index}")
        children = raw["children"]
        candidate_nodes.append(raw)
        rows.append(row)
        child_slots.append([])
        spans.append(_span(row["span"], len(source_bytes), f"projector node {index} span", empty=raw["kind"] == "Nop"))
        if parent is not None:
            child_slots[parent].append(index)
        for child in reversed(children):
            pending.append((child, index))
    plan = validate_elsif_chain_wire(rows, child_slots, spans, source_bytes)
    return IfChainWirePlan({
        id(candidate_nodes[index]): fact for index, fact in plan.members.items()
    })
