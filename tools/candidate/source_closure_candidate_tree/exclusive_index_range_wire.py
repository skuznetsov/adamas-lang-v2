"""Source and owner checks for the bounded V5 exclusive-index-range node."""
from __future__ import annotations

import importlib.util
from pathlib import Path
import sys
from typing import Any


class ExclusiveIndexRangeWireError(ValueError):
    """A transported RangeLiteral violates its source or owner contract."""


_SOURCE_VALIDATORS: dict[str, Any] = {}


def _load_source_validator(module_name: str, filename: str) -> Any:
    module = _SOURCE_VALIDATORS.get(module_name)
    if module is not None:
        return module
    path = Path(__file__).with_name(filename)
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise ExclusiveIndexRangeWireError(f"fixed {filename} source validator cannot be loaded")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(module_name, None)
        raise
    _SOURCE_VALIDATORS[module_name] = module
    return module


def _source_index(source: bytes) -> Any:
    module = _load_source_validator(
        "_adamas_exclusive_index_range_named_call_source_index",
        "named_call_arguments_validation.py",
    )
    source_index = getattr(module, "_SourceIndex", None)
    if not callable(source_index):
        _fail("fixed named-call source index has no tokenizer")
    try:
        return source_index(source)
    except Exception as error:
        raise ExclusiveIndexRangeWireError(
            f"RangeLiteral source cannot be indexed unambiguously: {error}"
        ) from error


def _method_source_helpers() -> tuple[Any, Any, Any]:
    attached = _load_source_validator(
        "_adamas_exclusive_index_range_attached_block_source_helpers",
        "attached_block_named_call_validation.py",
    )
    signature = _load_source_validator(
        "_adamas_exclusive_index_range_method_signature_source_validation",
        "method_signature_source_validation.py",
    )
    scope_pairs = getattr(attached, "_scope_pairs", None)
    statement_ranges = getattr(attached, "_statement_ranges", None)
    validate_signature = getattr(signature, "validate_method_signature_corridor", None)
    if not callable(scope_pairs) or not callable(statement_ranges) or not callable(validate_signature):
        _fail("fixed MethodBody/MethodSignature source validators have no required entry point")
    return scope_pairs, statement_ranges, validate_signature


_NEUTRAL: dict[str, Any] = {
    "value": None,
    "call_form": None,
    "name_span": None,
    "path_is_absolute": False,
    "is_struct": False,
    "is_abstract": False,
    "visibility": None,
    "end_span": None,
    "integer_literal": None,
    "header_span": None,
    "block_parameters": [],
}


def _fail(message: str) -> None:
    raise ExclusiveIndexRangeWireError(message)


def _neutral(node: dict[str, Any], *, allowed: tuple[str, ...] = ()) -> None:
    allowed_fields = set(allowed)
    for field, expected in _NEUTRAL.items():
        if field not in allowed_fields and node.get(field) != expected:
            _fail(f"{node.get('kind')} carries unrelated {field} metadata")


def _span(spans: list[tuple[int, int]], index: int, source: bytes, label: str) -> tuple[int, int]:
    if type(index) is not int or not 0 <= index < len(spans):
        _fail(f"{label} references a node outside the arena")
    start, end = spans[index]
    if type(start) is not int or type(end) is not int or not 0 <= start <= end <= len(source):
        _fail(f"{label} has an invalid source span")
    return start, end


def _name_bytes(node: dict[str, Any], span: tuple[int, int], source: bytes, label: str) -> str:
    name = node.get("name")
    if type(name) is not str or not name or name == "_":
        _fail(f"{label} must be a named local identifier (discard `_` is excluded)")
    try:
        spelling = name.encode("utf-8", "strict")
    except UnicodeEncodeError:
        _fail(f"{label} name is not valid UTF-8")
    if span[1] - span[0] != len(spelling) or source[span[0]:span[1]] != spelling:
        _fail(f"{label} span must own its exact source spelling")
    if not _identifier_spelling(name):
        _fail(f"{label} is outside ordinary identifier spelling")
    return name


def _identifier_spelling(name: str) -> bool:
    if not name or name == "_":
        return False
    chars = list(name)
    suffix = chars[-1] in "?!"
    content = chars[:-1] if suffix else chars
    if not content:
        return False
    first = content[0]
    if not (first == "_" or first.islower() or ord(first) > 0x9F):
        return False
    for char in content[1:]:
        codepoint = ord(char)
        if codepoint > 0x9F or char == "_" or char.isalpha() or char.isdigit():
            continue
        return False
    return True


def _name_span(node: dict[str, Any], source: bytes, label: str) -> tuple[int, int]:
    value = node.get("name_span")
    if type(value) is not dict or set(value) != {"revision_ref", "start_byte", "end_byte"}:
        _fail(f"{label} must carry one exact name span")
    start, end = value.get("start_byte"), value.get("end_byte")
    if value.get("revision_ref") != "r0" or type(start) is not int or type(end) is not int or not 0 <= start <= end <= len(source):
        _fail(f"{label} name span is invalid")
    return start, end


def _skip_trivia(source: bytes, start: int, finish: int) -> int | None:
    """Mirror the parser's complete syntax-trivia corridor (no semicolons)."""
    if start > finish:
        return None
    cursor = start
    while cursor < finish:
        byte = source[cursor]
        if byte in (0x20, 0x09, 0x0A):
            cursor += 1
        elif byte == 0x0D:
            if cursor + 1 >= finish or source[cursor + 1] != 0x0A:
                return None
            cursor += 2
        elif byte == 0x23:
            cursor += 1
            while cursor < finish and source[cursor] != 0x0A:
                cursor += 1
            if cursor == finish:
                return None
        else:
            return cursor
    return cursor


def _skip_horizontal(source: bytes, start: int, finish: int) -> int | None:
    if start > finish:
        return None
    cursor = start
    while cursor < finish and source[cursor] in (0x20, 0x09):
        cursor += 1
    return cursor


def _parents(child_slots: list[list[int]], count: int) -> tuple[list[int], list[int]]:
    parents = [-1] * count
    slots = [-1] * count
    for parent, children in enumerate(child_slots):
        for slot, child in enumerate(children):
            if type(child) is not int or not 0 <= child < count or parents[child] != -1:
                _fail("RangeLiteral parent map is not a tree")
            parents[child] = parent
            slots[child] = slot
    return parents, slots


def _ordinary_call_argument(node: dict[str, Any], slot: int, child_count: int) -> bool:
    form = node.get("call_form")
    if node.get("kind") != "Call":
        return False
    if form == "ParenthesizedDirect":
        return 0 <= slot < child_count
    if form == "ReceiverParenthesized":
        return 1 <= slot < child_count
    if form == "ImplicitArguments":
        return slot == 0 and child_count == 1
    return False


def _validate_parenthesized_argument_source(
    *,
    argument_children: list[int],
    opening: int,
    closing: int,
    spans: list[tuple[int, int]],
    source: bytes,
) -> None:
    """Authenticate the full ordered argument list and each source separator."""
    if not argument_children:
        _fail("RangeLiteral parenthesized Call must own at least one argument")

    previous_end = opening + 1
    for ordinal, argument_index in enumerate(argument_children):
        argument_start, argument_end = _span(spans, argument_index, source, "Call argument")
        if not opening < argument_start <= argument_end <= closing:
            _fail("Parenthesized Call argument must lie within its delimiters")
        trivia_or_comma = _skip_trivia(source, previous_end, argument_start)
        if trivia_or_comma is None:
            _fail("Parenthesized Call argument gap has malformed trivia")
        if ordinal == 0:
            if trivia_or_comma != argument_start:
                _fail("Parenthesized Call has unowned bytes before its first argument")
        else:
            if trivia_or_comma >= argument_start or source[trivia_or_comma:trivia_or_comma + 1] != b",":
                _fail("Parenthesized Call arguments require one source-owned comma")
            if _skip_trivia(source, trivia_or_comma + 1, argument_start) != argument_start:
                _fail("Parenthesized Call comma must separate adjacent ordered arguments")
        previous_end = argument_end

    closing_gap = _skip_trivia(source, previous_end, closing)
    if closing_gap != closing:
        _fail("Parenthesized Call has unowned bytes after its final argument")


def _validate_call_owner_source(
    call_index: int,
    child_index: int,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    spans: list[tuple[int, int]],
    source: bytes,
) -> None:
    call = nodes[call_index]
    if call.get("kind") != "Call" or type(call.get("name")) is not str or not call.get("name"):
        _fail("RangeLiteral argument corridor requires named Call owners")
    _neutral(call, allowed=("name", "call_form", "name_span"))
    name_span = _name_span(call, source, "Call")
    try:
        name_bytes = call["name"].encode("utf-8", "strict")
    except UnicodeEncodeError:
        _fail("Call name is not valid UTF-8")
    if name_span[1] - name_span[0] != len(name_bytes) or source[name_span[0]:name_span[1]] != name_bytes:
        _fail("Call name span must own its exact source spelling")
    call_span = _span(spans, call_index, source, "Call")
    child_span = _span(spans, child_index, source, "Call argument")
    children = child_slots[call_index]
    slot = children.index(child_index)
    form = call.get("call_form")

    if form == "ParenthesizedDirect":
        if call_span[0] != name_span[0] or source[call_span[1] - 1:call_span[1]] != b")":
            _fail("ParenthesizedDirect Call span must begin at its name and end at `)`")
        opening = _skip_trivia(source, name_span[1], call_span[1] - 1)
        if opening is None or opening >= call_span[1] - 1 or source[opening:opening + 1] != b"(":
            _fail("ParenthesizedDirect Call must own an opening `(`")
        argument_children = children
        if child_index not in argument_children:
            _fail("ParenthesizedDirect RangeLiteral owner is not an ordered argument")
        _validate_parenthesized_argument_source(
            argument_children=argument_children,
            opening=opening,
            closing=call_span[1] - 1,
            spans=spans,
            source=source,
        )
        return

    if form == "ReceiverParenthesized":
        if len(children) < 2 or slot < 1 or call_span[0] != _span(spans, children[0], source, "Call receiver")[0] or source[call_span[1] - 1:call_span[1]] != b")":
            _fail("ReceiverParenthesized Call must own a receiver, argument, and closing `)`")
        receiver_span = _span(spans, children[0], source, "Call receiver")
        dot = _skip_trivia(source, receiver_span[1], name_span[0])
        if dot is None or dot >= name_span[0] or source[dot:dot + 1] != b".":
            _fail("ReceiverParenthesized Call must own its receiver dot")
        if _skip_trivia(source, dot + 1, name_span[0]) != name_span[0]:
            _fail("ReceiverParenthesized Call receiver/name gap is invalid")
        opening = _skip_trivia(source, name_span[1], call_span[1] - 1)
        if opening is None or opening >= call_span[1] - 1 or source[opening:opening + 1] != b"(":
            _fail("ReceiverParenthesized Call must own an opening `(`")
        argument_children = children[1:]
        if child_index not in argument_children:
            _fail("ReceiverParenthesized RangeLiteral owner is not an ordered argument")
        _validate_parenthesized_argument_source(
            argument_children=argument_children,
            opening=opening,
            closing=call_span[1] - 1,
            spans=spans,
            source=source,
        )
        return

    if form == "ImplicitArguments":
        if children != [child_index] or call_span[0] != name_span[0] or call_span[1] != child_span[1]:
            _fail("ImplicitArguments Call must own exactly its one source argument")
        if _skip_horizontal(source, name_span[1], child_span[0]) != child_span[0]:
            _fail("ImplicitArguments Call requires a horizontal argument gap")
        return

    _fail("RangeLiteral Call corridor does not use an admitted ordinary argument form")


def _statement_root(
    index_read: int,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    parents: list[int],
    parent_slots: list[int],
    spans: list[tuple[int, int]],
    source: bytes,
) -> tuple[int, int]:
    current = index_read
    while True:
        parent = parents[current]
        if parent < 0:
            _fail("RangeLiteral IndexRead has no MethodBody statement owner")
        parent_node = nodes[parent]
        if parent_node.get("kind") == "MethodBody" and child_slots[parent] == [current]:
            return parent, current
        if parent_node.get("kind") == "Expressions":
            body = parents[parent]
            if body >= 0 and nodes[body].get("kind") == "MethodBody" and child_slots[body] == [parent]:
                return body, current
        if not _ordinary_call_argument(parent_node, parent_slots[current], len(child_slots[parent])):
            _fail("RangeLiteral must climb ordinary Call argument slots to a direct MethodBody statement")
        _validate_call_owner_source(parent, current, nodes, child_slots, spans, source)
        current = parent


def _direct_statements(
    body: int,
    method: int,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    spans: list[tuple[int, int]],
    source: bytes,
    source_index: Any,
) -> list[int]:
    """Return body statements only after binding them to tokenized source rows."""
    if nodes[body].get("kind") != "MethodBody" or len(child_slots[body]) != 1:
        _fail("RangeLiteral owner MethodBody must contain one direct body root")
    method_start, method_end = _span(spans, method, source, "MethodDef")
    end_span = nodes[method].get("end_span")
    if type(end_span) is not dict:
        _fail("RangeLiteral MethodDef must own its source end token")
    end_start, end_finish = end_span.get("start_byte"), end_span.get("end_byte")
    def_indices = [
        index for index, token in enumerate(source_index.tokens)
        if token.text == b"def" and token.start == method_start and not source_index._member_token(index)
    ]
    if len(def_indices) != 1:
        _fail("RangeLiteral MethodDef has no unique tokenized `def` owner")
    try:
        body_start_index = source_index._method_body_start(def_indices[0])
        body_end_index = (
            source_index._method_body_end(body_start_index)
            if body_start_index is not None else None
        )
    except Exception as error:
        raise ExclusiveIndexRangeWireError(
            f"RangeLiteral MethodBody source boundary is ambiguous: {error}"
        ) from error
    if (body_start_index is None or body_end_index is None or
            body_end_index <= body_start_index or body_end_index >= len(source_index.tokens)):
        _fail("RangeLiteral MethodBody has no complete tokenized source boundary")
    body_start_token = source_index.tokens[body_start_index]
    end_token = source_index.tokens[body_end_index]
    if (end_token.text != b"end" or (end_start, end_finish) != (end_token.start, end_token.end) or
            method_end != end_token.end):
        _fail("RangeLiteral MethodDef end does not match the tokenized body owner")
    body_start = body_start_token.start
    body_end = source_index.tokens[body_end_index - 1].end
    body_span = _span(spans, body, source, "MethodBody")
    if body_span != (body_start, body_end):
        _fail("RangeLiteral MethodBody span must cover its exact tokenized source body")

    scope_pairs, statement_ranges, _ = _method_source_helpers()
    try:
        expected_ranges = statement_ranges(
            source_index, body_start, body_end, scope_pairs(source_index),
        )
    except Exception as error:
        raise ExclusiveIndexRangeWireError(
            f"RangeLiteral direct MethodBody statements are ambiguous: {error}"
        ) from error
    root = child_slots[body][0]
    if nodes[root].get("kind") == "Expressions":
        if _span(spans, root, source, "MethodBody Expressions") != body_span:
            _fail("RangeLiteral sole Expressions wrapper must cover the exact source body")
        statements = child_slots[root]
    else:
        statements = [root]
    actual_ranges = [_span(spans, statement, source, "MethodBody statement") for statement in statements]
    if actual_ranges != expected_ranges:
        _fail("RangeLiteral MethodBody children must match ordered tokenized direct statements")
    return statements


def _simple_assignment_target(
    index: int,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    spans: list[tuple[int, int]],
    source: bytes,
) -> str | None:
    node = nodes[index]
    children = child_slots[index]
    if node.get("kind") != "Assign" or len(children) != 2:
        return None
    target_index, value_index = children
    target = nodes[target_index]
    if target.get("kind") != "Var" or child_slots[target_index]:
        return None
    if target.get("name") == "_":
        return None
    target_span = _span(spans, target_index, source, "Assign target")
    target_name = _name_bytes(target, target_span, source, "Assign target")
    value_span = _span(spans, value_index, source, "Assign value")
    assign_span = _span(spans, index, source, "Assign")
    if assign_span != (target_span[0], value_span[1]):
        return None
    equals = _skip_horizontal(source, target_span[1], value_span[0])
    if equals is None or equals >= value_span[0] or source[equals:equals + 1] != b"=":
        return None
    if source[equals + 1:equals + 2] in (b"=", b">", b"~"):
        return None
    if _skip_horizontal(source, equals + 1, value_span[0]) != value_span[0]:
        return None
    return target_name


def _parameter_names(
    method_index: int,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    spans: list[tuple[int, int]],
    source: bytes,
    source_index: Any,
) -> set[str]:
    method_children = child_slots[method_index]
    if len(method_children) != 3:
        _fail("RangeLiteral receiver method has no unique signature slot")
    signature_index = method_children[1]
    wire_nodes = []
    for index, node in enumerate(nodes):
        row = dict(node)
        row["ref"] = {"arena_ref": "a0", "slot": index}
        row["children"] = [
            {"arena_ref": "a0", "slot": child}
            for child in child_slots[index]
        ]
        wire_nodes.append(row)
    method_span = _span(spans, method_index, source, "MethodDef")
    method_def_indices = [
        index for index, token in enumerate(source_index.tokens)
        if token.text == b"def" and token.start == method_span[0] and not source_index._member_token(index)
    ]
    if len(method_def_indices) != 1:
        _fail("RangeLiteral receiver method has no unique source `def` token")
    method_name_span = _name_span(nodes[method_index], source, "MethodDef")
    validate_signature = _method_source_helpers()[2]
    try:
        facts = validate_signature(
            source_index,
            wire_nodes,
            child_slots,
            spans,
            signature_index,
            method_def_indices[0],
            {"start_byte": method_name_span[0], "end_byte": method_name_span[1]},
        )
    except Exception as error:
        raise ExclusiveIndexRangeWireError(
            f"RangeLiteral endpoint parameters are not bound by the source MethodSignature: {error}"
        ) from error
    # The source validator omits names for keyword separators while retaining
    # one kind entry per formal segment. Its parameter_names tuple is already
    # restricted to source-authenticated identifier binders.
    return {name for name in facts["parameter_names"] if name != "_"}


def _receiver_method_owner(
    body: int,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    parents: list[int],
    spans: list[tuple[int, int]],
    source: bytes,
) -> int:
    method = parents[body]
    if method < 0 or nodes[method].get("kind") != "MethodDef":
        _fail("RangeLiteral must be inside a MethodDef")
    method_children = child_slots[method]
    if len(method_children) != 3 or method_children[2] != body:
        _fail("RangeLiteral requires a receiver-bearing MethodDef body")
    receiver, signature, _ = method_children
    if nodes[receiver].get("kind") != "MethodSelfReceiver" or nodes[signature].get("kind") != "MethodSignature":
        _fail("RangeLiteral requires a receiver-qualified self MethodDef")
    receiver_span = _span(spans, receiver, source, "MethodSelfReceiver")
    if source[receiver_span[0]:receiver_span[1]] != b"self" or nodes[receiver].get("value") != "self":
        _fail("RangeLiteral MethodSelfReceiver must be source-owned `self`")

    method_span = _span(spans, method, source, "MethodDef")
    method_name_span = _name_span(nodes[method], source, "MethodDef")
    method_name = nodes[method].get("name")
    if type(method_name) is not str or not method_name:
        _fail("RangeLiteral MethodDef requires a named method")
    try:
        method_name_bytes = method_name.encode("utf-8", "strict")
    except UnicodeEncodeError:
        _fail("MethodDef name is not valid UTF-8")
    if source[method_name_span[0]:method_name_span[1]] != method_name_bytes or method_name_span[1] - method_name_span[0] != len(method_name_bytes):
        _fail("MethodDef name span must own its exact spelling")
    if source[method_span[0]:method_span[0] + 3] != b"def":
        _fail("RangeLiteral MethodDef must own its `def` keyword")
    method_name_span = _name_span(nodes[method], source, "MethodDef")
    signature_span = _span(spans, signature, source, "MethodSignature")
    if _skip_horizontal(source, method_span[0] + 3, receiver_span[0]) != receiver_span[0]:
        _fail("RangeLiteral MethodDef `def`/receiver gap must be horizontal")
    dot = _skip_horizontal(source, receiver_span[1], method_name_span[0])
    if dot is None or dot >= method_name_span[0] or source[dot:dot + 1] != b"." or _skip_horizontal(source, dot + 1, method_name_span[0]) != method_name_span[0]:
        _fail("RangeLiteral MethodDef must own `self.method` receiver syntax")
    if signature_span[0] < method_name_span[1] or _skip_trivia(source, method_name_span[1], signature_span[0]) != signature_span[0]:
        _fail("RangeLiteral MethodDef signature must follow its source-owned method name")
    end_span_value = nodes[method].get("end_span")
    if type(end_span_value) is not dict:
        _fail("RangeLiteral MethodDef must own an exact `end` span")
    end_start, end_end = end_span_value.get("start_byte"), end_span_value.get("end_byte")
    if type(end_start) is not int or type(end_end) is not int or end_start < 0 or end_end > len(source) or end_end - end_start != 3 or source[end_start:end_end] != b"end" or method_span[1] != end_end:
        _fail("RangeLiteral MethodDef end span must own exact `end` bytes")

    member = parents[method]
    member_child = method
    if member < 0:
        _fail("RangeLiteral receiver method has no nominal member owner")
    if nodes[member].get("kind") == "VisibilityModifier":
        wrapper = nodes[member]
        if child_slots[member] != [method] or wrapper.get("visibility") not in ("Private", "Protected"):
            _fail("RangeLiteral visibility wrapper must own exactly its receiver method")
        wrapper_span = _span(spans, member, source, "VisibilityModifier")
        keyword = b"private" if wrapper.get("visibility") == "Private" else b"protected"
        if source[wrapper_span[0]:wrapper_span[0] + len(keyword)] != keyword or wrapper_span[1] != method_span[1]:
            _fail("RangeLiteral visibility wrapper must match its source keyword and method end")
        if _skip_horizontal(source, wrapper_span[0] + len(keyword), method_span[0]) != method_span[0]:
            _fail("RangeLiteral visibility wrapper allows only a horizontal method gap")
        member_child = member
        member = parents[member]
    if member < 0 or nodes[member].get("kind") != "NominalBody" or member_child not in child_slots[member]:
        _fail("RangeLiteral receiver method must be a direct nominal-body member")
    owner = parents[member]
    if owner < 0 or nodes[owner].get("kind") not in ("ModuleDef", "ClassDef") or not child_slots[owner] or child_slots[owner][-1] != member:
        _fail("RangeLiteral receiver method requires a final ModuleDef/ClassDef NominalBody")
    return method


def _validate_one(
    range_index: int,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    spans: list[tuple[int, int]],
    source: bytes,
    parents: list[int],
    parent_slots: list[int],
) -> None:
    node = nodes[range_index]
    _neutral(node, allowed=("value",))
    if node.get("value") != "..." or node.get("name") is not None or len(child_slots[range_index]) != 2:
        _fail("RangeLiteral requires exactly two ordered Var endpoints and value `...`")
    lower_index, upper_index = child_slots[range_index]
    endpoint_names = []
    for endpoint_index in (lower_index, upper_index):
        endpoint = nodes[endpoint_index]
        _neutral(endpoint, allowed=("name",))
        if endpoint.get("kind") != "Var" or child_slots[endpoint_index]:
            _fail("RangeLiteral endpoints must be leaf Var nodes")
        endpoint_names.append(_name_bytes(endpoint, _span(spans, endpoint_index, source, "RangeLiteral endpoint"), source, "RangeLiteral endpoint"))
    lower_start, lower_end = _span(spans, lower_index, source, "RangeLiteral lower endpoint")
    upper_start, upper_end = _span(spans, upper_index, source, "RangeLiteral upper endpoint")
    range_start, range_end = _span(spans, range_index, source, "RangeLiteral")
    if range_start != lower_start or range_end != upper_end or lower_end + 3 != upper_start or source[lower_end:upper_start] != b"...":
        _fail("RangeLiteral must own one contiguous source-authenticated exclusive `...` delimiter")

    index_read = parents[range_index]
    if index_read < 0 or nodes[index_read].get("kind") != "Call" or nodes[index_read].get("call_form") != "IndexRead":
        _fail("RangeLiteral must be child slot 1 of an ordinary IndexRead")
    _neutral(nodes[index_read], allowed=("name", "call_form", "name_span"))
    index_children = child_slots[index_read]
    if len(index_children) != 2 or index_children[1] != range_index:
        _fail("RangeLiteral must occupy the index slot of a two-child IndexRead")
    receiver = nodes[index_children[0]]
    _neutral(receiver, allowed=("name",))
    if receiver.get("kind") != "Var" or child_slots[index_children[0]]:
        _fail("RangeLiteral IndexRead receiver must be a leaf Var")
    receiver_span = _span(spans, index_children[0], source, "IndexRead receiver")
    _name_bytes(receiver, receiver_span, source, "IndexRead receiver")
    read_span = _span(spans, index_read, source, "IndexRead")
    name_span = _name_span(nodes[index_read], source, "IndexRead")
    if nodes[index_read].get("name") != "[]" or name_span[0] != name_span[1] or name_span[0] != receiver_span[1] or source[name_span[0]:name_span[0] + 1] != b"[":
        _fail("IndexRead must own its exact opening bracket and empty name span")
    closing = read_span[1] - 1
    if read_span[0] != receiver_span[0] or closing <= name_span[0] + 1 or source[closing:closing + 1] != b"]" or source[closing + 1:closing + 2] == b"?":
        _fail("RangeLiteral IndexRead must be an ordinary bracket read without a safe suffix")
    if _skip_trivia(source, name_span[1] + 1, lower_start) != lower_start or _skip_trivia(source, upper_end, closing) != closing:
        _fail("IndexRead range slot contains non-trivia bytes around the range")

    source_index = _source_index(source)
    body, statement_root = _statement_root(index_read, nodes, child_slots, parents, parent_slots, spans, source)
    method = _receiver_method_owner(body, nodes, child_slots, parents, spans, source)
    statements = _direct_statements(
        body, method, nodes, child_slots, spans, source, source_index,
    )
    try:
        statement_position = statements.index(statement_root)
    except ValueError:
        _fail("RangeLiteral call corridor does not terminate at one direct method statement")
    bound_names = _parameter_names(
        method, nodes, child_slots, spans, source, source_index,
    )
    for sibling in statements[:statement_position]:
        statement_span = _span(spans, sibling, source, "earlier method statement")
        if statement_span[1] > _span(spans, statement_root, source, "RangeLiteral statement")[0]:
            _fail("RangeLiteral method statements are not in source order")
        assigned = _simple_assignment_target(sibling, nodes, child_slots, spans, source)
        if assigned is not None:
            bound_names.add(assigned)
    if not set(endpoint_names).issubset(bound_names):
        _fail("RangeLiteral endpoints must be parameters or earlier direct simple local assignments")

    # Every owner hop after the IndexRead must be a source-free ordinary call
    # argument; _statement_root has already proved its final body slot.
    current = index_read
    while current != statement_root:
        parent = parents[current]
        if parent < 0 or not _ordinary_call_argument(nodes[parent], parent_slots[current], len(child_slots[parent])):
            _fail("RangeLiteral escapes the admitted ordinary Call argument corridor")
        _validate_call_owner_source(parent, current, nodes, child_slots, spans, source)
        current = parent


def validate_exclusive_index_range_wire(
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    spans: list[tuple[int, int]],
    source_bytes: bytes,
) -> None:
    """Validate every represented range against exact bytes and bounded owners."""
    if type(source_bytes) is not bytes:
        _fail("RangeLiteral source ownership requires exact bytes")
    if type(nodes) is not list or type(child_slots) is not list or type(spans) is not list or not (len(nodes) == len(child_slots) == len(spans)):
        _fail("RangeLiteral wire inputs have inconsistent node tables")
    range_indices = [index for index, node in enumerate(nodes) if type(node) is dict and node.get("kind") == "RangeLiteral"]
    if not range_indices:
        return
    parents, parent_slots = _parents(child_slots, len(nodes))
    for index in range_indices:
        _validate_one(index, nodes, child_slots, spans, source_bytes, parents, parent_slots)
