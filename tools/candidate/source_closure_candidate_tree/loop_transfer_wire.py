"""Source- and parent-bound checks for Break/Next v4 transport nodes.

This is a bounded wire guard, not a parser or AST-equivalence proof. It checks
exact keyword/value boundaries and only admits the method, loop, case, and
callback ancestry already selected by the current producer slice.
"""
from __future__ import annotations

from typing import Any


TRANSFER_KINDS = {"Break", "Next"}
# Bound recursive source-ownership walks independently of the flat wire node
# cap. This is a transport-specific ancestry ceiling; it does not assert that
# the wire and producer account for AST depth identically.
MAX_TRANSFER_ANCESTRY_NODES = 256
_IDENTIFIER_BOUNDARY = frozenset(b"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_")
_IDENTIFIER_CONTINUATION = _IDENTIFIER_BOUNDARY | frozenset(b"?!")
_HORIZONTAL = b" \t"


class LoopTransferWireError(ValueError):
    pass


def _span(node: dict[str, Any]) -> tuple[int, int]:
    value = node["span"]
    return value["start_byte"], value["end_byte"]


def _text_at(source: bytes, start: int, token: bytes) -> bool:
    return 0 <= start <= len(source) - len(token) and source[start : start + len(token)] == token


def _keyword_matches_at(source: bytes, start: int, token: bytes) -> bool:
    if not _text_at(source, start, token):
        return False
    end = start + len(token)
    before_is_identifier_part = start > 0 and (
        source[start - 1] in _IDENTIFIER_BOUNDARY or source[start - 1] >= 0x80
    )
    after_is_identifier_continuation = end < len(source) and (
        source[end] in _IDENTIFIER_CONTINUATION or source[end] >= 0x80
    )
    return not before_is_identifier_part and not after_is_identifier_continuation


def _horizontal_only(source: bytes, start: int, end: int) -> bool:
    return 0 <= start <= end <= len(source) and all(byte in _HORIZONTAL for byte in source[start:end])


def _skip_horizontal(source: bytes, cursor: int, end: int) -> int:
    while cursor < end and source[cursor] in _HORIZONTAL:
        cursor += 1
    return cursor


def _metadata_is_empty(node: dict[str, Any]) -> bool:
    return (
        node["name"] is None
        and node["value"] is None
        and node["call_form"] is None
        and node["name_span"] is None
        and node["path_is_absolute"] is False
        and node["is_struct"] is False
        and node["is_abstract"] is False
        and node["visibility"] is None
        and node["end_span"] is None
        and node["integer_literal"] is None
        and node["header_span"] is None
        and node["block_parameters"] == []
    )


def _validate_transfer_shape(
    node: dict[str, Any],
    index: int,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    spans: list[tuple[int, int]],
    source: bytes,
) -> None:
    kind = node["kind"]
    token = kind.lower().encode("ascii")
    start, end = spans[index]
    if not _metadata_is_empty(node):
        raise LoopTransferWireError(f"{kind} carries unexpected metadata")
    children = child_slots[index]
    if len(children) > 1:
        raise LoopTransferWireError(f"{kind} must have zero or one value child")
    if not _text_at(source, start, token):
        raise LoopTransferWireError(f"{kind} span does not begin with its exact keyword bytes")
    if start > 0 and (source[start - 1] in _IDENTIFIER_BOUNDARY or source[start - 1] >= 0x80):
        raise LoopTransferWireError(f"{kind} keyword begins inside an identifier")
    keyword_end = start + len(token)
    if keyword_end < len(source) and (source[keyword_end] in _IDENTIFIER_CONTINUATION or source[keyword_end] >= 0x80):
        raise LoopTransferWireError(f"{kind} keyword is joined to an identifier continuation")
    following = _skip_horizontal(source, keyword_end, len(source))
    if following < len(source) and source[following : following + 1] == b"(":
        raise LoopTransferWireError(f"{kind} parenthesized value is outside the authenticated wire domain")
    if not children:
        if end != keyword_end:
            raise LoopTransferWireError(f"zero-value {kind} span extends beyond its keyword")
        return

    child_start, child_end = spans[children[0]]
    if child_start < keyword_end or child_end != end:
        raise LoopTransferWireError(f"{kind} value child does not exactly end its source span")
    child = nodes[children[0]]
    if child_start > keyword_end and not _horizontal_only(source, keyword_end, child_start):
        raise LoopTransferWireError(f"{kind} value has unsupported bytes between keyword and child")
    if child_start == keyword_end:
        raise LoopTransferWireError(f"{kind} adjacent value has no authenticated producer delimiter")
    child_source = source[child_start:child_end]
    if child["kind"] == "NumberLiteral" and child_source[:1] in {b"+", b"-"}:
        sign_tail = _skip_horizontal(child_source, 1, len(child_source))
        if sign_tail > 1 and sign_tail < len(child_source) and 0x30 <= child_source[sign_tail] <= 0x39:
            raise LoopTransferWireError(f"{kind} signed literal separates its sign from the digits")
    if child["kind"] == "ExpressionsParen":
        raise LoopTransferWireError(f"{kind} parenthesized wrapper is outside the authenticated wire domain")


def _method_source_shell(method: dict[str, Any], source: bytes, *, self_receiver: dict[str, Any] | None) -> bool:
    start, end = _span(method)
    end_span = method["end_span"]
    name = method["name"]
    name_span = method["name_span"]
    if (
        start >= end
        or name is None
        or type(name_span) is not dict
        or type(end_span) is not dict
        or not _keyword_matches_at(source, start, b"def")
        or method["span"]["end_byte"] != end_span.get("end_byte")
    ):
        return False
    name_start = name_span.get("start_byte")
    name_end = name_span.get("end_byte")
    end_start = end_span.get("start_byte")
    end_end = end_span.get("end_byte")
    try:
        encoded_name = name.encode("utf-8", "strict")
    except (AttributeError, UnicodeEncodeError):
        return False
    if (
        type(name_start) is not int
        or type(name_end) is not int
        or type(end_start) is not int
        or type(end_end) is not int
        or name_start < start
        or name_end <= name_start
        or name_end > end_start
        or end_end != end
        or source[name_start:name_end] != encoded_name
        or not _keyword_matches_at(source, end_start, b"end")
    ):
        return False
    receiver_end = start + 3
    if self_receiver is None:
        return (
            _skip_horizontal(source, receiver_end, name_start) == name_start
            and name_start > receiver_end
        )

    receiver_start, receiver_finish = _span(self_receiver)
    if (
        self_receiver["kind"] != "MethodSelfReceiver"
        or self_receiver["value"] != "self"
        or source[receiver_start:receiver_finish] != b"self"
        or receiver_start <= receiver_end
        or _skip_horizontal(source, receiver_end, receiver_start) != receiver_start
        or receiver_finish >= name_start
    ):
        return False
    dot = _skip_horizontal(source, receiver_finish, name_start)
    return dot < name_start and source[dot : dot + 1] == b"." and _skip_horizontal(source, dot + 1, name_start) == name_start


def _valid_signature(
    signature_index: int,
    nodes: list[dict[str, Any]],
    children: list[list[int]],
    *,
    case_only: bool = False,
) -> bool:
    signature = nodes[signature_index]
    if signature["kind"] != "MethodSignature" or not children[signature_index]:
        return False
    parts = [nodes[index] for index in children[signature_index]]
    result = parts[-1]
    if result["kind"] not in {"Path", "NilableType", "SelfType"}:
        return False
    if result["kind"] == "SelfType" and len(parts) != 1:
        return False
    for part_index, part in enumerate(parts[:-1]):
        if part["kind"] != "MethodParameter" or len(children[children[signature_index][part_index]]) != 1:
            return False
        restriction = nodes[children[children[signature_index][part_index]][0]]
        if restriction["kind"] not in {"Path", "NilableType"}:
            return False
        if case_only and restriction["kind"] == "NilableType":
            restriction_children = children[children[signature_index][part_index]][0]
            if len(children[restriction_children]) != 1 or nodes[children[restriction_children][0]]["kind"] != "Path":
                return False
    if case_only and result["kind"] == "NilableType":
        result_index = children[signature_index][-1]
        if len(children[result_index]) != 1 or nodes[children[result_index][0]]["kind"] != "Path":
            return False
    return True


def _skip_complete_syntax_trivia(source: bytes, start: int, end: int) -> int | None:
    if start < 0 or start > end or end > len(source):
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


def _valid_nominal_owner_source_shell(
    owner_index: int,
    nodes: list[dict[str, Any]],
    children: list[list[int]],
    source: bytes,
) -> bool:
    owner = nodes[owner_index]
    owner_start, owner_end = _span(owner)
    owner_children = children[owner_index]
    if not owner_children or nodes[owner_children[0]]["kind"] != "Path":
        return False
    name_start, _ = _span(nodes[owner_children[0]])

    if owner["kind"] == "ModuleDef":
        keyword_start = owner_start
        token = b"module"
        if owner["is_struct"] or owner["is_abstract"]:
            return False
    elif owner["kind"] == "ClassDef":
        if owner["is_struct"] and owner["is_abstract"]:
            return False
        if owner["is_struct"]:
            keyword_start = owner_start
            token = b"struct"
        elif owner["is_abstract"]:
            if not _keyword_matches_at(source, owner_start, b"abstract"):
                return False
            keyword_start = _skip_complete_syntax_trivia(
                source, owner_start + len(b"abstract"), name_start
            )
            if keyword_start is None:
                return False
            token = b"class"
        else:
            keyword_start = owner_start
            token = b"class"
    else:
        return False

    token_end = keyword_start + len(token)
    return (
        _keyword_matches_at(source, keyword_start, token)
        and token_end <= name_start
        and _skip_complete_syntax_trivia(source, token_end, name_start) == name_start
        and name_start <= owner_end
    )


def _valid_method_owner(
    method_index: int,
    nodes: list[dict[str, Any]],
    children: list[list[int]],
    parents: list[int],
    source: bytes,
    *,
    in_while: bool,
    in_case: bool,
    callback: bool,
) -> bool:
    method = nodes[method_index]
    if method["kind"] != "MethodDef" or len(children[method_index]) not in {2, 3}:
        return False
    direct_self = len(children[method_index]) == 3
    receiver = nodes[children[method_index][0]] if direct_self else None
    signature_index = children[method_index][1] if direct_self else children[method_index][0]
    body_index = children[method_index][2] if direct_self else children[method_index][1]
    if nodes[signature_index]["kind"] != "MethodSignature" or nodes[body_index]["kind"] != "MethodBody":
        return False
    if parents[body_index] != method_index or parents[signature_index] != method_index:
        return False
    if direct_self and parents[children[method_index][0]] != method_index:
        return False
    if not _method_source_shell(method, source, self_receiver=receiver):
        return False

    owner_member = method_index
    method_parent = parents[method_index]
    receiver_free = not direct_self
    if method_parent >= 0 and nodes[method_parent]["kind"] == "VisibilityModifier":
        wrapper = nodes[method_parent]
        visibility = wrapper["visibility"]
        if (
            direct_self
            or len(children[method_parent]) != 1
            or children[method_parent][0] != method_index
            or visibility not in {"Private", "Protected"}
        ):
            return False
        keyword = b"private" if visibility == "Private" else b"protected"
        wrapper_start, wrapper_end = _span(wrapper)
        method_start, method_end = _span(method)
        if (
            wrapper_end != method_end
            or not _keyword_matches_at(source, wrapper_start, keyword)
            or _skip_horizontal(source, wrapper_start + len(keyword), method_start) != method_start
        ):
            return False
        owner_member = method_parent
        receiver_free = True
        method_parent = parents[method_parent]

    if method_parent < 0 or nodes[method_parent]["kind"] != "NominalBody":
        return False
    nominal_owner_index = parents[method_parent]
    if nominal_owner_index < 0 or nodes[nominal_owner_index]["kind"] not in {"ClassDef", "ModuleDef"}:
        return False
    nominal_body = nodes[method_parent]
    nominal_owner = nodes[nominal_owner_index]
    if not children[nominal_owner_index] or children[nominal_owner_index][-1] != method_parent:
        return False
    if not _valid_nominal_owner_source_shell(nominal_owner_index, nodes, children, source):
        return False

    if receiver_free:
        # ReceiverFreeNominalMethodOwnerValidator authenticates the method
        # shell and MethodSignature/MethodBody slots but imposes no signature
        # subset. Signature restrictions below belong to direct-self routes.
        return True
    if callback:
        return _valid_signature(signature_index, nodes, children)
    if in_case and _valid_signature(signature_index, nodes, children, case_only=True):
        return True
    if not in_while or method["name"] == "new" or method["visibility"] is not None:
        return False
    signature_children = children[signature_index]
    if len(signature_children) != 1:
        return False
    result_index = signature_children[0]
    result = nodes[result_index]
    if result["kind"] != "Path" or result["path_is_absolute"] or len(children[result_index]) != 1:
        return False
    segment = nodes[children[result_index][0]]
    return (
        segment["kind"] == "PathSegment"
        and segment["name"] == "Int32"
        and not segment["path_is_absolute"]
        and nominal_owner["kind"] == "ClassDef"
    )


def _valid_method_body(
    index: int,
    nodes: list[dict[str, Any]],
    children: list[list[int]],
    parents: list[int],
    source: bytes,
    *,
    in_while: bool,
    in_case: bool,
    callback: bool,
) -> bool:
    if nodes[index]["kind"] != "MethodBody" or len(children[index]) != 1:
        return False
    method_index = parents[index]
    return method_index >= 0 and _valid_method_owner(
        method_index, nodes, children, parents, source,
        in_while=in_while, in_case=in_case, callback=callback,
    )


def _valid_postfix_control(index: int, nodes: list[dict[str, Any]], children: list[list[int]]) -> bool:
    node = nodes[index]
    if node["kind"] not in {"If", "Unless"} or node["end_span"] is not None or len(children[index]) != 3:
        return False
    condition_start, _ = _span(nodes[children[index][0]])
    then_start, _ = _span(nodes[children[index][1]])
    node_start, _ = _span(node)
    return then_start == node_start and condition_start > then_start


def _postfix_condition(index: int, nodes: list[dict[str, Any]], children: list[list[int]], slot: int) -> bool:
    return slot == 0 and _valid_postfix_control(index, nodes, children)


def _statement_owner(
    index: int,
    nodes: list[dict[str, Any]],
    children: list[list[int]],
    parents: list[int],
    parent_slots: list[int],
    source: bytes,
    *,
    in_while: bool,
    in_case: bool,
    remaining: int,
) -> bool:
    if remaining > len(nodes):
        return False
    parent_index = parents[index]
    if parent_index < 0:
        return False
    parent = nodes[parent_index]
    slot = parent_slots[index]
    kind = parent["kind"]
    if kind == "Expressions":
        return len(children[parent_index]) >= 2 and _statement_owner(
            parent_index, nodes, children, parents, parent_slots, source,
            in_while=in_while, in_case=in_case, remaining=remaining + 1,
        )
    if kind in {"If", "Unless"}:
        allowed = slot in {1, 2} if parent["end_span"] is not None else slot == 1 and _valid_postfix_control(parent_index, nodes, children)
        return allowed and _statement_owner(
            parent_index, nodes, children, parents, parent_slots, source,
            in_while=in_while, in_case=in_case, remaining=remaining + 1,
        )
    if kind == "While":
        return slot == 1 and _statement_owner(
            parent_index, nodes, children, parents, parent_slots, source,
            in_while=True, in_case=in_case, remaining=remaining + 1,
        )
    if kind == "WhenBody":
        arm_index = parents[parent_index]
        return (
            arm_index >= 0
            and nodes[arm_index]["kind"] == "WhenArm"
            and parent_slots[parent_index] == 1
            and len(children[arm_index]) == 2
            and nodes[children[arm_index][0]]["kind"] == "WhenHeader"
            and children[arm_index][1] == parent_index
            and _statement_owner(
                parent_index, nodes, children, parents, parent_slots, source,
                in_while=in_while, in_case=True, remaining=remaining + 1,
            )
        )
    if kind == "ElseArm":
        case_index = parents[parent_index]
        return (
            case_index >= 0
            and nodes[case_index]["kind"] == "Case"
            and parent_slots[parent_index] == len(children[case_index]) - 1
            and parent_slots[parent_index] > 0
            and _statement_owner(
                parent_index, nodes, children, parents, parent_slots, source,
                in_while=in_while, in_case=True, remaining=remaining + 1,
            )
        )
    if kind == "WhenArm":
        return slot == 1 and len(children[parent_index]) == 2 and nodes[children[parent_index][0]]["kind"] == "WhenHeader" and _statement_owner(
            parent_index, nodes, children, parents, parent_slots, source,
            in_while=in_while, in_case=True, remaining=remaining + 1,
        )
    if kind == "Case":
        return slot > 0 and _statement_owner(
            parent_index, nodes, children, parents, parent_slots, source,
            in_while=in_while, in_case=True, remaining=remaining + 1,
        )
    if kind == "Block":
        owner_index = parents[parent_index]
        return owner_index >= 0 and _valid_call_block_host(
            owner_index, nodes, children, parents, parent_slots, source, remaining + 1
        )
    if kind == "MethodBody":
        return slot == 0 and len(children[parent_index]) == 1 and _valid_method_body(
            parent_index, nodes, children, parents, source,
            in_while=in_while, in_case=in_case, callback=False,
        )
    return False


def _callback_statement_owner(
    index: int,
    nodes: list[dict[str, Any]],
    children: list[list[int]],
    parents: list[int],
    parent_slots: list[int],
    source: bytes,
    remaining: int,
) -> bool:
    if remaining > len(nodes):
        return False
    parent_index = parents[index]
    if parent_index < 0:
        return False
    parent = nodes[parent_index]
    slot = parent_slots[index]
    kind = parent["kind"]
    if kind == "Expressions":
        return len(children[parent_index]) >= 2 and _callback_statement_owner(
            parent_index, nodes, children, parents, parent_slots, source, remaining + 1
        )
    if kind in {"If", "Unless"}:
        allowed = slot in {1, 2} if parent["end_span"] is not None else slot == 1 and _valid_postfix_control(parent_index, nodes, children)
        return allowed and _callback_statement_owner(
            parent_index, nodes, children, parents, parent_slots, source, remaining + 1
        )
    if kind == "While":
        return slot == 1 and _callback_statement_owner(
            parent_index, nodes, children, parents, parent_slots, source, remaining + 1
        )
    if kind == "WhenBody":
        arm_index = parents[parent_index]
        return (
            arm_index >= 0
            and nodes[arm_index]["kind"] == "WhenArm"
            and parent_slots[parent_index] == 1
            and len(children[arm_index]) == 2
            and nodes[children[arm_index][0]]["kind"] == "WhenHeader"
            and children[arm_index][1] == parent_index
            and _callback_statement_owner(parent_index, nodes, children, parents, parent_slots, source, remaining + 1)
        )
    if kind == "ElseArm":
        case_index = parents[parent_index]
        return (
            case_index >= 0
            and nodes[case_index]["kind"] == "Case"
            and parent_slots[parent_index] == len(children[case_index]) - 1
            and parent_slots[parent_index] > 0
            and _callback_statement_owner(parent_index, nodes, children, parents, parent_slots, source, remaining + 1)
        )
    if kind == "WhenArm":
        return slot == 1 and len(children[parent_index]) == 2 and nodes[children[parent_index][0]]["kind"] == "WhenHeader" and _callback_statement_owner(
            parent_index, nodes, children, parents, parent_slots, source, remaining + 1
        )
    if kind == "Case":
        return slot > 0 and _callback_statement_owner(
            parent_index, nodes, children, parents, parent_slots, source, remaining + 1
        )
    if kind == "Block":
        owner_index = parents[parent_index]
        return owner_index >= 0 and _valid_call_block_host(
            owner_index, nodes, children, parents, parent_slots, source, remaining + 1
        )
    if kind == "MethodBody":
        return slot == 0 and len(children[parent_index]) == 1 and _valid_method_body(
            parent_index, nodes, children, parents, source,
            in_while=False, in_case=False, callback=True,
        )
    return False


def _callback_expression_placement(
    index: int,
    nodes: list[dict[str, Any]],
    children: list[list[int]],
    parents: list[int],
    parent_slots: list[int],
    source: bytes,
    remaining: int,
) -> bool:
    parent_index = parents[index]
    if parent_index < 0:
        return False
    parent = nodes[parent_index]
    slot = parent_slots[index]
    if parent["kind"] == "Assign" and slot == 1 and len(children[parent_index]) == 2:
        return _callback_statement_owner(parent_index, nodes, children, parents, parent_slots, source, remaining + 1)
    if _postfix_condition(parent_index, nodes, children, slot):
        return _callback_statement_owner(parent_index, nodes, children, parents, parent_slots, source, remaining + 1)
    return _callback_statement_owner(index, nodes, children, parents, parent_slots, source, remaining + 1)


def _not_callback_host(
    index: int,
    nodes: list[dict[str, Any]],
    children: list[list[int]],
    parents: list[int],
    parent_slots: list[int],
    source: bytes,
    remaining: int,
) -> bool:
    if remaining > len(nodes):
        return False
    parent_index = parents[index]
    if parent_index < 0:
        return False
    parent = nodes[parent_index]
    slot = parent_slots[index]
    if parent["kind"] == "Not":
        return slot == 0 and len(children[parent_index]) == 1 and _not_callback_host(
            parent_index, nodes, children, parents, parent_slots, source, remaining + 1
        )
    if (
        parent["kind"] == "Call"
        and parent["call_form"] == "Operator"
        and parent["name"] in {"+", "-", "*"}
        and len(children[parent_index]) == 2
        and slot == 0
    ):
        return _callback_expression_placement(parent_index, nodes, children, parents, parent_slots, source, remaining + 1)
    if parent["kind"] == "Assign" and len(children[parent_index]) == 2 and slot == 1:
        return _callback_statement_owner(parent_index, nodes, children, parents, parent_slots, source, remaining + 1)
    if _postfix_condition(parent_index, nodes, children, slot):
        return _callback_statement_owner(parent_index, nodes, children, parents, parent_slots, source, remaining + 1)
    return _callback_statement_owner(index, nodes, children, parents, parent_slots, source, remaining + 1)


def _callback_expression_host(
    index: int,
    nodes: list[dict[str, Any]],
    children: list[list[int]],
    parents: list[int],
    parent_slots: list[int],
    source: bytes,
    remaining: int,
) -> bool:
    if remaining > len(nodes):
        return False
    parent_index = parents[index]
    if parent_index < 0:
        return False
    parent = nodes[parent_index]
    slot = parent_slots[index]
    if parent["kind"] == "Not":
        return slot == 0 and len(children[parent_index]) == 1 and _not_callback_host(
            parent_index, nodes, children, parents, parent_slots, source, remaining + 1
        )
    if _postfix_condition(parent_index, nodes, children, slot):
        return _callback_statement_owner(parent_index, nodes, children, parents, parent_slots, source, remaining + 1)
    if parent["kind"] == "Assign" and slot == 1 and len(children[parent_index]) == 2:
        return _callback_statement_owner(parent_index, nodes, children, parents, parent_slots, source, remaining + 1)
    return _callback_statement_owner(index, nodes, children, parents, parent_slots, source, remaining + 1)


def _valid_call_block_host(
    index: int,
    nodes: list[dict[str, Any]],
    children: list[list[int]],
    parents: list[int],
    parent_slots: list[int],
    source: bytes,
    remaining: int,
) -> bool:
    if remaining > len(nodes) or nodes[index]["kind"] != "CallWithBlock" or len(children[index]) != 2:
        return False
    call_index, block_index = children[index]
    if (
        nodes[call_index]["kind"] != "Call"
        or nodes[block_index]["kind"] != "Block"
        or parents[block_index] != index
        or parent_slots[block_index] != 1
    ):
        return False
    return _callback_expression_host(index, nodes, children, parents, parent_slots, source, remaining + 1)


def _require_bounded_transfer_ancestry(index: int, parents: list[int]) -> None:
    depth = 1
    current = index
    while parents[current] >= 0:
        current = parents[current]
        depth += 1
        if depth > MAX_TRANSFER_ANCESTRY_NODES:
            raise LoopTransferWireError(
                f"Break/Next transport ancestry exceeds its bounded walk depth {MAX_TRANSFER_ANCESTRY_NODES}"
            )


def validate_loop_transfer_wire(
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    spans: list[tuple[int, int]],
    source_bytes: bytes,
) -> None:
    """Validate Break/Next byte boundaries, payloads, and supported ancestry."""
    if type(source_bytes) is not bytes:
        raise LoopTransferWireError("Break/Next validation requires exact source bytes")
    if len(nodes) != len(child_slots) or len(nodes) != len(spans):
        raise LoopTransferWireError("Break/Next validation inputs have inconsistent counts")
    parents = [-1] * len(nodes)
    parent_slots = [-1] * len(nodes)
    for parent_index, children_for_parent in enumerate(child_slots):
        for slot, child_index in enumerate(children_for_parent):
            if type(child_index) is not int or not 0 <= child_index < len(nodes) or parents[child_index] != -1:
                raise LoopTransferWireError("Break/Next topology has an invalid or repeated parent")
            parents[child_index] = parent_index
            parent_slots[child_index] = slot

    for index, node in enumerate(nodes):
        if node.get("kind") not in TRANSFER_KINDS:
            continue
        _validate_transfer_shape(node, index, nodes, child_slots, spans, source_bytes)
        _require_bounded_transfer_ancestry(index, parents)
        if not _statement_owner(
            index, nodes, child_slots, parents, parent_slots, source_bytes,
            in_while=False, in_case=False, remaining=0,
        ):
            raise LoopTransferWireError("Break/Next lacks an authenticated method, loop, case, or callback statement owner")
