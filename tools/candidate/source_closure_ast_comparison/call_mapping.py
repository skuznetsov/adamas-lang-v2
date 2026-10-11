"""Source-owned rules for calls and one narrow do-block form."""

from __future__ import annotations

import re
from typing import Any


_METHOD_NAME = re.compile(rb"[A-Za-z_][A-Za-z0-9_]*[?!]?\Z")
_LOCAL_IDENTIFIER = re.compile(rb"[a-z_][A-Za-z0-9_]*\Z")
_BINARY_OPERATORS = frozenset({
    "<", "<=", ">", ">=", "<=>", "==", "!=", "=~", "!~", "===",
    "|", "^", "&", "<<", ">>", "+", "-", "&+", "&-", "*", "/",
    "//", "%", "&*", "**", "&**",
})
_SPECIAL_CALL_NAMES = frozenset({"initialize", "previous_def", "super"})


def _fail(api: Any, ref: Any, code: str, field: str, reason: str) -> None:
    api.unsupported(ref, code, field, reason)


def _trivia(value: bytes) -> bool:
    return all(byte in (0x20, 0x0A) for byte in value)


def _space_only(value: bytes, *, nonempty: bool = False) -> bool:
    return (bool(value) or not nonempty) and all(byte == 0x20 for byte in value)


def _comma_gap(value: bytes) -> bool:
    cursor = 0
    while cursor < len(value) and value[cursor] == 0x20:
        cursor += 1
    if cursor == len(value) or value[cursor] != ord(","):
        return False
    cursor += 1
    return _trivia(value[cursor:])


def _source_range(api: Any, ref: Any, field: str, value: Any, *, allow_empty: bool = False) -> tuple[int, int]:
    if type(value) is not dict or set(value) != {"revision_ref", "start_byte", "end_byte"}:
        _fail(api, ref, "MalformedSourceRange", field, "source range must contain only revision_ref, start_byte, and end_byte")
    start, end = value["start_byte"], value["end_byte"]
    if (
        value["revision_ref"] != "r0"
        or type(start) is not int
        or type(end) is not int
        or not 0 <= start <= end <= len(api.source)
        or (start == end and not allow_empty)
    ):
        _fail(api, ref, "MalformedSourceRange", field, "source range must be a nonempty row-local bound range")
    return start, end


def _name_span(api: Any, ref: Any, node: dict[str, Any], name: str) -> tuple[int, int, bytes]:
    if type(name) is not str or not name:
        _fail(api, ref, "MalformedCallName", "name", "call name must be a nonempty string")
    name_bytes = api.ascii_bytes(name, ref, "name")
    name_start, name_end = _source_range(api, ref, "name_span", node["name_span"])
    if api.source[name_start:name_end] != name_bytes:
        _fail(api, ref, "CallNameSourceMismatch", "name_span", "call name span must own its exact source token")
    return name_start, name_end, name_bytes


def _name_size(name: str) -> int:
    return len(name) - 1 if name.endswith(("=", "@")) else len(name)


def _simple_method_name(api: Any, ref: Any, name: str) -> bytes:
    name_bytes = api.ascii_bytes(name, ref, "name")
    if not _METHOD_NAME.fullmatch(name_bytes):
        _fail(api, ref, "UnsupportedCallName", "name", "only simple ASCII method names are admitted")
    if name in _SPECIAL_CALL_NAMES:
        _fail(api, ref, "UnsupportedSpecialCallState", "name", "special method names mutate parser state outside this constructor mapping")
    return name_bytes


def _argument_corridor(api: Any, ref: Any, args: list[Any], content_start: int, close: int) -> None:
    if not args:
        if not _trivia(api.source[content_start:close]):
            _fail(api, ref, "UnsupportedCallArguments", "span", "an empty argument list may contain only source whitespace")
        return
    first_start, first_end = api.span(args[0])
    if not content_start <= first_start < first_end <= close or not _trivia(api.source[content_start:first_start]):
        _fail(api, ref, "MalformedCallArguments", "children", "first argument must lie inside the delimiters after only source whitespace")
    previous_end = first_end
    for arg_ref in args[1:]:
        arg_start, arg_end = api.span(arg_ref)
        if not previous_end <= arg_start < arg_end <= close:
            _fail(api, ref, "MalformedCallArguments", "children", "argument spans must be ordered inside the delimiters")
        if not _comma_gap(api.source[previous_end:arg_start]):
            _fail(api, ref, "UnsupportedCallArgumentSeparator", "children", "arguments must be separated by one comma and source whitespace")
        previous_end = arg_end
    tail = api.source[previous_end:close]
    if not (_trivia(tail) or _comma_gap(tail)):
        _fail(api, ref, "UnsupportedCallArgumentTail", "span", "last argument must be followed by whitespace or one trailing comma")


def _map_receiver_call(api: Any, ref: Any) -> Any:
    node = api.node(ref)
    api.neutral(ref, except_fields=("name", "name_span", "call_form"))
    form = node["call_form"]
    if form not in {"Receiver", "ReceiverParenthesized"}:
        _fail(api, ref, "UnsupportedCallForm", "call_form", "only ordinary receiver and receiver-parenthesized calls are admitted")

    name = node["name"]
    name_bytes = _simple_method_name(api, ref, name)
    name_start, name_end, _ = _name_span(api, ref, node, name)

    children = api.children(ref)
    if not children:
        _fail(api, ref, "MalformedReceiverCall", "children", "receiver call must own one receiver child")
    receiver_ref = children[0]
    start, end = api.span(ref)
    receiver_start, receiver_end = api.span(receiver_ref)
    if receiver_start != start or receiver_end > name_start or api.source[receiver_end:name_start] != b".":
        _fail(api, ref, "UnsupportedReceiverCorridor", "span", "receiver and name must be joined by one source dot")

    args = children[1:]
    if form == "Receiver":
        if args or end != name_end:
            _fail(api, ref, "UnsupportedReceiverArguments", "children", "space-call arguments and trailing receiver syntax are outside this slice")
        has_parentheses = False
        end_location = api.location(end - 1)
    else:
        if end <= name_end + 1 or api.source[name_end:name_end + 1] != b"(":
            _fail(api, ref, "MalformedParenthesizedCall", "span", "parenthesized receiver call must open immediately after its name")
        close = end - 1
        if api.source[close:end] != b")":
            _fail(api, ref, "MalformedParenthesizedCall", "span", "parenthesized receiver call must end at its matching close token")
        _argument_corridor(api, ref, args, name_end + 1, close)
        has_parentheses = True
        end_location = api.location(close)

    named_call = api.named_call(ref)
    if named_call is None:
        mapped_args = [api.map_node(arg) for arg in args]
        mapped_named_args = None
    else:
        source_order = tuple(named_call.positional_refs) + tuple(
            item.ref for item in named_call.named_arguments
        )
        if (
            form != "ReceiverParenthesized"
            or tuple(args) != source_order
            or named_call.receiver_ref != receiver_ref
            or named_call.name != name
            or named_call.call_span != (start, end)
        ):
            _fail(api, ref, "NamedCallPlanMismatch", "children", "named-call plan differs from the authenticated receiver Call")
        mapped_args = [api.map_node(arg) for arg in named_call.positional_refs]
        mapped_named_args = api.sequence(
            "Array(NamedArgument)?",
            [api.map_node(item.ref) for item in named_call.named_arguments],
        )
    return api.object(ref, "Call", {
        **api.base_values(
            ref,
            name_size=_name_size(name),
            name_location=api.location(name_start),
            location_start=start,
            end_location=end_location,
        ),
        "obj": api.map_node(receiver_ref),
        "name": name,
        "args": api.sequence("Array(ASTNode)", mapped_args),
        "block": None,
        "block_arg": None,
        "named_args": mapped_named_args,
        "global": False,
        "expansion": False,
        "args_in_brackets": False,
        "has_parentheses": has_parentheses,
    })


def _map_operator_call(api: Any, ref: Any) -> Any:
    node = api.node(ref)
    api.neutral(ref, except_fields=("name", "name_span", "call_form"))
    name = node["name"]
    if type(name) is not str or name not in _BINARY_OPERATORS:
        _fail(api, ref, "UnsupportedOperator", "name", "operator is outside the pinned binary Call grammar admitted here")
    name_start, name_end, _ = _name_span(api, ref, node, name)
    children = api.children(ref)
    if len(children) != 2:
        _fail(api, ref, "MalformedBinaryCall", "children", "binary operator Call must own exactly a left and right operand")
    left_ref, right_ref = children
    start, end = api.span(ref)
    left_start, left_end = api.span(left_ref)
    right_start, right_end = api.span(right_ref)
    if (
        start != left_start
        or end != right_end
        or not left_end <= name_start < name_end <= right_start
        or not _trivia(api.source[left_end:name_start])
        or not _trivia(api.source[name_end:right_start])
    ):
        _fail(api, ref, "UnsupportedOperatorCorridor", "span", "binary operands and operator must form one ordered source corridor")
    mapped_left = api.map_node(left_ref)
    mapped_right = api.map_node(right_ref)
    return api.object(ref, "Call", {
        **api.base_values(
            ref,
            name_size=_name_size(name),
            name_location=api.location(name_start),
            location_start=start,
            end_location=mapped_right.values.get("end_location"),
        ),
        "obj": mapped_left,
        "name": name,
        "args": api.sequence("Array(ASTNode)", [mapped_right]),
        "block": None,
        "block_arg": None,
        "named_args": None,
        "global": False,
        "expansion": False,
        "args_in_brackets": False,
        "has_parentheses": False,
    })


def _map_direct_call(api: Any, ref: Any, *, parenthesized: bool) -> Any:
    node = api.node(ref)
    api.neutral(ref, except_fields=("name", "name_span", "call_form"))
    name = node["name"]
    _simple_method_name(api, ref, name)
    name_start, name_end, _ = _name_span(api, ref, node, name)
    start, end = api.span(ref)
    if start != name_start:
        _fail(api, ref, "MalformedDirectCall", "span", "direct call must start at its method-name token")
    args = api.children(ref)
    if parenthesized:
        if end <= name_end + 1 or api.source[name_end:name_end + 1] != b"(":
            _fail(api, ref, "MalformedParenthesizedDirectCall", "span", "direct parenthesized call must open immediately after its name")
        close = end - 1
        if api.source[close:end] != b")":
            _fail(api, ref, "MalformedParenthesizedDirectCall", "span", "direct parenthesized call must end at its closing parenthesis")
        _argument_corridor(api, ref, args, name_end + 1, close)
        end_location = api.location(close)
    else:
        if not args or end != api.span(args[-1])[1]:
            _fail(api, ref, "MalformedImplicitCall", "children", "implicit-argument call must end at a nonempty final argument")
        first_start, _ = api.span(args[0])
        if first_start <= name_end or not _space_only(api.source[name_end:first_start], nonempty=True):
            _fail(api, ref, "UnsupportedImplicitCallCorridor", "span", "implicit arguments must follow the method name across source spaces")
        previous_end = api.span(args[0])[1]
        for arg_ref in args[1:]:
            arg_start, arg_end = api.span(arg_ref)
            if not previous_end <= arg_start < arg_end or not _comma_gap(api.source[previous_end:arg_start]):
                _fail(api, ref, "UnsupportedImplicitCallArguments", "children", "implicit positional arguments must use ordered comma-separated source spans")
            previous_end = arg_end
        end_location = api.map_node(args[-1]).values.get("end_location")
        if end_location is None:
            end_location = api.location(name_end - 1)

    named_call = api.named_call(ref)
    if named_call is None:
        mapped_args = [api.map_node(arg) for arg in args]
        mapped_named_args = None
    else:
        source_order = tuple(named_call.positional_refs) + tuple(
            item.ref for item in named_call.named_arguments
        )
        if (
            not parenthesized
            or tuple(args) != source_order
            or named_call.receiver_ref is not None
            or named_call.name != name
            or named_call.call_span != (start, end)
        ):
            _fail(api, ref, "NamedCallPlanMismatch", "children", "named-call plan differs from the authenticated direct Call")
        mapped_args = [api.map_node(arg) for arg in named_call.positional_refs]
        mapped_named_args = api.sequence(
            "Array(NamedArgument)?",
            [api.map_node(item.ref) for item in named_call.named_arguments],
        )
    return api.object(ref, "Call", {
        **api.base_values(
            ref,
            name_size=_name_size(name),
            name_location=api.location(name_start),
            location_start=start,
            end_location=end_location,
        ),
        "obj": None,
        "name": name,
        "args": api.sequence("Array(ASTNode)", mapped_args),
        "block": None,
        "block_arg": None,
        "named_args": mapped_named_args,
        "global": False,
        "expansion": False,
        "args_in_brackets": False,
        "has_parentheses": parenthesized,
    })


def _map_index_write(api: Any, ref: Any) -> Any:
    node = api.node(ref)
    api.neutral(ref, except_fields=("name", "name_span", "call_form"))
    if node["name"] != "[]=" or node["call_form"] != "IndexWrite":
        _fail(api, ref, "MalformedIndexWrite", "call_form", "indexed write must retain the explicit []= IndexWrite form")
    children = api.children(ref)
    if len(children) != 3:
        _fail(api, ref, "MalformedIndexWrite", "children", "indexed write must own receiver, index, and assigned value")
    receiver_ref, index_ref, value_ref = children
    start, end = api.span(ref)
    receiver_start, receiver_end = api.span(receiver_ref)
    index_start, index_end = api.span(index_ref)
    value_start, value_end = api.span(value_ref)
    name_start, name_end = _source_range(api, ref, "name_span", node["name_span"], allow_empty=True)
    if (
        receiver_start != start
        or name_start != name_end
        or name_start != receiver_end
        or api.source[name_start:name_start + 1] != b"["
        or not _space_only(api.source[name_start + 1:index_start])
    ):
        _fail(api, ref, "UnsupportedIndexWriteReceiver", "name_span", "indexed write must place one bracketed index immediately after its receiver")
    close = api.source.find(b"]", index_end, value_start)
    if (
        close < index_end
        or not _space_only(api.source[index_end:close])
        or api.source[close:value_start] != b"] = "
        or value_end != end
    ):
        _fail(api, ref, "UnsupportedIndexWriteCorridor", "span", "indexed write must use exact `receiver[index] = value` source corridors")

    mapped_receiver = api.map_node(receiver_ref)
    mapped_index = api.map_node(index_ref)
    mapped_value = api.map_node(value_ref)
    return api.object(ref, "Call", {
        **api.base_values(
            ref,
            name_size=0,
            name_location=api.location(name_start),
            location_start=start,
            end_location=mapped_value.values.get("end_location"),
        ),
        "obj": mapped_receiver,
        "name": "[]=",
        "args": api.sequence("Array(ASTNode)", [mapped_index, mapped_value]),
        "block": None,
        "block_arg": None,
        "named_args": None,
        "global": False,
        "expansion": False,
        "args_in_brackets": True,
        "has_parentheses": False,
    })


def _map_call(api: Any, ref: Any) -> Any:
    form = api.node(ref)["call_form"]
    if form in {"Receiver", "ReceiverParenthesized"}:
        return _map_receiver_call(api, ref)
    if form == "Operator":
        return _map_operator_call(api, ref)
    if form == "ImplicitArguments":
        return _map_direct_call(api, ref, parenthesized=False)
    if form == "ParenthesizedDirect":
        return _map_direct_call(api, ref, parenthesized=True)
    if form == "IndexWrite":
        return _map_index_write(api, ref)
    _fail(api, ref, "UnsupportedCallForm", "call_form", "call form is outside this constructor-owned source slice")


def _map_named_argument(api: Any, ref: Any) -> Any:
    projection = api.named_argument(ref)
    if projection is None:
        _fail(api, ref, "UnownedNamedArgument", "kind", "NamedArgument is outside the authenticated named-call plan")
    node = api.node(ref)
    api.neutral(ref, except_fields=("name", "name_span"))
    children = api.children(ref)
    if (
        node.get("name") != projection.name
        or len(children) != 1
        or children[0] != projection.value_ref
        or api.span(ref) != projection.full_span
        or api.span(children[0]) != projection.value_span
    ):
        _fail(api, ref, "NamedArgumentPlanMismatch", "children", "NamedArgument shape differs from its authenticated source occurrence")
    try:
        expected_key = projection.name.encode("ascii")
    except UnicodeEncodeError:
        _fail(api, ref, "UnsupportedNamedArgumentName", "name", "named argument keys must use the admitted ASCII identifier domain")
    if api.source[projection.key_span[0]:projection.key_span[1]] != expected_key:
        _fail(api, ref, "NamedArgumentNameSourceMismatch", "name_span", "named argument name differs from its exact source key")
    value = api.map_node(children[0])
    return api.object(ref, "NamedArgument", {
        **api.base_values(ref),
        "name": projection.name,
        "value": value,
    })


def _closed_end(api: Any, ref: Any) -> tuple[int, int]:
    value = api.node(ref)["end_span"]
    start, end = _source_range(api, ref, "end_span", value)
    if api.source[start:end] != b"end" or api.span(ref)[1] != end:
        _fail(api, ref, "UnownedBlockEnd", "end_span", "block end_span must own the exact final end keyword")
    return start, end


def _map_block(api: Any, ref: Any) -> Any:
    node = api.node(ref)
    api.neutral(ref, except_fields=("end_span", "header_span"), allow_block_parameters=True)
    children = api.children(ref)
    if len(children) != 1:
        _fail(api, ref, "UnsupportedBlockBody", "children", "only one authored body expression is admitted in a do block")
    parameters = node["block_parameters"]
    if type(parameters) is not list or len(parameters) != 1:
        _fail(api, ref, "UnsupportedBlockParameters", "block_parameters", "only one simple named block parameter is admitted")
    parameter = parameters[0]
    if type(parameter) is not dict or set(parameter) != {"name", "name_span"}:
        _fail(api, ref, "MalformedBlockParameter", "block_parameters", "block parameter metadata must contain exactly name and name_span")
    name = parameter["name"]
    if type(name) is not str or not name:
        _fail(api, ref, "MalformedBlockParameter", "block_parameters", "block parameter name must be nonempty text")
    name_bytes = api.ascii_bytes(name, ref, "block_parameters")
    if not _LOCAL_IDENTIFIER.fullmatch(name_bytes):
        _fail(api, ref, "UnsupportedBlockParameter", "block_parameters", "only a simple ASCII local identifier is admitted")
    name_start, name_end = _source_range(api, ref, "block_parameters.name_span", parameter["name_span"])
    header_start, header_end = _source_range(api, ref, "header_span", node["header_span"])
    start, end = api.span(ref)
    body_start, body_end = api.span(children[0])
    end_start, end_end = _closed_end(api, ref)
    expected_header = b"|" + name_bytes + b"|"
    if (
        api.source[name_start:name_end] != name_bytes
        or name_start != header_start + 1
        or name_end != header_end - 1
        or api.source[header_start:header_end] != expected_header
        or api.source[start:start + 2] != b"do"
        or api.source[start:start + 3] != b"do "
        or header_start != start + 3
        or end_start != end - 3
        or end_end != end
        or not _trivia(api.source[header_end:body_start])
        or b"\n" not in api.source[header_end:body_start]
        or not _trivia(api.source[body_end:end_start])
        or b"\n" not in api.source[body_end:end_start]
    ):
        _fail(api, ref, "UnsupportedBlockSourceForm", "span", "do block must have one exact named parameter, one separated body, and its final end token")

    body = api.map_node(children[0])
    argument = api.object(ref, "Var", {
        **api.base_values(
            ref,
            name_size=len(name_bytes),
            location_start=name_start,
            end_location=None,
        ),
        "name": name,
    })
    api.record_generated("Crystal::Var", f"Block.args[a0:{ref.slot}:0]", (ref,))
    return api.object(ref, "Block", {
        **api.base_values(
            ref,
            location_start=start,
            location_end=end - 1,
        ),
        "args": api.sequence("Array(Var)", [argument]),
        "body": body,
        "call": None,
        "splat_index": None,
        "unpacks": None,
    })


def _map_call_with_block(api: Any, ref: Any) -> Any:
    api.neutral(ref)
    children = api.children(ref)
    if len(children) != 2 or any(api.node(child)["kind"] not in {"Call", "Block"} for child in children):
        _fail(api, ref, "MalformedCallWithBlock", "children", "CallWithBlock must own one Call followed by one Block")
    call_ref, block_ref = children
    if api.node(call_ref)["kind"] != "Call" or api.node(block_ref)["kind"] != "Block":
        _fail(api, ref, "MalformedCallWithBlock", "children", "CallWithBlock child order must be Call then Block")
    call_node = api.node(call_ref)
    if call_node["call_form"] != "Receiver":
        _fail(api, ref, "UnsupportedBlockCallForm", "children", "only a simple receiver call can own this do block")
    call_start, call_end = api.span(call_ref)
    block_start, block_end = api.span(block_ref)
    start, end = api.span(ref)
    if (
        start != call_start
        or end != block_end
        or block_start < call_end
        or not _space_only(api.source[call_end:block_start], nonempty=True)
    ):
        _fail(api, ref, "UnsupportedCallBlockCorridor", "span", "receiver Call and do block must form one source expression separated only by spaces")
    call = api.map_node(call_ref)
    block = api.map_node(block_ref)
    if call.values.get("block") is not None or block.values.get("call") is not None:
        _fail(api, ref, "AliasedCallBlock", "children", "one source block can be attached to only one source Call")
    call.values["block"] = block
    call.values["end_location"] = block.values.get("end_location")
    block.values["call"] = call
    return call


def map_node(ctx: Any, ref: Any, api: Any) -> Any:
    del ctx
    kind = api.node(ref)["kind"]
    if kind == "Call":
        return _map_call(api, ref)
    if kind == "Block":
        return _map_block(api, ref)
    if kind == "CallWithBlock":
        return _map_call_with_block(api, ref)
    if kind == "NamedArgument":
        return _map_named_argument(api, ref)
    _fail(api, ref, "ConstructorMappingNotImplemented", "kind", f"no call-family mapping is admitted for {kind!r}")
