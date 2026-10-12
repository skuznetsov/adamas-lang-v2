"""Authenticate the source corridor represented by a MethodSignature.

This private helper binds parameter names and an optional result subtree to
the existing source index. Generic V5 validation remains responsible for
parameter and TypeSyntax structure. The caller owns MethodDef/nominal ancestry;
this function does not duplicate those checks or parse general Crystal syntax.
"""
from __future__ import annotations


class MethodSignatureSourceRefusal(ValueError):
    """The signature graph does not match its byte-derived source corridor."""


_NEUTRAL_FIELDS = {
    "name": None,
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

def _ref_slot(ref):
    if (type(ref) is not dict or ref.get("arena_ref") != "a0" or
            type(ref.get("slot")) is not int or ref["slot"] < 0):
        raise MethodSignatureSourceRefusal("signature graph contains an invalid child reference")
    return ref["slot"]


def _span(value):
    if type(value) is dict:
        start, end = value.get("start_byte"), value.get("end_byte")
    elif type(value) in (tuple, list) and len(value) == 2:
        start, end = value
    else:
        raise MethodSignatureSourceRefusal("signature graph has a malformed span")
    if type(start) is not int or type(end) is not int or start < 0 or start > end:
        raise MethodSignatureSourceRefusal("signature graph has invalid span endpoints")
    return start, end


def _neutral(node):
    for field, expected in _NEUTRAL_FIELDS.items():
        if node.get(field) != expected:
            return False
    return True


def _node(nodes, slot, kind):
    if type(slot) is not int or slot < 0 or slot >= len(nodes):
        raise MethodSignatureSourceRefusal("signature graph reference is out of range")
    node = nodes[slot]
    if (type(node) is not dict or _ref_slot(node.get("ref")) != slot or
            node.get("kind") != kind):
        raise MethodSignatureSourceRefusal(f"expected {kind} at source-owned slot {slot}")
    return node


def _children(node):
    children = node.get("children")
    if type(children) is not list:
        raise MethodSignatureSourceRefusal("signature graph child list is malformed")
    return [_ref_slot(ref) for ref in children]


def _trivia_only(raw):
    """Accept whitespace and comments between the independently parsed tokens."""
    cursor = 0
    while cursor < len(raw):
        byte = raw[cursor]
        if byte in (0x20, 0x09, 0x0c, 0x0a, 0x0d):
            cursor += 1
            continue
        if byte == 0x23:
            while cursor < len(raw) and raw[cursor] not in (0x0a, 0x0d):
                cursor += 1
            continue
        return False
    return True


def _token_at(index, byte_start):
    for position, token in enumerate(index.tokens):
        if token.start == byte_start:
            return position
    return None


def _authenticate_parameter(index, nodes, spans, slot, source_start, source_end,
                            segment_start, segment_end):
    if type(slot) is not int or slot < 0 or slot >= len(nodes):
        raise MethodSignatureSourceRefusal("method parameter child reference is out of range")
    kind = nodes[slot].get("kind")
    if kind not in {"MethodParameter", "InstanceVariableParameter"}:
        raise MethodSignatureSourceRefusal("source parameter has an unsupported wire child kind")
    parameter = _node(nodes, slot, kind)
    if spans[slot] != (source_start, source_end):
        raise MethodSignatureSourceRefusal(f"{kind} span differs from its source segment")
    name_span = _span(parameter.get("name_span"))
    if (name_span[0] < source_start or name_span[1] > source_end or
            name_span[0] == name_span[1] or
            any(parameter.get(field) != expected for field, expected in _NEUTRAL_FIELDS.items()
                if field not in ("name", "name_span"))):
        raise MethodSignatureSourceRefusal(f"{kind} name metadata differs from source segment")

    name_index = _token_at(index, name_span[0])
    if name_index is None or index.tokens[name_index].end != name_span[1]:
        raise MethodSignatureSourceRefusal(f"{kind} name span is not one exact source token")
    if name_index < segment_start or name_index >= segment_end:
        raise MethodSignatureSourceRefusal(f"{kind} name token escapes its source segment")

    raw_name = index.source[name_span[0]:name_span[1]]
    try:
        decoded_name = raw_name.decode("utf-8", "strict")
    except UnicodeDecodeError as error:
        raise MethodSignatureSourceRefusal(f"{kind} source name is not UTF-8") from error
    if kind == "InstanceVariableParameter":
        if name_index != segment_start or not raw_name.startswith(b"@") or len(raw_name) == 1:
            raise MethodSignatureSourceRefusal(
                "InstanceVariableParameter name span must own its leading authored @name token"
            )
        expected_name = decoded_name[1:]
    else:
        expected_name = decoded_name
    if parameter.get("name") != expected_name:
        raise MethodSignatureSourceRefusal(f"{kind} scalar name differs from its exact source token")

    # Bind normal parameters to the exact leading identifier token. The live
    # MethodParser admits this form directly; the bare '*' separator and IVAR
    # parameter are represented by distinct node kinds above.
    if kind == "InstanceVariableParameter":
        return parameter["name"], kind
    if name_index != segment_start:
        raise MethodSignatureSourceRefusal("MethodParameter name is not the leading source identifier")

    token = index.tokens[name_index]
    if not token.identifier:
        raise MethodSignatureSourceRefusal("MethodParameter source name is not a variable token")
    return parameter["name"], kind


def _authenticate_keyword_separator(index, nodes, spans, slot, segment_start,
                                    segment_end):
    if type(slot) is not int or slot < 0 or slot >= len(nodes):
        raise MethodSignatureSourceRefusal("keyword separator child reference is out of range")
    separator = _node(nodes, slot, "MethodKeywordSeparator")
    if not _neutral(separator):
        raise MethodSignatureSourceRefusal("MethodKeywordSeparator has unexpected scalar metadata")
    if segment_end != segment_start + 1 or index.tokens[segment_start].text != b"*":
        raise MethodSignatureSourceRefusal("MethodKeywordSeparator does not own one source '*' segment")
    token = index.tokens[segment_start]
    if spans[slot] != (token.start, token.end):
        raise MethodSignatureSourceRefusal("MethodKeywordSeparator span differs from its source '*' token")


def validate_method_signature_corridor(index, nodes, child_slots, spans,
                                       signature_slot, def_token_index,
                                       method_name_span):
    """Bind one MethodSignature to its exact parameter/result source corridor.

    ``index`` is the caller's existing byte ``_SourceIndex``. ``nodes``,
    ``child_slots`` and ``spans`` are validated V5 arrays indexed by slot.
    ``def_token_index`` is the source-index token for the owning ``def``;
    ``method_name_span`` is the caller-authenticated MethodDef name span. This
    allows receiver-qualified definitions such as ``def self.inspect`` without
    duplicating MethodDef identity, owner, visibility or end checks here.
    """
    source = index.source
    if (type(child_slots) is not list or type(spans) is not list or
            len(child_slots) != len(nodes) or len(spans) != len(nodes)):
        raise MethodSignatureSourceRefusal("source-indexed tree arrays are inconsistent")
    signature = _node(nodes, signature_slot, "MethodSignature")
    if type(def_token_index) is not int or not (0 <= def_token_index < len(index.tokens)):
        raise MethodSignatureSourceRefusal("MethodDef source token index is invalid")
    if index.tokens[def_token_index].text != b"def":
        raise MethodSignatureSourceRefusal("MethodSignature is not anchored to an authored def token")
    if not _neutral(signature):
        raise MethodSignatureSourceRefusal("MethodSignature has unsupported scalar payload")
    if child_slots[signature_slot] != _children(signature):
        raise MethodSignatureSourceRefusal("MethodSignature child index differs from its wire rows")

    body_start_index = index._method_body_start(def_token_index)
    if body_start_index is None:
        raise MethodSignatureSourceRefusal("MethodDef body boundary is ambiguous")
    separator_index = body_start_index - 1
    has_semicolon_separator = (
        separator_index >= 0 and index.tokens[separator_index].text == b";"
    )
    header_stop = separator_index if has_semicolon_separator else body_start_index

    name_start, name_end = _span(method_name_span)
    if name_start == name_end or name_end > len(source):
        raise MethodSignatureSourceRefusal("MethodDef name span is empty or outside source")
    name_index = _token_at(index, name_start)
    name_last_index = next((i for i in range(len(index.tokens))
                            if index.tokens[i].end == name_end and
                            index.tokens[i].start >= name_start), None)
    if (name_index is None or name_last_index is None or
            name_index <= def_token_index or name_last_index >= header_stop or
            index.tokens[name_index].line_before):
        raise MethodSignatureSourceRefusal("MethodDef name span is not inside its source header")
    if any(index.tokens[i].start != index.tokens[i - 1].end
           for i in range(name_index + 1, name_last_index + 1)):
        raise MethodSignatureSourceRefusal("MethodDef name span crosses source trivia")

    cursor = name_last_index + 1
    signature_start = name_end
    signature_end = name_end
    source_parameter_slots = []
    parameter_names = []
    parameter_kinds = []
    has_parameter_list = False
    wire_children = child_slots[signature_slot]

    if cursor < header_stop and index.tokens[cursor].text == b"(":
        has_parameter_list = True
        opening = cursor
        closing = index.matching.get(opening)
        if closing is None or closing >= header_stop:
            raise MethodSignatureSourceRefusal("MethodSignature parameter delimiters are not balanced")
        signature_start = index.tokens[opening].start
        signature_end = index.tokens[closing].end
        if not _trivia_only(source[name_end:signature_start]):
            raise MethodSignatureSourceRefusal("method name-to-signature corridor contains syntax")
        try:
            segments, _trailing_comma = index._argument_segments(opening, closing)
        except (AttributeError, ValueError) as error:
            raise MethodSignatureSourceRefusal(
                f"MethodParameter source segmentation failed: {error}"
            ) from error
        source_parameter_slots = wire_children[:len(segments)]
        if len(source_parameter_slots) != len(segments):
            raise MethodSignatureSourceRefusal("MethodParameter count differs from source parameters")
        for ((segment_start, segment_end), parameter_slot) in zip(segments, source_parameter_slots, strict=True):
            source_start = index.tokens[segment_start].start
            source_end = index.tokens[segment_end - 1].end
            if (segment_end == segment_start + 1 and
                    index.tokens[segment_start].text == b"*"):
                _authenticate_keyword_separator(
                    index, nodes, spans, parameter_slot, segment_start, segment_end,
                )
                parameter_kinds.append("MethodKeywordSeparator")
            else:
                parameter_name, parameter_kind = _authenticate_parameter(
                    index, nodes, spans, parameter_slot, source_start, source_end,
                    segment_start, segment_end,
                )
                parameter_names.append(parameter_name)
                parameter_kinds.append(parameter_kind)
        cursor = closing + 1

    if cursor < header_stop and index.tokens[cursor].text == b":":
        colon = index.tokens[cursor]
        if not has_parameter_list:
            signature_start = colon.start
            if not _trivia_only(source[name_end:signature_start]):
                raise MethodSignatureSourceRefusal("method name-to-result corridor contains syntax")
        elif not _trivia_only(source[signature_end:colon.start]):
            raise MethodSignatureSourceRefusal("parameter-to-result corridor contains syntax")
        if cursor + 1 >= header_stop:
            raise MethodSignatureSourceRefusal("result colon has no source type expression")
        result_start_index = cursor + 1
        result_start = index.tokens[result_start_index].start
        result_end = index.tokens[header_stop - 1].end
        if not _trivia_only(source[colon.end:result_start]):
            raise MethodSignatureSourceRefusal("result colon-to-type corridor contains syntax")
        if len(wire_children) != len(source_parameter_slots) + 1:
            raise MethodSignatureSourceRefusal("source result annotation has no unique final signature child")
        result_slot = wire_children[-1]
        if type(result_slot) is not int or result_slot < 0 or result_slot >= len(nodes):
            raise MethodSignatureSourceRefusal("result subtree reference is out of range")
        if nodes[result_slot].get("kind") in {
                "MethodParameter", "InstanceVariableParameter", "MethodKeywordSeparator"}:
            raise MethodSignatureSourceRefusal(
                "result annotation is represented as a parameter/separator node"
            )
        if spans[result_slot] != (result_start, result_end):
            raise MethodSignatureSourceRefusal("result subtree span differs from its source type corridor")
        signature_end = result_end
        cursor = header_stop
        result_kind = nodes[result_slot].get("kind")
    else:
        if len(wire_children) != len(source_parameter_slots):
            raise MethodSignatureSourceRefusal("MethodSignature has an unbacked result child")
        result_kind = None

    if cursor != header_stop:
        raise MethodSignatureSourceRefusal("unrepresented tokens remain in the MethodDef header")
    if has_semicolon_separator:
        semi = index.tokens[separator_index]
        if not _trivia_only(source[signature_end:semi.start]):
            raise MethodSignatureSourceRefusal("header-to-semicolon corridor contains syntax")
        if body_start_index >= len(index.tokens):
            raise MethodSignatureSourceRefusal("semicolon MethodDef has no body token")
    elif body_start_index < len(index.tokens):
        body_start_byte = index.tokens[body_start_index].start
        if not _trivia_only(source[signature_end:body_start_byte]):
            raise MethodSignatureSourceRefusal("signature-to-body corridor contains unrepresented syntax")

    if spans[signature_slot] != (signature_start, signature_end):
        raise MethodSignatureSourceRefusal("MethodSignature span differs from the exact source corridor")
    expected_children = source_parameter_slots + ([wire_children[-1]] if result_kind is not None else [])
    if wire_children != expected_children:
        raise MethodSignatureSourceRefusal("MethodSignature child order or omissions differ from source")
    return {
        "parameter_names": tuple(parameter_names),
        "parameter_kinds": tuple(parameter_kinds),
        "result_node_kind": result_kind,
        "span": (signature_start, signature_end),
        "source_bytes": source[signature_start:signature_end],
        "has_parenthesized_parameters": has_parameter_list,
        "has_semicolon_separator": has_semicolon_separator,
    }
