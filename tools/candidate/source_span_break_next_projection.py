"""Source-authentic ownership grants for the narrow Break/Next projection.

This module is intentionally independent of the candidate parser and v4 wire
validator. It walks the complete raw node tree, authenticates transfer spans
against source bytes, and grants only the measured method, loop, case, and
callback statement routes. Tree indexing and ancestry preflight are iterative;
callback ownership uses bounded mutually recursive helpers.
"""

from __future__ import annotations

from dataclasses import dataclass
import re
from typing import Any


MAX_NODES = 100_000
MAX_TRANSFER_ANCESTRY_NODES = 256
_NODE_KEYS = frozenset({
    "ref", "kind", "span", "name", "value", "call_form", "name_span",
    "path_is_absolute", "is_struct", "is_abstract", "visibility",
    "end_span", "integer_literal", "header_span", "block_parameters",
    "children",
})
_TRANSFER_KEYS = _NODE_KEYS
_ASCII_IDENTIFIER = frozenset(b"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_")
_TRANSFER_CONTINUATION = _ASCII_IDENTIFIER | frozenset(b"?!")
_HORIZONTAL = frozenset((0x20, 0x09))
_DECIMAL_I64 = re.compile(r"([+-]?)(0|[1-9][0-9]*)_i64\Z")
_DECIMAL_I32 = re.compile(r"[+-]?(?:0|[1-9][0-9]*)\Z")
_DECIMAL_U64 = re.compile(r"(?:0|[1-9](?:_?[0-9])*)_u64\Z")
_MAX_UINT64_DECIMAL_DIGITS = 20
_MAX_UINT64_DECIMAL_SPELLING_LENGTH = (
    _MAX_UINT64_DECIMAL_DIGITS
    + (_MAX_UINT64_DECIMAL_DIGITS - 1)
    + len("_u64")
)


class BreakNextProjectionError(ValueError):
    """The raw tree cannot support a source-authentic Break/Next grant."""


@dataclass(frozen=True)
class _Tree:
    source: bytes
    nodes: tuple[dict[str, Any], ...]
    spans: tuple[tuple[int, int], ...]
    children: tuple[tuple[int, ...], ...]
    parents: tuple[int, ...]
    parent_slots: tuple[int, ...]
    index_by_identity: dict[int, int]


class BreakNextProjectionPlan:
    """Identity-bound grants produced only after whole-tree validation."""

    def __init__(self, granted_nodes: list[dict[str, Any]]) -> None:
        self._granted = {id(node): node for node in granted_nodes}

    def allows(self, raw_node: dict[str, Any]) -> bool:
        return self._granted.get(id(raw_node)) is raw_node


def _pair(value: Any, label: str, source_length: int) -> tuple[int, int]:
    if (
        not isinstance(value, list)
        or len(value) != 2
        or any(type(part) is not int for part in value)
    ):
        raise BreakNextProjectionError(f"{label} span is malformed")
    start, end = value
    if not 0 <= start <= end <= source_length:
        raise BreakNextProjectionError(f"{label} span is outside the source")
    return start, end


def _utf8_boundaries(source: bytes) -> set[int]:
    try:
        text = source.decode("utf-8", "strict")
    except UnicodeDecodeError as error:
        raise BreakNextProjectionError("source is not valid UTF-8") from error
    boundaries = {0}
    offset = 0
    for char in text:
        offset += len(char.encode("utf-8"))
        boundaries.add(offset)
    return boundaries


def _index_tree(source: bytes, root: dict[str, Any]) -> _Tree:
    if type(source) is not bytes:
        raise BreakNextProjectionError("source ownership requires exact UTF-8 bytes")
    if type(root) is not dict:
        raise BreakNextProjectionError("candidate root must be one raw node object")
    boundaries = _utf8_boundaries(source)
    nodes: list[dict[str, Any]] = []
    spans: list[tuple[int, int]] = []
    children: list[tuple[int, ...]] = []
    parents: list[int] = []
    parent_slots: list[int] = []
    identity_to_index: dict[int, int] = {}
    refs: set[int] = set()
    pending: list[tuple[dict[str, Any], int, int]] = [(root, -1, -1)]

    while pending:
        raw, parent_index, parent_slot = pending.pop()
        if type(raw) is not dict:
            raise BreakNextProjectionError("candidate children must be raw node objects")
        identity = id(raw)
        if identity in identity_to_index:
            raise BreakNextProjectionError("candidate topology repeats a raw node object")
        if set(raw) - _NODE_KEYS:
            raise BreakNextProjectionError("candidate node contains unmeasured fields")
        if len(nodes) >= MAX_NODES:
            raise BreakNextProjectionError("candidate tree exceeds the bounded node count")
        kind = raw.get("kind")
        ref = raw.get("ref")
        if not isinstance(kind, str) or not kind:
            raise BreakNextProjectionError("candidate node kind is malformed")
        if type(ref) is not int or ref < 0 or ref in refs:
            raise BreakNextProjectionError("candidate raw refs must be unique nonnegative integers")
        refs.add(ref)
        span = _pair(raw.get("span"), f"{kind} node", len(source))
        if span[0] not in boundaries or span[1] not in boundaries:
            raise BreakNextProjectionError(f"{kind} span splits a UTF-8 code point")
        if parent_index >= 0:
            parent_start, parent_end = spans[parent_index]
            if not parent_start <= span[0] <= span[1] <= parent_end:
                raise BreakNextProjectionError("candidate child span escapes its parent span")

        for field in ("name_span", "end_span", "header_span"):
            if field in raw and raw[field] is not None:
                auxiliary = _pair(raw[field], f"{kind} {field}", len(source))
                if not span[0] <= auxiliary[0] <= auxiliary[1] <= span[1]:
                    raise BreakNextProjectionError(f"{kind} {field} escapes its node span")
                if auxiliary[0] not in boundaries or auxiliary[1] not in boundaries:
                    raise BreakNextProjectionError(f"{kind} {field} splits a UTF-8 code point")

        raw_children = raw.get("children")
        if not isinstance(raw_children, list):
            raise BreakNextProjectionError(f"{kind} children must be an ordered list")
        block_parameters = raw.get("block_parameters", [])
        if not isinstance(block_parameters, list):
            raise BreakNextProjectionError(f"{kind} block parameters must be an ordered list")
        for parameter in block_parameters:
            if type(parameter) is not dict:
                raise BreakNextProjectionError(f"{kind} has a malformed block parameter")
            if set(parameter) != {"name", "name_span"} or not isinstance(parameter.get("name"), str):
                raise BreakNextProjectionError(f"{kind} has an unmeasured block parameter shape")
            parameter_span = _pair(parameter.get("name_span"), f"{kind} block parameter", len(source))
            if not span[0] <= parameter_span[0] <= parameter_span[1] <= span[1]:
                raise BreakNextProjectionError(f"{kind} block parameter escapes its node span")

        index = len(nodes)
        identity_to_index[identity] = index
        nodes.append(raw)
        spans.append(span)
        children.append(())
        parents.append(parent_index)
        parent_slots.append(parent_slot)
        # Child indices are assigned as their nodes are visited. Keep an
        # explicit pending parent/slot record and fill the final edge table
        # after the walk, avoiding recursion on hostile-depth input.
        pending.extend((child, index, slot) for slot, child in reversed(list(enumerate(raw_children))))

    # Recover the ordered topology from the recorded parent links. The
    # preorder stack visits each parent's children in order, but grandchildren
    # are interleaved; sorting by the stored slot reconstructs each edge list.
    grouped: list[list[tuple[int, int]]] = [[] for _ in nodes]
    for child_index, parent_index in enumerate(parents):
        if parent_index >= 0:
            grouped[parent_index].append((parent_slots[child_index], child_index))
    for parent_index, edges in enumerate(grouped):
        edges.sort()
        if [slot for slot, _ in edges] != list(range(len(edges))):
            raise BreakNextProjectionError("candidate topology has missing or repeated child slots")
        children[parent_index] = tuple(child_index for _, child_index in edges)

    return _Tree(
        source,
        tuple(nodes),
        tuple(spans),
        tuple(children),
        tuple(parents),
        tuple(parent_slots),
        identity_to_index,
    )


def _keyword_at(source: bytes, start: int, token: bytes) -> bool:
    if start < 0 or start + len(token) > len(source) or source[start : start + len(token)] != token:
        return False
    before = source[start - 1] if start else None
    after_index = start + len(token)
    after = source[after_index] if after_index < len(source) else None
    before_is_identifier = before is not None and (before in _ASCII_IDENTIFIER or before >= 0x80)
    after_is_continuation = after is not None and (after in _TRANSFER_CONTINUATION or after >= 0x80)
    return not before_is_identifier and not after_is_continuation


def _is_empty_transfer_metadata(node: dict[str, Any]) -> bool:
    return (
        set(node) <= _TRANSFER_KEYS
        and all(node.get(key) is None for key in (
            "name", "value", "call_form", "name_span", "visibility", "end_span",
            "integer_literal", "header_span",
        ))
        and node.get("path_is_absolute") is False
        and node.get("is_struct") is False
        and node.get("is_abstract") is False
        and node.get("block_parameters", []) == []
    )


def _number_child_is_supported(source: bytes, node: dict[str, Any], span: tuple[int, int]) -> bool:
    if node.get("kind") != "NumberLiteral" or node.get("children") != []:
        return False
    payload = node.get("integer_literal")
    if type(payload) is not dict or set(payload) != {"kind", "raw_spelling", "value"}:
        return False
    raw_spelling = payload.get("raw_spelling")
    value = payload.get("value")
    try:
        source_spelling = source[span[0] : span[1]].decode("utf-8", "strict")
    except UnicodeDecodeError:
        return False
    if not isinstance(raw_spelling, str) or raw_spelling != source_spelling or type(value) is not int:
        return False
    literal_kind = payload.get("kind")
    if literal_kind == "Decimal" and raw_spelling.endswith("_i64"):
        if len(raw_spelling) > 24 or node.get("value") is None:
            return False
        match = _DECIMAL_I64.fullmatch(raw_spelling)
        if match is None:
            return False
        normalized = f"{match.group(1)}{match.group(2)}"
        return (
            node.get("value") == normalized
            and int(normalized, 10) == value
            and -(2**63) <= value <= 2**63 - 1
        )
    if literal_kind == "Decimal" and not raw_spelling.endswith("_i64"):
        return (
            len(raw_spelling) <= 11
            and _DECIMAL_I32.fullmatch(raw_spelling) is not None
            and node.get("value") == raw_spelling
            and int(raw_spelling, 10) == value
            and -(2**31) <= value < 2**31
        )
    if literal_kind == "DecimalUInt64":
        # UInt64 has at most 20 decimal digits. Allow one separator between
        # adjacent digits and bound the spelling before regex or int parsing.
        if len(raw_spelling) > _MAX_UINT64_DECIMAL_SPELLING_LENGTH:
            return False
        return (
            _DECIMAL_U64.fullmatch(raw_spelling) is not None
            and 0 <= value <= 2**64 - 1
            and node.get("value") == str(value)
            and int(raw_spelling[:-4].replace("_", ""), 10) == value
        )
    return False


def _validate_transfer(tree: _Tree, index: int) -> None:
    node = tree.nodes[index]
    kind = node["kind"]
    token = kind.lower().encode("ascii")
    start, end = tree.spans[index]
    children = tree.children[index]
    if not _is_empty_transfer_metadata(node):
        raise BreakNextProjectionError(f"{kind} carries unexpected metadata")
    if len(children) > 1:
        raise BreakNextProjectionError(f"{kind} must have zero or one optional value")
    keyword_end = start + len(token)
    if tree.source[start:keyword_end] != token:
        raise BreakNextProjectionError(f"{kind} span does not begin with its exact keyword bytes")
    if not _keyword_at(tree.source, start, token):
        raise BreakNextProjectionError(f"{kind} keyword boundary is not source-authentic")
    cursor = keyword_end
    while cursor < len(tree.source) and tree.source[cursor] in _HORIZONTAL:
        cursor += 1
    if cursor < len(tree.source) and tree.source[cursor : cursor + 1] == b"(":
        raise BreakNextProjectionError(f"{kind} parenthesized values are outside the authenticated projection")

    if not children:
        if end != keyword_end:
            raise BreakNextProjectionError(f"zero-value {kind} span extends beyond its keyword")
        return

    child_index = children[0]
    child = tree.nodes[child_index]
    child_start, child_end = tree.spans[child_index]
    if child_start <= keyword_end or child_end != end:
        raise BreakNextProjectionError(f"{kind} optional value does not exactly end its span")
    if any(byte not in _HORIZONTAL for byte in tree.source[keyword_end:child_start]):
        raise BreakNextProjectionError(f"{kind} optional value requires a plain horizontal separator")
    if not _number_child_is_supported(tree.source, child, (child_start, child_end)):
        raise BreakNextProjectionError(f"{kind} optional value is not a supported source-owned NumberLiteral")
    child_source = tree.source[child_start:child_end]
    if child_source[:1] in {b"+", b"-"}:
        digits = 1
        while digits < len(child_source) and child_source[digits] in _HORIZONTAL:
            digits += 1
        if digits > 1 and digits < len(child_source) and 0x30 <= child_source[digits] <= 0x39:
            raise BreakNextProjectionError(f"{kind} optional signed value separates its sign from its digits")


def _span(tree: _Tree, index: int) -> tuple[int, int]:
    return tree.spans[index]


def _end_token(tree: _Tree, index: int, token: bytes = b"end") -> bool:
    node = tree.nodes[index]
    span = node.get("end_span")
    if not isinstance(span, list) or len(span) != 2 or any(type(part) is not int for part in span):
        return False
    start, end = span
    node_start, node_end = tree.spans[index]
    return end == node_end and end - start == len(token) and _keyword_at(tree.source, start, token)


def _complete_trivia(source: bytes, start: int, end: int) -> int | None:
    if not 0 <= start <= end <= len(source):
        return None
    cursor = start
    while cursor < end:
        byte = source[cursor]
        if byte in {0x20, 0x09, 0x0A}:
            cursor += 1
        elif byte == 0x0D:
            if cursor + 1 >= end or source[cursor + 1] != 0x0A:
                return None
            cursor += 2
        elif byte == 0x23:
            cursor += 1
            while cursor < end and source[cursor] != 0x0A:
                cursor += 1
            if cursor == end:
                return None
        else:
            return cursor
    return cursor


def _comma_separator(source: bytes, start: int, end: int) -> bool:
    comma = _complete_trivia(source, start, end)
    return (
        comma is not None
        and comma < end
        and source[comma : comma + 1] == b","
        and _complete_trivia(source, comma + 1, end) == end
    )


def _valid_nominal_shell(tree: _Tree, owner_index: int) -> bool:
    owner = tree.nodes[owner_index]
    owner_start, owner_end = _span(tree, owner_index)
    owner_children = tree.children[owner_index]
    if not owner_children or tree.nodes[owner_children[0]]["kind"] != "Path":
        return False
    path_index = owner_children[0]
    path_start, path_end = _span(tree, path_index)
    if path_start >= path_end or path_end > owner_end:
        return False

    if owner["kind"] == "ModuleDef":
        keyword_start = owner_start
        token = b"module"
        if owner.get("is_struct") is not False or owner.get("is_abstract") is not False:
            return False
    elif owner["kind"] == "ClassDef":
        is_struct = owner.get("is_struct") is True
        is_abstract = owner.get("is_abstract") is True
        if is_struct and is_abstract:
            return False
        if is_struct:
            keyword_start, token = owner_start, b"struct"
        elif is_abstract:
            if not _keyword_at(tree.source, owner_start, b"abstract"):
                return False
            keyword_start = _complete_trivia(tree.source, owner_start + len(b"abstract"), path_start)
            if keyword_start is None:
                return False
            token = b"class"
        else:
            keyword_start, token = owner_start, b"class"
    else:
        return False

    token_end = keyword_start + len(token)
    return (
        _keyword_at(tree.source, keyword_start, token)
        and token_end <= path_start
        and _complete_trivia(tree.source, token_end, path_start) == path_start
        and _end_token(tree, owner_index)
    )


def _valid_method_shell(tree: _Tree, method_index: int, receiver_index: int | None) -> bool:
    method = tree.nodes[method_index]
    start, end = _span(tree, method_index)
    name = method.get("name")
    name_span = method.get("name_span")
    end_span = method.get("end_span")
    if (
        start >= end
        or not isinstance(name, str)
        or not isinstance(name_span, list)
        or len(name_span) != 2
        or any(type(part) is not int for part in name_span)
        or not isinstance(end_span, list)
        or len(end_span) != 2
        or any(type(part) is not int for part in end_span)
        or not _keyword_at(tree.source, start, b"def")
        or end_span[1] != end
        or end_span[1] - end_span[0] != 3
        or not _keyword_at(tree.source, end_span[0], b"end")
    ):
        return False
    name_start, name_end = name_span
    try:
        name_bytes = name.encode("utf-8", "strict")
    except UnicodeEncodeError:
        return False
    if (
        name_start < start
        or name_end <= name_start
        or name_end > end_span[0]
        or tree.source[name_start:name_end] != name_bytes
    ):
        return False

    def skip_horizontal(cursor: int, limit: int) -> int:
        while cursor < limit and tree.source[cursor] in _HORIZONTAL:
            cursor += 1
        return cursor

    after_def = start + 3
    if receiver_index is None:
        return name_start > after_def and skip_horizontal(after_def, name_start) == name_start

    receiver = tree.nodes[receiver_index]
    receiver_start, receiver_end = _span(tree, receiver_index)
    if (
        receiver.get("kind") != "MethodSelfReceiver"
        or receiver.get("value") != "self"
        or tree.source[receiver_start:receiver_end] != b"self"
        or receiver_start <= after_def
        or skip_horizontal(after_def, receiver_start) != receiver_start
        or receiver_end >= name_start
    ):
        return False
    dot = skip_horizontal(receiver_end, name_start)
    return dot < name_start and tree.source[dot : dot + 1] == b"." and skip_horizontal(dot + 1, name_start) == name_start


def _valid_signature(tree: _Tree, signature_index: int, *, case_only: bool = False) -> bool:
    if tree.nodes[signature_index].get("kind") != "MethodSignature":
        return False
    parts = tree.children[signature_index]
    if not parts:
        return False
    result_index = parts[-1]
    result = tree.nodes[result_index]
    if result.get("kind") not in {"Path", "NilableType", "SelfType"}:
        return False
    if result.get("kind") == "SelfType" and len(parts) != 1:
        return False
    for parameter_index in parts[:-1]:
        parameter = tree.nodes[parameter_index]
        parameter_children = tree.children[parameter_index]
        if parameter.get("kind") != "MethodParameter" or len(parameter_children) != 1:
            return False
        restriction_index = parameter_children[0]
        restriction = tree.nodes[restriction_index]
        if restriction.get("kind") not in {"Path", "NilableType"}:
            return False
        if case_only and restriction.get("kind") == "NilableType":
            nested = tree.children[restriction_index]
            if len(nested) != 1 or tree.nodes[nested[0]].get("kind") != "Path":
                return False
    if case_only and result.get("kind") == "NilableType":
        nested = tree.children[result_index]
        if len(nested) != 1 or tree.nodes[nested[0]].get("kind") != "Path":
            return False
    return True


def _is_owner_static_int32(tree: _Tree, method_index: int, signature_index: int, owner_index: int) -> bool:
    method = tree.nodes[method_index]
    parts = tree.children[signature_index]
    if (
        method.get("name") == "new"
        or method.get("visibility") is not None
        or tree.nodes[owner_index].get("kind") != "ClassDef"
        or len(parts) != 1
    ):
        return False
    result_index = parts[0]
    result = tree.nodes[result_index]
    if result.get("kind") != "Path" or result.get("path_is_absolute") is not False:
        return False
    segments = tree.children[result_index]
    if len(segments) != 1:
        return False
    segment = tree.nodes[segments[0]]
    segment_start, segment_end = _span(tree, segments[0])
    return (
        segment.get("kind") == "PathSegment"
        and segment.get("name") == "Int32"
        and segment.get("path_is_absolute") is False
        and tree.source[segment_start:segment_end] == b"Int32"
    )


def _valid_method_owner(
    tree: _Tree,
    body_index: int,
    *,
    in_while: bool,
    in_case: bool,
    callback: bool,
) -> bool:
    if tree.nodes[body_index].get("kind") != "MethodBody" or len(tree.children[body_index]) != 1:
        return False
    method_index = tree.parents[body_index]
    if method_index < 0 or tree.nodes[method_index].get("kind") != "MethodDef":
        return False
    method = tree.nodes[method_index]
    method_children = tree.children[method_index]
    if len(method_children) not in {2, 3}:
        return False
    direct_self = len(method_children) == 3
    receiver_index = method_children[0] if direct_self else None
    signature_index = method_children[1] if direct_self else method_children[0]
    method_body_index = method_children[2] if direct_self else method_children[1]
    if method_body_index != body_index or tree.nodes[signature_index].get("kind") != "MethodSignature":
        return False
    if not _valid_method_shell(tree, method_index, receiver_index):
        return False

    method_member_index = method_index
    nominal_body_index = tree.parents[method_index]
    if nominal_body_index >= 0 and tree.nodes[nominal_body_index].get("kind") == "VisibilityModifier":
        wrapper = tree.nodes[nominal_body_index]
        wrapper_children = tree.children[nominal_body_index]
        method_start, method_end = _span(tree, method_index)
        wrapper_start, wrapper_end = _span(tree, nominal_body_index)
        visibility = wrapper.get("visibility")
        token = {"Private": b"private", "Protected": b"protected"}.get(visibility)
        if (
            direct_self
            or len(wrapper_children) != 1
            or wrapper_children[0] != method_index
            or token is None
            or wrapper_end != method_end
            or not _keyword_at(tree.source, wrapper_start, token)
        ):
            return False
        cursor = wrapper_start + len(token)
        while cursor < method_start and tree.source[cursor] in _HORIZONTAL:
            cursor += 1
        if cursor != method_start:
            return False
        method_member_index = nominal_body_index
        nominal_body_index = tree.parents[nominal_body_index]
    if nominal_body_index < 0 or tree.nodes[nominal_body_index].get("kind") != "NominalBody":
        return False
    owner_index = tree.parents[nominal_body_index]
    if (
        owner_index < 0
        or tree.nodes[owner_index].get("kind") not in {"ClassDef", "ModuleDef"}
        or not tree.children[owner_index]
        or tree.children[owner_index][-1] != nominal_body_index
        or not _valid_nominal_shell(tree, owner_index)
    ):
        return False
    body_children = tree.children[nominal_body_index]
    if method_member_index not in body_children:
        return False

    if not direct_self:
        return True
    if method.get("visibility") is not None:
        return False
    if callback:
        return _valid_signature(tree, signature_index)
    if in_case:
        return _valid_signature(tree, signature_index, case_only=True)
    if in_while:
        return _is_owner_static_int32(tree, method_index, signature_index, owner_index)
    return False


def _valid_postfix_control(tree: _Tree, index: int) -> bool:
    node = tree.nodes[index]
    children = tree.children[index]
    if node.get("kind") not in {"If", "Unless"} or node.get("end_span") is not None or len(children) != 3:
        return False
    condition_index, body_index, nop_index = children
    condition_start, condition_end = _span(tree, condition_index)
    body_start, body_end = _span(tree, body_index)
    node_start, node_end = _span(tree, index)
    if (
        tree.nodes[nop_index].get("kind") != "Nop"
        or _span(tree, nop_index) != (condition_end, condition_end)
        or body_start != node_start
        or condition_start <= body_start
        or not body_start <= body_end < condition_start < condition_end <= node_end
    ):
        return False
    gap = tree.source[body_end:condition_start]
    token = node["kind"].lower().encode("ascii")
    cursor = 0
    while cursor < len(gap) and gap[cursor] in _HORIZONTAL:
        cursor += 1
    if cursor == 0 or gap[cursor : cursor + len(token)] != token:
        return False
    cursor += len(token)
    if cursor >= len(gap) or any(byte not in _HORIZONTAL for byte in gap[cursor:]):
        return False
    return _keyword_at(gap, cursor - len(token), token)


def _valid_block_control(tree: _Tree, index: int) -> bool:
    node = tree.nodes[index]
    if node.get("kind") not in {"If", "Unless"}:
        return False
    if node.get("end_span") is None:
        return _valid_postfix_control(tree, index)
    children = tree.children[index]
    if len(children) not in {2, 3} or not _end_token(tree, index):
        return False
    start, end = _span(tree, index)
    token = node["kind"].lower().encode("ascii")
    if not _keyword_at(tree.source, start, token):
        return False
    end_start = node["end_span"][0]
    cond_start, cond_end = _span(tree, children[0])
    body_start, body_end = _span(tree, children[1])
    if not start + len(token) <= cond_start < cond_end <= body_start < body_end <= end_start < end:
        return False
    if len(children) == 3:
        else_start, else_end = _span(tree, children[2])
        if not body_end <= else_start < else_end <= end_start:
            return False
    return True


def _valid_while(tree: _Tree, index: int) -> bool:
    node = tree.nodes[index]
    children = tree.children[index]
    if node.get("kind") != "While" or len(children) != 2:
        return False
    start, end = _span(tree, index)
    if not _keyword_at(tree.source, start, b"while") or end - start < 8 or tree.source[end - 3 : end] != b"end":
        return False
    end_start = end - 3
    condition_start, condition_end = _span(tree, children[0])
    body_start, body_end = _span(tree, children[1])
    if not start + 5 <= condition_start < condition_end <= body_start < body_end <= end_start:
        return False
    if any(byte not in _HORIZONTAL for byte in tree.source[start + 5:condition_start]):
        return False
    if condition_start == start + 5:
        return False
    if end_start > 0 and tree.source[end_start - 1] not in _HORIZONTAL | {0x3B}:
        return False
    if end < len(tree.source) and (tree.source[end] in _TRANSFER_CONTINUATION or tree.source[end] >= 0x80):
        return False
    return _keyword_at(tree.source, end_start, b"end")


def _valid_case(tree: _Tree, index: int) -> bool:
    node = tree.nodes[index]
    children = tree.children[index]
    if node.get("kind") != "Case" or len(children) < 2 or not _end_token(tree, index):
        return False
    start, end = _span(tree, index)
    end_start = node["end_span"][0]
    if not _keyword_at(tree.source, start, b"case"):
        return False
    subject_start, subject_end = _span(tree, children[0])
    if (
        not start + 4 <= subject_start < subject_end <= end_start
        or _complete_trivia(tree.source, start + 4, subject_start) != subject_start
    ):
        return False
    previous_end = subject_end
    saw_else = False
    for arm_index in children[1:]:
        arm = tree.nodes[arm_index]
        arm_start, arm_end = _span(tree, arm_index)
        if (
            arm_start < previous_end
            or arm_end > end_start
            or _complete_trivia(tree.source, previous_end, arm_start) != arm_start
        ):
            return False
        if arm.get("kind") == "WhenArm":
            arm_children = tree.children[arm_index]
            if (
                len(arm_children) != 2
                or tree.nodes[arm_children[0]].get("kind") != "WhenHeader"
                or tree.nodes[arm_children[1]].get("kind") != "WhenBody"
                or saw_else
                or not _valid_when_arm(tree, arm_index)
            ):
                return False
        elif arm.get("kind") == "ElseArm":
            if saw_else or arm_index != children[-1] or not _valid_else_arm(tree, arm_index):
                return False
            saw_else = True
        else:
            return False
        previous_end = arm_end
    return _complete_trivia(tree.source, previous_end, end_start) == end_start


def _valid_when_arm(tree: _Tree, index: int) -> bool:
    arm_children = tree.children[index]
    header_index, body_index = arm_children
    header = tree.nodes[header_index]
    header_children = tree.children[header_index]
    arm_start, arm_end = _span(tree, index)
    header_start, header_end = _span(tree, header_index)
    body_start, body_end = _span(tree, body_index)
    if (
        header.get("kind") != "WhenHeader"
        or not header_children
        or header_start != arm_start
        or not _keyword_at(tree.source, header_start, b"when")
        or body_end != arm_end
        or not header_start + 4 <= header_end < body_start <= body_end
        or _complete_trivia(tree.source, header_start + 4, _span(tree, header_children[0])[0])
        != _span(tree, header_children[0])[0]
    ):
        return False
    previous_end = header_start + 4
    for child_position, child_index in enumerate(header_children):
        child_start, child_end = _span(tree, child_index)
        if (
            child_start < previous_end
            or child_end > header_end
            or (child_position > 0 and not _comma_separator(tree.source, previous_end, child_start))
        ):
            return False
        previous_end = child_end
    return previous_end == header_end and _complete_trivia(tree.source, header_end, body_start) == body_start


def _valid_else_arm(tree: _Tree, index: int) -> bool:
    arm = tree.nodes[index]
    children = tree.children[index]
    arm_start, arm_end = _span(tree, index)
    if (
        arm.get("kind") != "ElseArm"
        or len(children) != 1
        or not _keyword_at(tree.source, arm_start, b"else")
    ):
        return False
    body_start, body_end = _span(tree, children[0])
    return (
        arm_end == body_end
        and arm_start + 4 <= body_start < body_end
        and _complete_trivia(tree.source, arm_start + 4, body_start) == body_start
    )


def _valid_when_arm_for_body(tree: _Tree, when_body_index: int) -> bool:
    arm_index = tree.parents[when_body_index]
    return (
        arm_index >= 0
        and tree.nodes[arm_index].get("kind") == "WhenArm"
        and tree.parent_slots[when_body_index] == 1
        and len(tree.children[arm_index]) == 2
        and tree.children[arm_index][1] == when_body_index
        and tree.nodes[tree.children[arm_index][0]].get("kind") == "WhenHeader"
    )


def _callback_block_host(tree: _Tree, call_block_index: int, budget: int) -> bool:
    if budget > MAX_TRANSFER_ANCESTRY_NODES:
        return False
    call_block = tree.nodes[call_block_index]
    children = tree.children[call_block_index]
    if call_block.get("kind") != "CallWithBlock" or len(children) != 2:
        return False
    call_index, block_index = children
    call = tree.nodes[call_index]
    block = tree.nodes[block_index]
    if (
        call.get("kind") != "Call"
        or block.get("kind") != "Block"
        or tree.parents[block_index] != call_block_index
        or tree.parent_slots[block_index] != 1
        or len(tree.children[block_index]) != 1
        or not _end_token(tree, block_index)
    ):
        return False
    block_start, block_end = _span(tree, block_index)
    call_start, call_end = _span(tree, call_index)
    call_block_start, call_block_end = _span(tree, call_block_index)
    header = block.get("header_span")
    if (
        not isinstance(header, list)
        or len(header) != 2
        or any(type(part) is not int for part in header)
        or call_block_start != call_start
        or call_block_end != block_end
        or block_start < call_end
        or any(byte not in _HORIZONTAL for byte in tree.source[call_end:block_start])
        or not block_start + 2 <= header[0] <= header[1] < block.get("end_span", [0])[0]
        or not _keyword_at(tree.source, block_start, b"do")
    ):
        return False
    return _callback_expression_host(tree, call_block_index, budget + 1)


def _statement_owner(
    tree: _Tree,
    start_index: int,
    *,
    in_while: bool = False,
    in_case: bool = False,
    callback_method: bool = False,
    budget: int = 0,
) -> bool:
    current = start_index
    steps = budget
    while steps < MAX_TRANSFER_ANCESTRY_NODES:
        parent_index = tree.parents[current]
        if parent_index < 0:
            return False
        parent = tree.nodes[parent_index]
        slot = tree.parent_slots[current]
        kind = parent.get("kind")
        children = tree.children[parent_index]
        steps += 1

        if kind == "Expressions":
            if len(children) < 2:
                return False
            current = parent_index
            continue
        if kind in {"If", "Unless"}:
            allowed = (
                slot in {1, 2}
                if parent.get("end_span") is not None
                else slot == 1 and _valid_postfix_control(tree, parent_index)
            )
            if not allowed or not _valid_block_control(tree, parent_index):
                return False
            current = parent_index
            continue
        if kind == "While":
            if slot != 1 or not _valid_while(tree, parent_index):
                return False
            in_while = True
            current = parent_index
            continue
        if kind == "WhenBody":
            if slot != 0 or len(children) != 1 or not _valid_when_arm_for_body(tree, parent_index):
                return False
            current = parent_index
            continue
        if kind == "ElseArm":
            arm_index = parent_index
            arm_children = tree.children[arm_index]
            case_index = tree.parents[arm_index]
            if (
                slot != 0
                or len(arm_children) != 1
                or case_index < 0
                or tree.nodes[case_index].get("kind") != "Case"
                or tree.parent_slots[arm_index] != len(tree.children[case_index]) - 1
                or tree.parent_slots[arm_index] <= 0
                or not _valid_case(tree, case_index)
            ):
                return False
            in_case = True
            current = arm_index
            continue
        if kind == "WhenArm":
            if (
                slot != 1
                or len(children) != 2
                or tree.nodes[children[0]].get("kind") != "WhenHeader"
                or not _valid_case(tree, tree.parents[parent_index])
            ):
                return False
            in_case = True
            current = parent_index
            continue
        if kind == "Case":
            if slot <= 0 or not _valid_case(tree, parent_index):
                return False
            in_case = True
            current = parent_index
            continue
        if kind == "Block":
            if slot != 0 or len(children) != 1:
                return False
            call_block_index = tree.parents[parent_index]
            return call_block_index >= 0 and _callback_block_host(tree, call_block_index, steps + 1)
        if kind == "MethodBody":
            if slot != 0 or len(children) != 1:
                return False
            return _valid_method_owner(
                tree,
                parent_index,
                in_while=in_while,
                in_case=in_case,
                callback=callback_method,
            )
        return False
    return False


def _callback_expression_placement(tree: _Tree, index: int, budget: int) -> bool:
    parent_index = tree.parents[index]
    if parent_index < 0:
        return False
    parent = tree.nodes[parent_index]
    slot = tree.parent_slots[index]
    children = tree.children[parent_index]
    if parent.get("kind") == "Assign" and slot == 1 and len(children) == 2:
        return _statement_owner(tree, parent_index, callback_method=True, budget=budget + 1)
    if parent.get("kind") in {"If", "Unless"} and slot == 0 and _valid_postfix_control(tree, parent_index):
        return _statement_owner(tree, parent_index, callback_method=True, budget=budget + 1)
    return _statement_owner(tree, index, callback_method=True, budget=budget + 1)


def _not_callback_host(tree: _Tree, index: int, budget: int) -> bool:
    current = index
    steps = budget
    while steps < MAX_TRANSFER_ANCESTRY_NODES:
        parent_index = tree.parents[current]
        if parent_index < 0:
            return False
        parent = tree.nodes[parent_index]
        slot = tree.parent_slots[current]
        children = tree.children[parent_index]
        kind = parent.get("kind")
        steps += 1
        if kind == "Not" and slot == 0 and len(children) == 1:
            current = parent_index
            continue
        if (
            kind == "Call"
            and parent.get("call_form") == "Operator"
            and parent.get("name") in {"+", "-", "*"}
            and len(children) == 2
            and slot == 0
        ):
            return _callback_expression_placement(tree, parent_index, steps)
        if kind == "Assign" and slot == 1 and len(children) == 2:
            return _statement_owner(tree, parent_index, callback_method=True, budget=steps)
        if kind in {"If", "Unless"} and slot == 0 and _valid_postfix_control(tree, parent_index):
            return _statement_owner(tree, parent_index, callback_method=True, budget=steps)
        return _statement_owner(tree, current, callback_method=True, budget=steps)
    return False


def _callback_expression_host(tree: _Tree, index: int, budget: int) -> bool:
    parent_index = tree.parents[index]
    if parent_index < 0:
        return False
    parent = tree.nodes[parent_index]
    slot = tree.parent_slots[index]
    children = tree.children[parent_index]
    if parent.get("kind") == "Not":
        if slot != 0 or len(children) != 1:
            return False
        return _not_callback_host(tree, parent_index, budget + 1)
    if parent.get("kind") in {"If", "Unless"} and slot == 0 and _valid_postfix_control(tree, parent_index):
        return _statement_owner(tree, parent_index, callback_method=True, budget=budget + 1)
    if parent.get("kind") == "Assign" and slot == 1 and len(children) == 2:
        return _statement_owner(tree, parent_index, callback_method=True, budget=budget + 1)
    return _statement_owner(tree, index, callback_method=True, budget=budget + 1)


def _bounded_ancestry(tree: _Tree, index: int) -> None:
    count = 1
    current = index
    while tree.parents[current] >= 0:
        current = tree.parents[current]
        count += 1
        if count > MAX_TRANSFER_ANCESTRY_NODES:
            raise BreakNextProjectionError(
                "Break/Next transfer ancestry exceeds its bounded transport ceiling"
            )


def build_break_next_projection_plan(source: bytes, root: dict[str, Any]) -> BreakNextProjectionPlan:
    """Index and authenticate a raw tree, returning identity-bound transfer grants."""
    tree = _index_tree(source, root)
    transfers = [index for index, node in enumerate(tree.nodes) if node.get("kind") in {"Break", "Next"}]
    granted: list[dict[str, Any]] = []
    for index in transfers:
        _bounded_ancestry(tree, index)
        _validate_transfer(tree, index)
        if not _statement_owner(tree, index):
            raise BreakNextProjectionError(
                "Break/Next lacks a source-authenticated method, loop, case, or callback statement owner"
            )
        granted.append(tree.nodes[index])
    return BreakNextProjectionPlan(granted)
