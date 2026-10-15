"""Source-owned wire guard for ordinary Case under visibility methods.

The shared source scanner supplies lexical frames; this module adds the
narrow Case-to-method ownership route for receiver-free methods and the
bounded direct-self signature used by the visibility Case slice. It does not
grant other control or callback ancestry.
"""
from __future__ import annotations

import importlib.util
from dataclasses import dataclass
from pathlib import Path
import sys
from typing import Any


class CaseVisibilityWireError(ValueError):
    """A visibility-wrapped Case is not backed by its exact source owner."""


@dataclass(frozen=True)
class _CaseArmEdge:
    parent_case_index: int
    marker_start: int
    header_end: int
    marker_kind: bytes


def _fail(message: str) -> None:
    raise CaseVisibilityWireError(message)


def _load_source_index():
    module_name = "_adamas_candidate_elsif_chain_validation"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    helper_path = Path(__file__).with_name("elsif_chain_validation.py")
    spec = importlib.util.spec_from_file_location(module_name, helper_path)
    if spec is None or spec.loader is None:
        _fail("the shared bounded source-control index cannot be loaded")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(module_name, None)
        raise
    return module


def _load_loop_transfer_wire():
    module_name = "_adamas_candidate_loop_transfer_wire"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    helper_path = Path(__file__).with_name("loop_transfer_wire.py")
    spec = importlib.util.spec_from_file_location(module_name, helper_path)
    if spec is None or spec.loader is None:
        _fail("the shared nominal-owner source-shell helper cannot be loaded")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(module_name, None)
        raise
    return module


def _load_constant_path_unicode_prefix():
    module_name = "_adamas_case_constant_path_unicode_prefix"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    helper_path = Path(__file__).with_name("constant_path_unicode_prefix.py")
    spec = importlib.util.spec_from_file_location(module_name, helper_path)
    if spec is None or spec.loader is None:
        _fail("the pinned Crystal Unicode constant-prefix table cannot be loaded")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(module_name, None)
        raise
    if not callable(getattr(module, "valid_constant_prefix", None)):
        sys.modules.pop(module_name, None)
        _fail("the pinned Crystal Unicode constant-prefix table has no predicate")
    return module


def _neutral_case(node: dict[str, Any]) -> bool:
    return (
        node.get("kind") == "Case"
        and node.get("name") is None
        and node.get("value") is None
        and node.get("call_form") is None
        and node.get("name_span") is None
        and node.get("path_is_absolute") is False
        and node.get("is_struct") is False
        and node.get("is_abstract") is False
        and node.get("visibility") is None
        and node.get("integer_literal") is None
        and node.get("header_span") is None
        and node.get("block_parameters") == []
    )


def _parent_tables(index: Any, child_slots: list[list[int]]) -> tuple[list[int], list[int]]:
    try:
        return index._parent_tables(child_slots)
    except (ValueError, TypeError, IndexError) as error:
        raise CaseVisibilityWireError(
            "Case visibility owner walk received non-tree child topology"
        ) from error


def _skip_complete_control_separators(source: bytes, start: int, end: int) -> int | None:
    """Mirror SyntaxSourceLayout's complete, bounded control-separator skip."""
    if start < 0 or start > end or end > len(source):
        return None
    cursor = start
    while cursor < end:
        byte = source[cursor]
        if byte in (0x20, 0x09, 0x0A, ord(";")):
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


def _visibility_prefix(
    opener_index: int,
    tokens: list[Any],
    source: bytes,
) -> tuple[int, str] | None:
    if opener_index <= 0:
        return None
    index = tokens[opener_index - 1]
    if index.member or index.text not in {b"private", b"protected"}:
        return None
    opener = tokens[opener_index]
    if not all(byte in b" \t" for byte in source[index.end:opener.start]):
        return None
    return opener_index - 1, "Private" if index.text == b"private" else "Protected"


def _nearest_def(case_opener: int, defs: list[Any]) -> Any | None:
    containing = [
        frame for frame in defs
        if frame.end_index is not None
        and frame.opener_index < case_opener < frame.end_index
    ]
    return max(containing, key=lambda frame: frame.opener_index) if containing else None


def _source_nominal_frames_for_def(def_opener: int, frames: list[Any]) -> list[Any] | None:
    containing = [
        frame for frame in frames
        if frame.end_index is not None
        and frame.opener_index < def_opener < frame.end_index
    ]
    containing.sort(key=lambda frame: frame.opener_index, reverse=True)
    if not containing or any(frame.kind not in {b"class", b"module", b"struct"} for frame in containing):
        return None
    return containing


def _skip_horizontal_only(source: bytes, start: int, end: int) -> int | None:
    if start < 0 or start > end or end > len(source):
        return None
    cursor = start
    while cursor < end and source[cursor] in (0x20, 0x09):
        cursor += 1
    return cursor


def _valid_constant_segment_spelling(name: Any) -> bytes | None:
    """Mirror SyntaxSourceLayout's Unicode constant-segment spelling rule."""
    if type(name) is not str or not name:
        return None
    first = name[0]
    if not _load_constant_path_unicode_prefix().valid_constant_prefix(ord(first)):
        return None
    for character in name[1:]:
        codepoint = ord(character)
        if not (
            0x41 <= codepoint <= 0x5A
            or 0x61 <= codepoint <= 0x7A
            or codepoint == 0x5F
            or codepoint > 0x9F
            or 0x30 <= codepoint <= 0x39
        ):
            return None
    try:
        return name.encode("utf-8", "strict")
    except UnicodeEncodeError:
        return None


def _valid_case_owner_path_source_layout(
    owner_index: int,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    source: bytes,
    source_size: int,
    tokens: list[Any],
    index: Any,
) -> bool:
    """Bind the nominal owner's complete Path geometry to authored bytes.

    This stays on the Case-visibility route. It mirrors the existing Crystal
    constant-Path source layout instead of widening generic Path validation.
    """
    owner_children = child_slots[owner_index]
    if not owner_children:
        return False
    path_index = owner_children[0]
    path = nodes[path_index]
    if path.get("kind") != "Path" or type(path.get("path_is_absolute")) is not bool:
        return False
    segments = child_slots[path_index]
    if not segments:
        return False
    try:
        path_start, path_end = index._span(path.get("span"), source_size, "nominal owner Path span")
    except (ValueError, TypeError, KeyError):
        return False

    absolute = path.get("path_is_absolute") is True
    first_start = nodes[segments[0]].get("span", {}).get("start_byte")
    if type(first_start) is not int:
        return False
    cursor = path_start
    if absolute:
        if source[cursor:cursor + 2] != b"::":
            return False
        cursor += 2
        if _skip_horizontal_only(source, cursor, first_start) != first_start:
            return False
        cursor = first_start
    elif cursor != first_start:
        return False

    token_by_start = {token.start: token for token in tokens}
    for position, segment_index in enumerate(segments):
        segment = nodes[segment_index]
        if segment.get("kind") != "PathSegment" or child_slots[segment_index]:
            return False
        try:
            segment_start, segment_end = index._span(
                segment.get("span"), source_size, "nominal owner PathSegment span",
            )
        except (ValueError, TypeError, KeyError):
            return False
        spelling = _valid_constant_segment_spelling(segment.get("name"))
        if (
            spelling is None
            or segment_start != cursor
            or segment_end - segment_start != len(spelling)
            or source[segment_start:segment_end] != spelling
        ):
            return False
        token = token_by_start.get(segment_start)
        if token is None or token.end != segment_end or token.text != spelling:
            return False
        cursor = segment_end
        if position + 1 < len(segments):
            if source[cursor:cursor + 2] != b"::":
                return False
            cursor += 2
            next_start = nodes[segments[position + 1]].get("span", {}).get("start_byte")
            if type(next_start) is not int or _skip_horizontal_only(source, cursor, next_start) != next_start:
                return False
            cursor = next_start
    return cursor == path_end


def _owner_opener_matches_source_frame(
    owner: dict[str, Any],
    owner_start: int,
    frame: Any,
    tokens: list[Any],
    source: bytes,
) -> bool:
    opener_index = frame.opener_index
    if type(opener_index) is not int or not 0 <= opener_index < len(tokens):
        return False
    opener = tokens[opener_index]
    if opener.member or opener.text != frame.kind:
        return False
    if owner.get("kind") == "ClassDef" and owner.get("is_abstract") is True:
        if frame.kind != b"class" or owner_start >= opener.start:
            return False
        loop_wire = _load_loop_transfer_wire()
        if not loop_wire._keyword_matches_at(source, owner_start, b"abstract"):
            return False
        prefix_end = owner_start + len(b"abstract")
        return loop_wire._skip_complete_syntax_trivia(source, prefix_end, opener.start) == opener.start
    return owner_start == opener.start


def _candidate_owner_matches_source_frame(
    owner_index: int,
    frame: Any,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    source: bytes,
    source_size: int,
    tokens: list[Any],
    index: Any,
) -> bool:
    if frame.end_index is None or not 0 <= frame.end_index < len(tokens):
        return False
    owner = nodes[owner_index]
    if frame.kind == b"module":
        if owner.get("kind") != "ModuleDef" or owner.get("is_struct") or owner.get("is_abstract"):
            return False
    elif frame.kind == b"struct":
        if owner.get("kind") != "ClassDef" or owner.get("is_struct") is not True:
            return False
    elif frame.kind == b"class":
        if owner.get("kind") != "ClassDef" or owner.get("is_struct") is not False:
            return False
    else:
        return False
    closing = tokens[frame.end_index]
    try:
        owner_span = index._span(owner.get("span"), source_size, "nominal owner span")
        owner_end_span = index._span(owner.get("end_span"), source_size, "nominal owner end_span")
    except (ValueError, TypeError, KeyError):
        return False
    if owner_span[1] != closing.end or owner_end_span != (closing.start, closing.end):
        return False
    try:
        shell = _load_loop_transfer_wire()._valid_nominal_owner_source_shell(
            owner_index, nodes, child_slots, source,
        )
    except (ValueError, TypeError, KeyError, IndexError):
        return False
    if not shell:
        return False
    if not _owner_opener_matches_source_frame(owner, owner_span[0], frame, tokens, source):
        return False
    return _valid_case_owner_path_source_layout(
        owner_index, nodes, child_slots, source, source_size, tokens, index,
    )


def _candidate_nominal_ancestry_matches_source(
    owner_index: int,
    def_opener: int,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    parents: list[int],
    source: bytes,
    source_size: int,
    tokens: list[Any],
    frames: list[Any],
    index: Any,
) -> bool:
    source_owners = _source_nominal_frames_for_def(def_opener, frames)
    if source_owners is None:
        return False

    candidate_owners: list[int] = []
    current_owner = owner_index
    while current_owner >= 0:
        candidate_owners.append(current_owner)
        parent = parents[current_owner]
        if parent < 0 or nodes[parent].get("kind") != "NominalBody":
            break
        if current_owner not in child_slots[parent]:
            return False
        current_owner = parents[parent]
        if current_owner < 0:
            return False
    if len(candidate_owners) != len(source_owners):
        return False
    return all(
        _candidate_owner_matches_source_frame(
            candidate_owner, source_frame, nodes, child_slots, source,
            source_size, tokens, index,
        )
        for candidate_owner, source_frame in zip(candidate_owners, source_owners, strict=True)
    )


def _visibility_member_prefix_is_complete(
    wrapper_index: int,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    parents: list[int],
    source: bytes,
    source_size: int,
    index: Any,
) -> bool:
    nominal_body = parents[wrapper_index]
    if nominal_body < 0 or nodes[nominal_body].get("kind") != "NominalBody":
        return False
    owner_index = parents[nominal_body]
    if (
        owner_index < 0
        or nodes[owner_index].get("kind") not in {"ClassDef", "ModuleDef"}
        or not child_slots[owner_index]
        or child_slots[owner_index][-1] != nominal_body
    ):
        return False
    members = child_slots[nominal_body]
    try:
        member_position = members.index(wrapper_index)
        member_span = index._span(nodes[wrapper_index].get("span"), source_size, "visibility member span")
        if member_position > 0:
            previous = members[member_position - 1]
            prefix_start = index._span(nodes[previous].get("span"), source_size, "previous nominal member span")[1]
        else:
            if len(child_slots[owner_index]) < 2:
                return False
            header = child_slots[owner_index][-2]
            prefix_start = index._span(nodes[header].get("span"), source_size, "nominal header span")[1]
    except (ValueError, TypeError, KeyError, IndexError):
        return False
    member_start = member_span[0]
    return (
        prefix_start <= member_start
        and _skip_complete_control_separators(source, prefix_start, member_start) == member_start
    )


def _candidate_method_for_def(
    opener_index: int,
    nodes: list[dict[str, Any]],
    spans: list[tuple[int, int]],
    source_size: int,
    tokens: list[Any],
    def_ends: dict[int, int],
    maps: Any,
    index: Any,
) -> int:
    matches: list[int] = []
    for node_index, node in enumerate(nodes):
        if node.get("kind") != "MethodDef":
            continue
        try:
            if index._source_def_is_authentic(node, source_size, tokens, def_ends, maps):
                method_span = index._span(node.get("span"), source_size, "MethodDef span")
                source_opener = maps.def_opener_by_method_start.get(method_span[0])
                if source_opener == opener_index and spans[node_index] == method_span:
                    matches.append(node_index)
        except (ValueError, TypeError, KeyError):
            continue
    if len(matches) != 1:
        _fail("source visibility method has no unique source-authenticated candidate MethodDef")
    return matches[0]


def _method_route_body_shape(
    method_index: int,
    body_index: int,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
) -> bool:
    children = child_slots[method_index]
    if not children or children[-1] != body_index:
        return False
    if len(children) == 2 and nodes[children[0]].get("kind") == "MethodSignature":
        return True
    return (
        len(children) == 3
        and nodes[children[0]].get("kind") == "MethodSelfReceiver"
        and not child_slots[children[0]]
        and nodes[children[1]].get("kind") == "MethodSignature"
    )


def _case_route_to_visibility_method(
    case_index: int,
    expected_method_index: int,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    parents: list[int],
    parent_slots: list[int],
    source_size: int,
    index: Any,
) -> list[_CaseArmEdge] | None:
    """Return the candidate Case-arm ancestry, immediate parent first.

    Returning the edges lets the caller reconcile each candidate arm marker
    with the corresponding direct source marker.  Merely reaching the method
    body is insufficient: an authored If/loop/Block could otherwise be erased
    while the flattened Case still lands in an admitted statement slot.
    """
    current = case_index
    steps = 0
    edges: list[_CaseArmEdge] = []
    while steps <= len(nodes):
        parent = parents[current]
        if parent < 0:
            return None
        kind = nodes[parent].get("kind")
        slot = parent_slots[current]
        if kind == "WhenBody":
            arm = parents[parent]
            if not (
                slot >= 0
                and slot < len(child_slots[parent])
                and child_slots[parent][slot] == current
                and arm >= 0
                and nodes[arm].get("kind") == "WhenArm"
                and parent_slots[parent] == 1
                and len(child_slots[arm]) == 2
                and nodes[child_slots[arm][0]].get("kind") == "WhenHeader"
            ):
                return None
            owner_case = parents[arm]
            if not (
                owner_case >= 0
                and nodes[owner_case].get("kind") == "Case"
                and parent_slots[arm] > 0
                and child_slots[owner_case][parent_slots[arm]] == arm
            ):
                return None
            header = child_slots[arm][0]
            try:
                header_start, header_end = index._span(
                    nodes[header].get("span"), source_size, "WhenHeader span",
                )
            except index.IfChainWireError:
                return None
            edges.append(_CaseArmEdge(owner_case, header_start, header_end, b"when"))
            current = owner_case
            steps += 1
            continue
        if kind == "ElseArm":
            owner_case = parents[parent]
            if not (
                slot >= 0
                and slot < len(child_slots[parent])
                and child_slots[parent][slot] == current
                and owner_case >= 0
                and nodes[owner_case].get("kind") == "Case"
                and parent_slots[parent] == len(child_slots[owner_case]) - 1
                and parent_slots[parent] > 0
            ):
                return None
            try:
                marker_start, marker_end = index._span(
                    nodes[parent].get("name_span"), source_size, "ElseArm marker span",
                )
            except index.IfChainWireError:
                return None
            edges.append(_CaseArmEdge(owner_case, marker_start, marker_end, b"else"))
            current = owner_case
            steps += 1
            continue
        if kind == "Expressions":
            body = parents[parent]
            if not (
                slot >= 0
                and body >= 0
                and nodes[body].get("kind") == "MethodBody"
                and len(child_slots[body]) == 1
                and child_slots[body][0] == parent
            ):
                return None
            method = parents[body]
            if not (
                method == expected_method_index
                and nodes[method].get("kind") == "MethodDef"
                and _method_route_body_shape(method, body, nodes, child_slots)
            ):
                return None
            wrapper = parents[method]
            if not (
                wrapper >= 0
                and nodes[wrapper].get("kind") == "VisibilityModifier"
                and len(child_slots[wrapper]) == 1
                and child_slots[wrapper][0] == method
            ):
                return None
            return edges
        if kind == "MethodBody":
            if not (slot == 0 and child_slots[parent] == [current]):
                return None
            method = parents[parent]
            if not (
                method == expected_method_index
                and nodes[method].get("kind") == "MethodDef"
                and _method_route_body_shape(method, parent, nodes, child_slots)
            ):
                return None
            wrapper = parents[method]
            if not (
                wrapper >= 0
                and nodes[wrapper].get("kind") == "VisibilityModifier"
                and len(child_slots[wrapper]) == 1
                and child_slots[wrapper][0] == method
            ):
                return None
            return edges
        # If/Unless/While/Block/subject and all other corridors are excluded.
        return None
    return None


def _delimiter_safe_case_openers(tokens: list[Any]) -> set[int]:
    """Return Case token indexes outside all grouping/block delimiters.

    The shared token scanner has already skipped complete literals/comments.
    This small pass only balances its existing delimiter tokens; it does not
    lex source again.  A Case nested in a call/group/hash/brace block is not
    part of this receiver-free statement capability.
    """
    closing_for = {b"(": b")", b"[": b"]", b"{": b"}"}
    stack: list[tuple[bytes, int]] = []
    safe: set[int] = set()
    for token_index, token in enumerate(tokens):
        if token.text == b"case" and not stack:
            safe.add(token_index)
        if token.text in closing_for:
            stack.append((closing_for[token.text], token_index))
        elif token.text in {b")", b"]", b"}"}:
            if not stack or stack[-1][0] != token.text:
                _fail("Case source contains an unbalanced grouping delimiter")
            stack.pop()
    if stack:
        _fail("Case source contains an unmatched grouping delimiter")
    return safe


def _nearest_source_frame(token_index: int, frames: list[Any]) -> Any | None:
    containing = [
        frame for frame in frames
        if frame.end_index is not None
        and frame.opener_index < token_index < frame.end_index
    ]
    return max(containing, key=lambda frame: frame.opener_index) if containing else None


def _direct_case_arm_markers(
    frame: Any,
    tokens: list[Any],
    frames: list[Any],
) -> list[int]:
    markers: list[int] = []
    if frame.end_index is None:
        return markers
    for token_index in range(frame.opener_index + 1, frame.end_index):
        token = tokens[token_index]
        if token.member or not token.line_before or token.text not in {b"when", b"else"}:
            continue
        if _nearest_source_frame(token_index, frames) is frame:
            markers.append(token_index)
    return markers


def _contains_line_break(source: bytes, start: int, end: int) -> bool:
    if start < 0 or start > end or end > len(source):
        return False
    segment = source[start:end]
    return b"\n" in segment or b"\r" in segment


def _horizontal_only(source: bytes, start: int, end: int) -> bool:
    return (
        0 <= start <= end <= len(source)
        and all(byte in b" \t" for byte in source[start:end])
    )


def _complete_multiline_separator(source: bytes, start: int, end: int) -> bool:
    if not (0 <= start <= end <= len(source)) or b"\n" not in source[start:end]:
        return False
    loop_wire = _load_loop_transfer_wire()
    return loop_wire._skip_complete_syntax_trivia(source, start, end) == end


def _candidate_case_arms_match_source(
    case_index: int,
    frame: Any,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    spans: list[tuple[int, int]],
    source: bytes,
    source_size: int,
    tokens: list[Any],
    frames: list[Any],
    index: Any,
) -> bool:
    """Bind direct arms and inline body cardinality to this exact source Case."""
    if frame.end_index is None:
        return False
    case_children = child_slots[case_index]
    if len(case_children) < 2:
        return False
    arms = case_children[1:]
    markers = _direct_case_arm_markers(frame, tokens, frames)
    if len(arms) != len(markers):
        return False
    case_end = tokens[frame.end_index].start
    for position, (arm_index, marker_index) in enumerate(zip(arms, markers, strict=True)):
        arm = nodes[arm_index]
        marker = tokens[marker_index]
        next_marker = markers[position + 1] if position + 1 < len(markers) else frame.end_index
        if next_marker is None:
            return False
        arm_boundary = tokens[next_marker].start
        if marker.text == b"when":
            arm_children = child_slots[arm_index]
            if (
                arm.get("kind") != "WhenArm"
                or len(arm_children) != 2
                or nodes[arm_children[0]].get("kind") != "WhenHeader"
                or nodes[arm_children[1]].get("kind") != "WhenBody"
            ):
                return False
            header_index, body_index = arm_children
            try:
                header_start, header_end = index._span(
                    nodes[header_index].get("span"), source_size, "WhenHeader span",
                )
            except index.IfChainWireError:
                return False
            body_children = child_slots[body_index]
            body_spans = [spans[child] for child in body_children]
            if (
                not body_children
                or header_start != marker.start
                or header_end <= header_start
                or any(start >= end or start < header_end or end >= arm_boundary for start, end in body_spans)
                or any(body_spans[pos - 1][1] > body_spans[pos][0] for pos in range(1, len(body_spans)))
                or spans[body_index] != (body_spans[0][0], body_spans[-1][1])
                or spans[arm_index] != (header_start, body_spans[-1][1])
            ):
                return False
            if any(
                not _complete_multiline_separator(source, body_spans[pos - 1][1], body_spans[pos][0])
                for pos in range(1, len(body_spans))
            ) or not _complete_multiline_separator(source, body_spans[-1][1], arm_boundary):
                return False
            body_start = body_spans[0][0]
            if not (header_end < body_start < case_end):
                return False
            then_tokens = [
                token for token in tokens
                if token.text == b"then" and not token.member
                and header_end <= token.start < token.end <= body_start
            ]
            if len(then_tokens) > 1:
                return False
            if then_tokens:
                then = then_tokens[0]
                if not (
                    _horizontal_only(source, header_end, then.start)
                    and _horizontal_only(source, then.end, body_start)
                    and len(body_children) == 1
                ):
                    return False
            elif not _complete_multiline_separator(source, header_end, body_start):
                # A multiline body must be separated by complete source
                # trivia, including a physical LF/CRLF, not arbitrary bytes.
                return False
        elif marker.text == b"else":
            if arm.get("kind") != "ElseArm":
                return False
            try:
                marker_start, marker_end = index._span(
                    arm.get("name_span"), source_size, "ElseArm marker span",
                )
            except index.IfChainWireError:
                return False
            body_children = child_slots[arm_index]
            body_spans = [spans[child] for child in body_children]
            if (
                (marker_start, marker_end) != (marker.start, marker.end)
                or not body_children
                or any(start >= end or start < marker.end or end >= arm_boundary for start, end in body_spans)
                or any(body_spans[pos - 1][1] > body_spans[pos][0] for pos in range(1, len(body_spans)))
                or spans[arm_index] != (marker.start, body_spans[-1][1])
            ):
                return False
            if any(
                not _complete_multiline_separator(source, body_spans[pos - 1][1], body_spans[pos][0])
                for pos in range(1, len(body_spans))
            ) or not _complete_multiline_separator(source, body_spans[-1][1], arm_boundary):
                return False
            body_start = body_spans[0][0]
            if not (marker.end < body_start < case_end):
                return False
            if _horizontal_only(source, marker.end, body_start):
                if len(body_children) != 1:
                    return False
            elif not _complete_multiline_separator(source, marker.end, body_start):
                return False
        else:
            return False
    return True


def _candidate_case_frame(
    case_index: int,
    nodes: list[dict[str, Any]],
    source_size: int,
    tokens: list[Any],
    maps: Any,
    index: Any,
) -> Any | None:
    node = nodes[case_index]
    frame = index._matched_frame(node, b"case", source_size, tokens, maps)
    return frame


def _candidate_arm_edges_match_source(
    edges: list[_CaseArmEdge],
    definition: Any,
    target_frame: Any,
    nodes: list[dict[str, Any]],
    source: bytes,
    source_size: int,
    tokens: list[Any],
    frames: list[Any],
    maps: Any,
    index: Any,
    safe_case_openers: set[int],
) -> bool:
    """Reconcile candidate Case ancestors and arm markers with source order."""
    source_ancestors = [
        frame for frame in frames
        if frame.end_index is not None
        and definition.opener_index < frame.opener_index < target_frame.opener_index < frame.end_index
    ]
    if any(frame.kind != b"case" for frame in source_ancestors):
        return False
    source_ancestors.sort(key=lambda frame: frame.opener_index)

    # A candidate route contains the candidate parent Cases from inner to
    # outer.  Reverse once to compare with the lexical source ancestry.
    ordered_edges = list(reversed(edges))
    if len(ordered_edges) != len(source_ancestors):
        return False
    if target_frame.opener_index not in safe_case_openers:
        return False

    frame_by_candidate_case: list[Any] = []
    for edge in ordered_edges:
        parent_frame = _candidate_case_frame(
            edge.parent_case_index, nodes, source_size, tokens, maps, index,
        )
        if parent_frame is None or parent_frame.opener_index not in safe_case_openers:
            return False
        frame_by_candidate_case.append(parent_frame)
    frame_by_candidate_case.append(target_frame)

    if len(frame_by_candidate_case) != len(source_ancestors) + 1:
        return False
    if any(
        actual is not expected
        for actual, expected in zip(frame_by_candidate_case[:-1], source_ancestors, strict=True)
    ):
        return False
    if frame_by_candidate_case[-1] is not target_frame:
        return False

    adjacent_child_frames = frame_by_candidate_case[1:]
    if not (
        len(ordered_edges)
        == len(source_ancestors)
        == len(adjacent_child_frames)
    ):
        return False

    for edge, parent_frame, child_frame in zip(
        ordered_edges, source_ancestors, adjacent_child_frames, strict=True,
    ):
        if edge.parent_case_index < 0 or edge.marker_kind not in {b"when", b"else"}:
            return False
        markers = _direct_case_arm_markers(parent_frame, tokens, frames)
        marker_matches = [
            token_index for token_index in markers
            if tokens[token_index].start == edge.marker_start
            and tokens[token_index].text == edge.marker_kind
        ]
        if len(marker_matches) != 1:
            return False
        marker_index = marker_matches[0]
        marker_position = markers.index(marker_index)
        if marker_position + 1 < len(markers):
            upper_index = markers[marker_position + 1]
        else:
            upper_index = parent_frame.end_index
        if upper_index is None:
            return False
        child_start = tokens[child_frame.opener_index].start
        upper_start = tokens[upper_index].start
        marker = tokens[marker_index]
        if not (marker_index < child_frame.opener_index < upper_index):
            return False
        if child_start >= upper_start:
            return False
        if edge.marker_kind == b"when":
            if not (marker.start < edge.header_end <= child_start and edge.header_end < upper_start):
                return False
            if not _contains_line_break(source, edge.header_end, child_start):
                return False
        else:
            if edge.header_end != marker.end or not _contains_line_break(source, marker.end, child_start):
                return False
    return True


def _method_owner_is_authenticated(
    method_index: int,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    parents: list[int],
    parent_slots: list[int],
    source: bytes,
    source_size: int,
    tokens: list[Any],
    maps: Any,
    def_ends: dict[int, int],
    frames: list[Any],
    index: Any,
    expected_visibility: str,
    definition_opener: int,
) -> bool:
    method_children = child_slots[method_index]
    direct_self = (
        len(method_children) == 3
        and nodes[method_children[0]].get("kind") == "MethodSelfReceiver"
        and not child_slots[method_children[0]]
        and nodes[method_children[1]].get("kind") == "MethodSignature"
    )
    receiver_free = (
        len(method_children) == 2
        and nodes[method_children[0]].get("kind") == "MethodSignature"
    )
    if not (direct_self or receiver_free) or nodes[method_children[-1]].get("kind") != "MethodBody":
        return False
    method_body = method_children[-1]
    if (
        len(child_slots[method_body]) != 1
        or nodes[child_slots[method_body][0]].get("kind") not in {"Expressions", "Case"}
    ):
        return False
    wrapper = parents[method_index]
    if (
        wrapper < 0
        or nodes[wrapper].get("kind") != "VisibilityModifier"
        or nodes[wrapper].get("visibility") != expected_visibility
        or len(child_slots[wrapper]) != 1
        or child_slots[wrapper][0] != method_index
        or parent_slots[method_index] != 0
    ):
        return False
    nominal_body = parents[wrapper]
    owner_index = parents[nominal_body] if nominal_body >= 0 else -1
    if (
        nominal_body < 0
        or nodes[nominal_body].get("kind") != "NominalBody"
        or owner_index < 0
        or not _visibility_member_prefix_is_complete(
            wrapper, nodes, child_slots, parents,
            source, source_size, index,
        )
        or not _candidate_nominal_ancestry_matches_source(
            owner_index, definition_opener, nodes, child_slots, parents,
            source, source_size, tokens, frames, index,
        )
    ):
        return False
    return index._admitted_method_owner(
        method_index,
        method_body,
        nodes,
        child_slots,
        parents,
        parent_slots,
        source,
        source_size,
        tokens,
        maps,
        def_ends,
        True,
        False,
    )


def validate_case_visibility_wire(
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    spans: list[tuple[int, int]],
    source_bytes: bytes,
) -> None:
    """Authenticate all ordinary Case nodes owned by visibility methods.

    The source-side pass is reverse-complete for private and protected
    definitions in the receiver-free and bounded direct-self owner shapes:
    authored Cases cannot disappear or be retagged.
    The tree-side pass rejects fabricated Cases under a visibility wrapper.
    Only direct method-body and direct Case-arm corridors are admitted.
    """
    if type(source_bytes) is not bytes or not (len(nodes) == len(child_slots) == len(spans)):
        _fail("Case visibility inputs have inconsistent types or lengths")
    has_case_node = any(node.get("kind") == "Case" for node in nodes)
    if not has_case_node and b"case" not in source_bytes:
        return

    index = _load_source_index()
    try:
        tokens = index._scan_tokens(source_bytes, force_index=True)
        controls, def_ends, frames = index._build_source_controls(tokens)
        maps = index._source_maps(tokens, controls, frames, def_ends)
    except ValueError as error:
        raise CaseVisibilityWireError(f"Case source index is incomplete: {error}") from error
    if not tokens:
        if has_case_node:
            _fail("candidate Case has no source-authenticated control token")
        return

    parents, parent_slots = _parent_tables(index, child_slots)
    source_size = len(source_bytes)
    defs = [frame for frame in frames if frame.kind == b"def" and frame.end_index is not None]
    case_frames = [frame for frame in frames if frame.kind == b"case" and frame.end_index is not None]
    visible_defs: list[tuple[Any, str, list[Any]]] = []
    for definition in defs:
        prefix = _visibility_prefix(definition.opener_index, tokens, source_bytes)
        if prefix is None:
            continue
        _prefix_index, visibility = prefix
        owned_cases = [
            frame for frame in case_frames
            if _nearest_def(frame.opener_index, defs) is definition
        ]
        if owned_cases:
            visible_defs.append((definition, visibility, owned_cases))

    safe_case_openers = _delimiter_safe_case_openers(tokens) if visible_defs else set()

    case_nodes_by_start: dict[int, list[int]] = {}
    for node_index, node in enumerate(nodes):
        if node.get("kind") == "Case":
            case_nodes_by_start.setdefault(spans[node_index][0], []).append(node_index)

    authenticated_cases: set[int] = set()
    authenticated_methods: set[int] = set()
    for definition, visibility, owned_cases in visible_defs:
        method_index = _candidate_method_for_def(
            definition.opener_index, nodes, spans, source_size, tokens,
            def_ends, maps, index,
        )
        if not _method_owner_is_authenticated(
            method_index, nodes, child_slots, parents, parent_slots,
            source_bytes, source_size, tokens, maps, def_ends, frames,
            index, visibility, definition.opener_index,
        ):
            _fail("visibility-wrapped Case requires an authenticated nominal method")
        authenticated_methods.add(method_index)

        for frame in owned_cases:
            opener = tokens[frame.opener_index]
            matches = case_nodes_by_start.get(opener.start, [])
            if len(matches) != 1:
                _fail("source-authored visibility Case has no unique candidate Case node")
            case_index = matches[0]
            node = nodes[case_index]
            matched = index._matched_frame(node, b"case", source_size, tokens, maps)
            candidate_edges = _case_route_to_visibility_method(
                case_index, method_index, nodes, child_slots, parents, parent_slots,
                source_size, index,
            )
            if (
                matched is not frame
                or spans[case_index] != index._span(node.get("span"), source_size, "Case span")
                or not _neutral_case(node)
                or not _candidate_case_arms_match_source(
                    case_index, frame, nodes, child_slots, spans, source_bytes,
                    source_size, tokens, frames, index,
                )
                or candidate_edges is None
                or not _candidate_arm_edges_match_source(
                    candidate_edges, definition, frame, nodes, source_bytes,
                    source_size, tokens, frames, maps, index, safe_case_openers,
                )
            ):
                _fail("visibility Case is not on its exact direct method/Case-arm source route")
            # Pattern matching uses line-start in arms and remains outside this
            # ordinary Case capability.
            for token_index in range(frame.opener_index + 1, frame.end_index):
                token = tokens[token_index]
                if token.text == b"in" and token.line_before and not token.member:
                    _fail("pattern-matching Case is outside the visibility Case source profile")
            authenticated_cases.add(case_index)

    # Candidate-side reverse coverage catches a fabricated/reparented Case
    # under a visibility MethodDef even when no source-side Case frame matched.
    for case_index, node in enumerate(nodes):
        if node.get("kind") != "Case":
            continue
        current = case_index
        steps = 0
        while current >= 0 and steps <= len(nodes):
            parent = parents[current]
            if parent < 0:
                break
            if nodes[parent].get("kind") == "MethodDef":
                method_index = parent
                wrapper = parents[method_index]
                if wrapper >= 0 and nodes[wrapper].get("kind") == "VisibilityModifier":
                    if method_index not in authenticated_methods or case_index not in authenticated_cases:
                        _fail("candidate visibility Case has no exact source-authenticated owner occurrence")
                break
            current = parent
            steps += 1
