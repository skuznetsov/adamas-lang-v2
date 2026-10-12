"""Source-first validation for the closed V5 Begin/Rescue transport slice."""
from __future__ import annotations

import importlib.util
from pathlib import Path
import sys


_FAMILY_KINDS = {"BeginRescue", "RescueArm", "RescueTypeList"}
_PROTECTED_EXPRESSION_KINDS = {
    "Expressions", "ExpressionsParen", "NumberLiteral", "Var", "Call",
    "ClassVariable", "BoolLiteral", "NilLiteral", "NilPredicate", "NilableCast",
    "StringLiteral", "Path", "InstanceVariable", "ReadInstanceVar", "Unless",
    "Or", "And", "Ternary", "Not", "HashLiteral", "ArrayLiteral", "CharLiteral",
    "IsAPredicate",
}
_FORBIDDEN_PROTECTED_SUBTREE_KINDS = {
    "Block", "CallWithBlock", "BeginRescue", "RescueArm", "RescueTypeList",
}
_OPEN_TO_CLOSE = {b"(": b")", b"[": b"]", b"{": b"}"}


def _load_module(module_name: str, filename: str):
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    path = Path(__file__).with_name(filename)
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise ValueError(f"the fixed {filename} helper cannot be loaded")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(module_name, None)
        raise
    return module


def _named_module():
    module = _load_module(
        "_adamas_candidate_named_call_arguments_validation",
        "named_call_arguments_validation.py",
    )
    if not callable(getattr(module, "lexical_begin_keyword_spans", None)):
        raise ValueError("the fixed named-call source index has no Begin inventory entry point")
    return module


def _attached_module():
    return _load_module(
        "_adamas_candidate_attached_block_named_call_validation",
        "attached_block_named_call_validation.py",
    )


def inventory_begin_rescue_source(source_bytes: bytes) -> dict:
    """Inventory real source keywords for every Complete candidate tree."""
    if type(source_bytes) is not bytes:
        raise ValueError("Begin source inventory requires exact bytes")
    module = _named_module()
    index = module._SourceIndex(source_bytes, begin_inventory=True)
    spans = module.lexical_begin_keyword_spans(source_bytes, source_index=index)
    return {"source_index": index, "begin_spans": spans}


def _range(value, label: str) -> tuple[int, int]:
    if type(value) is dict:
        start, end = value.get("start_byte"), value.get("end_byte")
    elif type(value) in (tuple, list) and len(value) == 2:
        start, end = value
    else:
        raise ValueError(f"{label} has invalid shape")
    if type(start) is not int or type(end) is not int or start < 0 or start > end:
        raise ValueError(f"{label} has invalid byte endpoints")
    return start, end


def _neutral(node: dict, *, allowed=()) -> bool:
    allowed = set(allowed)
    for field in (
        "name", "value", "call_form", "name_span", "path_is_absolute", "is_struct",
        "is_abstract", "visibility", "end_span", "integer_literal", "header_span",
        "block_parameters",
    ):
        if field in allowed:
            continue
        expected = [] if field == "block_parameters" else False if field in (
            "path_is_absolute", "is_struct", "is_abstract",
        ) else None
        if node.get(field) != expected:
            return False
    return True


def _parents(child_slots: list[list[int]], count: int):
    parents = [-1] * count
    parent_slots = [-1] * count
    for parent, children in enumerate(child_slots):
        for slot, child in enumerate(children):
            if type(child) is not int or not 0 <= child < count or parents[child] != -1:
                raise ValueError("Begin/Rescue parent map is not a tree")
            parents[child] = parent
            parent_slots[child] = slot
    if sum(parent < 0 for parent in parents) != 1:
        raise ValueError("Begin/Rescue parent map has no unique root")
    return parents, parent_slots


def _source_tokens(index, start: int, end: int):
    selected = []
    for token_index, token in enumerate(index.tokens):
        if start <= token.start and token.end <= end:
            selected.append((token_index, token))
        elif token.start < end and start < token.end:
            raise ValueError("Begin source boundary splits a lexical token")
    return selected


def _trivia_only(attached, raw: bytes, *, allow_semicolon=False) -> bool:
    return attached._trivia_only(raw, allow_semicolon=allow_semicolon)


def _horizontal_only(attached, raw: bytes) -> bool:
    return attached._only_horizontal(raw)


def _statement_separator(index, attached, start: int, end: int, next_token_index: int) -> bool:
    """Require a real newline or semicolon across an otherwise trivia-only gap."""
    if not _trivia_only(attached, index.source[start:end], allow_semicolon=True):
        return False
    if any(start <= token.start and token.end <= end and token.text == b";"
           for token in index.tokens):
        return True
    return (0 <= next_token_index < len(index.tokens)
            and index.tokens[next_token_index].line_before)


def _keyword_token(index, byte_start: int, word: bytes):
    matches = [token_index for token_index, token in enumerate(index.tokens)
               if token.start == byte_start and token.text == word and token.identifier]
    return matches[0] if len(matches) == 1 else None


def _rescue_clause_tokens(index, attached, scope_pairs, begin_index, end_index):
    rescues = []
    cursor = begin_index + 1
    while cursor < end_index:
        token = index.tokens[cursor]
        if token.text in _OPEN_TO_CLOSE:
            closer = index.matching.get(cursor)
            if closer is None or closer > end_index:
                raise ValueError("Begin body delimiter escapes its source owner")
            cursor = closer + 1
            continue
        closer = scope_pairs.get(cursor)
        if closer is not None and closer < end_index:
            cursor = closer + 1
            continue
        if (token.text == b"rescue" and token.identifier
                and not index._member_token(cursor)
                and not attached._symbol_token(index, cursor)):
            rescues.append(cursor)
        elif (token.text in (b"else", b"ensure") and token.identifier
              and not index._member_token(cursor)
              and not attached._symbol_token(index, cursor)):
            raise ValueError("Begin source contains an unadmitted else or ensure arm")
        cursor += 1
    return rescues


def _first_token_for_span(index, span):
    selected = _source_tokens(index, span[0], span[1])
    if not selected or selected[0][1].start != span[0]:
        raise ValueError("Begin body span does not begin at its first source token")
    return selected[0][0]


def _validate_protected_expression(node_index, nodes, child_slots, spans, source,
                                  index, attached):
    node = nodes[node_index]
    kind = node.get("kind")
    children = child_slots[node_index]
    if kind not in _PROTECTED_EXPRESSION_KINDS:
        raise ValueError("Begin protected body root is outside the bounded expression profile")
    if kind == "Unless":
        if (len(children) != 3 or nodes[children[1]].get("kind") != "Return"
                or nodes[children[2]].get("kind") != "Nop"
                or node.get("end_span") is not None
                or spans[children[1]][0] != spans[node_index][0]):
            raise ValueError("Begin protected Unless is not the measured postfix Unless(Return) shape")
        return_index, condition_index = children[1], children[0]
        return_span, condition_span = spans[return_index], spans[condition_index]
        _validate_return_body(index, attached, spans, return_index, nodes, child_slots)
        return_token = _keyword_token(index, return_span[0], b"return")
        if return_token is None or index.tokens[return_token].end > return_span[1]:
            raise ValueError("Begin protected Unless lacks its authored Return keyword")
        corridor = _source_tokens(index, return_span[1], condition_span[0])
        unless_tokens = [(token_index, token) for token_index, token in corridor
                         if token.identifier and token.text == b"unless"]
        if (len(unless_tokens) != 1
                or not _horizontal_only(attached, source[return_span[1]:unless_tokens[0][1].start])
                or not _horizontal_only(attached, source[unless_tokens[0][1].end:condition_span[0]])):
            raise ValueError("Begin protected Unless condition lacks its authored postfix keyword")
        if _first_token_for_span(index, condition_span) != unless_tokens[0][0] + 1:
            raise ValueError("Begin protected Unless condition is not the exact source successor")
    pending = [node_index]
    while pending:
        current = pending.pop()
        if nodes[current].get("kind") in _FORBIDDEN_PROTECTED_SUBTREE_KINDS:
            raise ValueError("Begin protected body contains a call-block or nested Begin family")
        pending.extend(child_slots[current])
    start, end = spans[node_index]
    if not 0 <= start <= end <= len(source):
        raise ValueError("Begin protected expression span escapes source bytes")


def _validate_return_body(index, attached, spans, node_index, nodes, child_slots):
    node = nodes[node_index]
    children = child_slots[node_index]
    if (node.get("kind") != "Return" or len(children) > 1 or not _neutral(node)):
        raise ValueError("Return body arity or payload is outside the bounded contract")
    start, end = spans[node_index]
    token_index = _keyword_token(index, start, b"return")
    if token_index is None:
        raise ValueError("Return body does not begin at its authored return token")
    keyword_end = index.tokens[token_index].end
    if not children:
        if end != keyword_end:
            raise ValueError("empty Return span extends beyond its exact return keyword")
        return

    value_index = children[0]
    value_span = spans[value_index]
    allowed_values = getattr(_named_module(), "_EXPRESSION_VALUES", None)
    if (type(allowed_values) is not set
            or nodes[value_index].get("kind") not in allowed_values
            or value_span[0] < keyword_end or value_span[1] != end
            or not _horizontal_only(attached, index.source[keyword_end:value_span[0]])):
        raise ValueError("Return value is not one exact admitted expression after its keyword")
    _first_token_for_span(index, value_span)


def _validate_arm_header(index, attached, nodes, child_slots, spans,
                         arm_index, rescue_token_index):
    arm = nodes[arm_index]
    arm_children = child_slots[arm_index]
    if (len(arm_children) != 2 or arm.get("kind") != "RescueArm"
            or not _neutral(arm, allowed=("name", "name_span", "header_span"))):
        raise ValueError("RescueArm shape or payload is outside the closed contract")
    type_list_index, body_index = arm_children
    type_list = nodes[type_list_index]
    paths = child_slots[type_list_index]
    if (type_list.get("kind") != "RescueTypeList" or not paths
            or not _neutral(type_list)):
        raise ValueError("RescueTypeList shape or payload is outside the closed contract")
    path_spans = [spans[path] for path in paths]
    if any(nodes[path].get("kind") != "Path" for path in paths):
        raise ValueError("RescueTypeList children must be ordered Path nodes")
    if path_spans != sorted(path_spans) or any(a[1] > b[0] for a, b in zip(path_spans, path_spans[1:])):
        raise ValueError("RescueTypeList Paths are not in strict source order")
    for path in paths:
        attached._validate_source_path(index, nodes, child_slots, spans, path)

    rescue = index.tokens[rescue_token_index]
    name_span = _range(arm.get("name_span"), "RescueArm name_span")
    header_span = _range(arm.get("header_span"), "RescueArm header_span")
    list_span = spans[type_list_index]
    if (name_span[0] < rescue.end or name_span[1] <= name_span[0]
            or header_span != (rescue.start, path_spans[-1][1])
            or list_span != (path_spans[0][0], path_spans[-1][1])):
        raise ValueError("RescueArm name/header or type-list span differs from source order")

    name_tokens = _source_tokens(index, name_span[0], name_span[1])
    if (len(name_tokens) != 1 or not name_tokens[0][1].identifier
            or name_tokens[0][1].start != name_span[0]
            or name_tokens[0][1].end != name_span[1]):
        raise ValueError("RescueArm binding is not one exact local-name token")
    name_bytes = name_tokens[0][1].text
    try:
        encoded_name = arm["name"].encode("utf-8", "strict") if type(arm.get("name")) is str else None
    except UnicodeEncodeError:
        encoded_name = None
    if (encoded_name != name_bytes
            or not attached._valid_local_name(name_bytes)
            or index.source[name_span[0]:name_span[1]] != name_bytes):
        raise ValueError("RescueArm binding differs from its source-authenticated local name")
    if not _horizontal_only(attached, index.source[rescue.end:name_span[0]]):
        raise ValueError("RescueArm keyword/binding gap is not horizontal source trivia")

    pre_path_tokens = _source_tokens(index, name_span[1], list_span[0])
    if (len(pre_path_tokens) != 1 or pre_path_tokens[0][1].text != b":"
            or not _horizontal_only(attached, index.source[name_span[1]:pre_path_tokens[0][1].start])
            or not _horizontal_only(attached, index.source[pre_path_tokens[0][1].end:list_span[0]])):
        raise ValueError("RescueArm binding/type separator is not one exact colon")

    for left, right in zip(path_spans, path_spans[1:]):
        between = _source_tokens(index, left[1], right[0])
        if (len(between) != 1 or between[0][1].text != b"|"
                or not _horizontal_only(attached, index.source[left[1]:between[0][1].start])
                or not _horizontal_only(attached, index.source[between[0][1].end:right[0]])):
            raise ValueError("RescueTypeList paths are not separated by one exact authored pipe")

    body_span = spans[body_index]
    body_token_index = _first_token_for_span(index, body_span)
    if (arm.get("span") is None
            or spans[arm_index] != (rescue.start, body_span[1])
            or not _statement_separator(
                index, attached, header_span[1], body_span[0], body_token_index,
            )):
        raise ValueError("RescueArm source span does not cover its header and one body")
    _validate_return_body(index, attached, spans, body_index, nodes, child_slots)
    return body_index


def _direct_method_body(begin_index, nodes, child_slots, spans, parents):
    parent = parents[begin_index]
    if parent < 0:
        return None
    if nodes[parent].get("kind") == "MethodBody":
        return parent
    if nodes[parent].get("kind") == "Expressions":
        method_body = parents[parent]
        if (method_body < 0 or nodes[method_body].get("kind") != "MethodBody"
                or child_slots[method_body] != [parent]
                or spans[parent] != spans[method_body]):
            raise ValueError("Begin Expressions is not the sole complete MethodBody wrapper")
        return method_body
    return None


def _validate_method_owner(attached, index, nodes, child_slots, spans,
                           parents, parent_slots, method_body_index, scope_pairs):
    method_index = parents[method_body_index]
    if method_index < 0 or nodes[method_index].get("kind") != "MethodDef":
        raise ValueError("Begin MethodBody has no receiver-free MethodDef owner")
    member_index = method_index
    member_parent = parents[method_index]
    if member_parent >= 0 and nodes[member_parent].get("kind") == "VisibilityModifier":
        member_index = member_parent
    nominal_body_index = parents[member_index]
    owner_index = parents[nominal_body_index] if nominal_body_index >= 0 else -1
    attached._validate_method_source_owner(
        index, nodes, child_slots, spans, parents, parent_slots,
        method_body_index, owner_index, scope_pairs,
    )


def _validate_assignment_owner(index, attached, nodes, child_slots, spans,
                               parents, parent_slots, begin_index, scope_pairs):
    assignment_index = parents[begin_index]
    if (assignment_index < 0 or nodes[assignment_index].get("kind") != "Assign"
            or parent_slots[begin_index] != 1 or len(child_slots[assignment_index]) != 2):
        raise ValueError("Begin assignment route is not the exact Assign.value slot")
    statement_index = assignment_index
    block_index = parents[statement_index]
    if block_index < 0 or nodes[block_index].get("kind") != "Block":
        raise ValueError("Begin assignment is not a direct do/end Block statement")

    probe = type("BeginProbe", (), {})()
    probe.start, probe.end = spans[begin_index]
    occurrence = type("BeginOccurrence", (), {})()
    occurrence.key_start = probe.start
    if not attached.validate_attached_block_named_call(
        index, probe, begin_index, occurrence, nodes, child_slots, spans,
        parents, parent_slots, begin_rhs_index=begin_index,
    ):
        raise ValueError("Begin assignment has no exact receiver-call do/end owner")


def validate_begin_rescue_wire(nodes, child_slots, spans, source_bytes,
                               *, inventory=None) -> set[int]:
    """Validate all source-authored Begin nodes and return protected Call slots.

    A returned Call is eligible for the named-call do/end bridge only after its
    parent Begin, complete rescue corridor, simple assignment, Block,
    CallWithBlock, MethodBody, and nominal source owner all validate here.
    """
    if type(source_bytes) is not bytes or not (len(nodes) == len(child_slots) == len(spans)):
        raise ValueError("Begin/Rescue wire inputs have inconsistent shapes")
    if inventory is None:
        inventory = inventory_begin_rescue_source(source_bytes)
    index = inventory.get("source_index")
    begin_spans = inventory.get("begin_spans")
    if index is None or type(begin_spans) is not tuple:
        raise ValueError("Begin source inventory is malformed")
    attached = _attached_module()
    parents, parent_slots = _parents(child_slots, len(nodes))

    lexical_keyword = _named_module().is_lexical_begin_keyword
    outer_keywords = {
        (token.start, token.end)
        for token_index, token in enumerate(index.tokens)
        if lexical_keyword(index, token_index)
    }
    if set(begin_spans) != outer_keywords:
        raise ValueError("Begin keyword inside interpolation code is outside the admitted owner route")

    family_nodes = [i for i, node in enumerate(nodes) if node.get("kind") in _FAMILY_KINDS]
    begin_nodes = [i for i, node in enumerate(nodes) if node.get("kind") == "BeginRescue"]
    if len(begin_nodes) != len(begin_spans):
        raise ValueError("source Begin keyword inventory differs from candidate BeginRescue tags")
    begin_by_header = {}
    for node_index in begin_nodes:
        header = _range(nodes[node_index].get("header_span"), "BeginRescue header_span")
        if header in begin_by_header:
            raise ValueError("two BeginRescue nodes claim one source keyword")
        begin_by_header[header] = node_index
    if set(begin_by_header) != set(begin_spans):
        raise ValueError("BeginRescue tags do not match each exact source keyword")
    if not family_nodes and not begin_spans:
        return set()

    scope_pairs = attached._scope_pairs(index)
    begin_openers = {}
    for start, end in begin_spans:
        opener = _keyword_token(index, start, b"begin")
        if opener is None or index.tokens[opener].end != end:
            raise ValueError("source Begin keyword token differs from its inventory span")
        closer = scope_pairs.get(opener)
        if closer is None:
            raise ValueError("source Begin has no exact matching end token")
        begin_openers[opener] = closer
    ordered = sorted(begin_openers.items(), key=lambda pair: index.tokens[pair[0]].start)
    for position, (opener, closer) in enumerate(ordered):
        close_end = index.tokens[closer].end
        for nested, _nested_closer in ordered[position + 1:]:
            if index.tokens[nested].start < close_end:
                raise ValueError("nested Begin is outside the bounded transport profile")

    used_family_nodes = set()
    protected_call_indices = set()
    for opener, closer in ordered:
        begin_start = index.tokens[opener].start
        ending = index.tokens[closer]
        begin_index = begin_by_header[(begin_start, index.tokens[opener].end)]
        begin_node = nodes[begin_index]
        begin_children = child_slots[begin_index]
        begin_span = spans[begin_index]
        if (len(begin_children) < 2 or begin_node.get("kind") != "BeginRescue"
                or not _neutral(begin_node, allowed=("header_span", "end_span"))
                or begin_span != (begin_start, ending.end)
                or _range(begin_node.get("header_span"), "BeginRescue header_span")
                   != (begin_start, index.tokens[opener].end)
                or _range(begin_node.get("end_span"), "BeginRescue end_span")
                   != (ending.start, ending.end)):
            raise ValueError("BeginRescue delimiter spans or neutral metadata differ from source")

        rescue_tokens = _rescue_clause_tokens(index, attached, scope_pairs, opener, closer)
        if len(rescue_tokens) != len(begin_children) - 1 or not rescue_tokens:
            raise ValueError("Begin requires one protected body and one or more ordered RescueArms")
        protected_index = begin_children[0]
        protected_span = spans[protected_index]
        first_boundary = index.tokens[rescue_tokens[0]].start
        protected_token_index = _first_token_for_span(index, protected_span)
        if (protected_span[0] < index.tokens[opener].end or protected_span[1] > first_boundary
                or not _statement_separator(
                    index, attached, index.tokens[opener].end, protected_span[0],
                    protected_token_index,
                )
                or not _statement_separator(
                    index, attached, protected_span[1], first_boundary,
                    rescue_tokens[0],
                )):
            raise ValueError("Begin protected body is not one exact source expression")
        _validate_protected_expression(
            protected_index, nodes, child_slots, spans, source_bytes, index, attached,
        )

        for arm_offset, rescue_index in enumerate(rescue_tokens, start=1):
            arm_index = begin_children[arm_offset]
            if nodes[arm_index].get("kind") != "RescueArm":
                raise ValueError("Begin children do not retain the source RescueArm order")
            next_boundary = (index.tokens[rescue_tokens[arm_offset]].start
                             if arm_offset < len(rescue_tokens) else ending.start)
            body_index = _validate_arm_header(
                index, attached, nodes, child_slots, spans, arm_index, rescue_index,
            )
            arm_span = spans[arm_index]
            ending_token_index = (rescue_tokens[arm_offset]
                                  if arm_offset < len(rescue_tokens) else closer)
            if (arm_span[0] != index.tokens[rescue_index].start
                    or arm_span[1] > next_boundary
                    or not _statement_separator(
                        index, attached, spans[body_index][1], next_boundary,
                        ending_token_index,
                    )):
                raise ValueError("RescueArm body does not occupy exactly one source statement")
            type_list_index = child_slots[arm_index][0]
            if arm_index in used_family_nodes or type_list_index in used_family_nodes:
                raise ValueError("Begin/Rescue family node has more than one owner")
            used_family_nodes.update((arm_index, type_list_index))

        method_body_index = _direct_method_body(begin_index, nodes, child_slots, spans, parents)
        if method_body_index is not None:
            _validate_method_owner(
                attached, index, nodes, child_slots, spans, parents,
                parent_slots, method_body_index, scope_pairs,
            )
        elif (parents[begin_index] >= 0
              and nodes[parents[begin_index]].get("kind") == "Assign"
              and parent_slots[begin_index] == 1):
            _validate_assignment_owner(
                index, attached, nodes, child_slots, spans, parents,
                parent_slots, begin_index, scope_pairs,
            )
            if nodes[protected_index].get("kind") == "Call":
                protected_call_indices.add(protected_index)
        else:
            raise ValueError("Begin owner is outside the direct MethodBody or exact assignment corridor")
        used_family_nodes.add(begin_index)

    if used_family_nodes != set(family_nodes):
        raise ValueError("candidate contains an orphan or unowned Begin/Rescue family node")
    return protected_call_indices
