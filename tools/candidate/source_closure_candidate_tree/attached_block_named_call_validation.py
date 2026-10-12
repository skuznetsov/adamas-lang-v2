"""Source-owned checks for the bounded named-call do/end route.

This module does not parse Crystal generally.  It proves a small byte corridor:
one receiver/implicit callback call followed by a do/end Block, whose direct
MethodBody statement is a named-argument call inside that Block (or the RHS of
one simple local assignment directly inside it).
"""
from __future__ import annotations

import importlib.util
from pathlib import Path
import sys


_HORIZONTAL = (0x20, 0x09, 0x0c)
_NEUTRAL_FIELDS = (
    "name", "value", "call_form", "name_span", "path_is_absolute",
    "is_struct", "is_abstract", "visibility", "end_span", "integer_literal",
    "header_span", "block_parameters",
)
_LINE_CONTINUATIONS = {
    b".", b"&.", b"::", b",", b"=", b"=>", b"+", b"-", b"*", b"/",
    b"//", b"%", b"&&", b"||", b"?", b":", b"|", b"&", b"^",
    b"<", b">", b"<=", b">=", b"==", b"!=", b"<<", b">>",
}
_NON_LOCAL_RECEIVER_WORDS = {
    b"abstract", b"alias", b"as", b"asm", b"begin", b"break", b"case",
    b"class", b"def", b"do", b"else", b"elsif", b"end", b"ensure",
    b"enum", b"false", b"for", b"if", b"in", b"lib", b"macro",
    b"module", b"next", b"nil", b"of", b"private", b"protected",
    b"public", b"rescue", b"return", b"self", b"struct", b"then",
    b"true", b"unless", b"until", b"when", b"while", b"yield",
}
_SCOPE_ALWAYS_OPENERS = {
    b"begin", b"case", b"class", b"def", b"enum", b"fun", b"lib",
    b"macro", b"module", b"select", b"struct",
}
_SCOPE_OPENERS = _SCOPE_ALWAYS_OPENERS | {
    b"for", b"if", b"unless", b"until", b"while",
}
_SOURCE_OPEN_TO_CLOSE = {b"(": b")", b"[": b"]", b"{": b"}"}


def _span(value):
    if type(value) is dict:
        start, end = value.get("start_byte"), value.get("end_byte")
    elif type(value) in (tuple, list) and len(value) == 2:
        start, end = value
    else:
        raise ValueError("attached-block span has invalid shape")
    if type(start) is not int or type(end) is not int or start < 0 or start > end:
        raise ValueError("attached-block span has invalid byte endpoints")
    return start, end


def _neutral(node, *, allowed=()):
    allowed = set(allowed)
    for field in _NEUTRAL_FIELDS:
        if field not in allowed:
            expected = [] if field == "block_parameters" else False if field in ("path_is_absolute", "is_struct", "is_abstract") else None
            if node.get(field) != expected:
                return False
    return True


def _only_horizontal(raw):
    return all(byte in _HORIZONTAL for byte in raw)


def _trivia_only(raw, *, allow_semicolon=False):
    cursor = 0
    while cursor < len(raw):
        byte = raw[cursor]
        if byte in _HORIZONTAL or byte in (0x0a, 0x0d):
            cursor += 1
            continue
        if allow_semicolon and byte == 0x3b:
            cursor += 1
            continue
        if byte == 0x23:
            while cursor < len(raw) and raw[cursor] not in (0x0a, 0x0d):
                cursor += 1
            continue
        return False
    return True


def _line_break_is_boundary(previous, current):
    return previous.text not in _LINE_CONTINUATIONS and current.text not in _LINE_CONTINUATIONS


def _scope_opener(index, token_index):
    token = index.tokens[token_index]
    if index._member_token(token_index) or _symbol_token(index, token_index):
        return False
    if _definition_name_token(index, token_index):
        return False  # A keyword-shaped method name, not a block opener.
    if token.text == b"do" or token.text in _SCOPE_ALWAYS_OPENERS:
        return True
    return token.text in _SCOPE_OPENERS and index._control_opener(token_index)


def _definition_name_token(index, token_index):
    return token_index > 0 and index.tokens[token_index - 1].text == b"def"


def _symbol_token(index, token_index):
    return (
        token_index > 0
        and index.tokens[token_index - 1].text == b":"
        and index.tokens[token_index - 1].end == index.tokens[token_index].start
    )


def _scope_pairs(index):
    """Return matched block-open/end token indexes, rejecting ambiguous scopes."""
    stack = []
    pairs = {}
    for token_index, token in enumerate(index.tokens):
        if (token.text == b"end" and not index._member_token(token_index)
                and not _symbol_token(index, token_index)
                and not _definition_name_token(index, token_index)):
            if not stack:
                raise ValueError("attached-block source has an unowned end token")
            opener = stack.pop()
            pairs[opener] = token_index
        elif _scope_opener(index, token_index):
            stack.append(token_index)
    if stack:
        raise ValueError("attached-block source has an unmatched block opener")
    return pairs


def _statement_ranges(index, start_byte, end_byte, pairs):
    """Split a bounded body into same-line statements with balanced nested scopes."""
    tokens = index.tokens
    selected = [i for i, token in enumerate(tokens) if start_byte <= token.start and token.end <= end_byte]
    if not selected:
        if _trivia_only(index.source[start_byte:end_byte], allow_semicolon=True):
            return []
        raise ValueError("attached-block body contains unindexed source bytes")
    first, final = selected[0], selected[-1]
    if not _trivia_only(index.source[start_byte:tokens[first].start], allow_semicolon=True):
        raise ValueError("attached-block body prefix is not trivia")
    if not _trivia_only(index.source[tokens[final].end:end_byte], allow_semicolon=True):
        raise ValueError("attached-block body suffix is not trivia")

    result = []
    segment_start = first
    cursor = first
    while cursor <= final:
        token = tokens[cursor]
        if cursor > segment_start and token.line_before:
            previous = tokens[cursor - 1]
            if not _line_break_is_boundary(previous, token):
                raise ValueError("multiline attached-block expression is outside this source slice")
            result.append((tokens[segment_start].start, previous.end))
            segment_start = cursor
        if token.text == b";":
            if cursor == segment_start:
                raise ValueError("attached-block body has an empty statement")
            result.append((tokens[segment_start].start, tokens[cursor - 1].end))
            segment_start = cursor + 1
            cursor += 1
            continue
        if token.text in _SOURCE_OPEN_TO_CLOSE:
            closing = index.matching.get(cursor)
            if closing is None or closing > final:
                raise ValueError("attached-block body delimiter escapes its boundary")
            cursor = closing + 1
            continue
        closing = pairs.get(cursor)
        if closing is not None:
            if closing > final:
                raise ValueError("attached-block nested block escapes its boundary")
            cursor = closing + 1
            continue
        cursor += 1
    if segment_start <= final:
        result.append((tokens[segment_start].start, tokens[final].end))
    elif not result:
        raise ValueError("attached-block body has no statement")
    return result


def _source_token_at(index, byte_start):
    return next((i for i, token in enumerate(index.tokens) if token.start == byte_start), None)


def _validate_block_header(index, block, block_span):
    tokens = index.tokens
    do_index = _source_token_at(index, block_span[0])
    if do_index is None or tokens[do_index].text != b"do":
        raise ValueError("Block span does not begin at an authored do token")
    if do_index + 1 >= len(tokens):
        raise ValueError("do block has no source header/body boundary")

    parameters = block.get("block_parameters")
    if type(parameters) is not list:
        raise ValueError("Block parameters are not an ordered array")
    header_span_value = block.get("header_span")
    cursor = do_index + 1
    if tokens[cursor].text != b"|":
        if parameters or header_span_value is not None:
            raise ValueError("candidate Block parameters have no source pipe header")
        return tokens[do_index].end

    header_start = tokens[cursor].start
    cursor += 1
    source_parameters = []
    seen_parameters = set()
    expect_name = True
    while cursor < len(tokens):
        token = tokens[cursor]
        if token.text == b"|":
            if expect_name and source_parameters:
                raise ValueError("Block header ends after an empty parameter slot")
            header_end = token.end
            break
        if expect_name:
            if not token.identifier or not _valid_block_parameter_name(token.text):
                raise ValueError("Block header parameter is outside the admitted local-name form")
            if token.text in seen_parameters:
                raise ValueError("Block header contains a duplicate parameter name")
            seen_parameters.add(token.text)
            source_parameters.append((token.text.decode("utf-8", "strict"), (token.start, token.end)))
            expect_name = False
        elif token.text == b",":
            expect_name = True
        else:
            raise ValueError("Block header parameter separator is not a comma")
        cursor += 1
    else:
        raise ValueError("Block header has no closing pipe")

    if cursor + 1 < len(tokens) and not tokens[cursor + 1].line_before:
        if not _only_horizontal(index.source[header_end:tokens[cursor + 1].start]):
            raise ValueError("Block header/body gap is outside horizontal trivia")
    if _span(header_span_value) != (header_start, header_end):
        raise ValueError("Block header_span differs from the authored pipe corridor")
    if len(parameters) != len(source_parameters):
        raise ValueError("Block parameter metadata count differs from the source header")
    for metadata, (name, span) in zip(parameters, source_parameters, strict=True):
        if (type(metadata) is not dict or set(metadata) != {"name", "name_span"}
                or metadata.get("name") != name or _span(metadata.get("name_span")) != span):
            raise ValueError("Block parameter metadata differs from its exact source name")
    return header_end


def _valid_local_name(raw):
    return _valid_identifier_bytes(
        raw, lowercase_first=True, keywords=_NON_LOCAL_RECEIVER_WORDS,
        reject_constant_prefix=True,
    )


def _valid_block_parameter_name(raw):
    return raw != b"_" and _valid_local_name(raw)


def _valid_var_receiver_name(raw):
    return _valid_identifier_bytes(
        raw, lowercase_first=True, keywords=_NON_LOCAL_RECEIVER_WORDS,
        reject_constant_prefix=True,
    )


def _valid_instance_variable_spelling(raw):
    if type(raw) is not bytes or not raw.startswith(b"@") or raw.startswith(b"@@"):
        return False
    return _valid_identifier_bytes(raw[1:], lowercase_first=True)


def _valid_class_variable_spelling(raw):
    if type(raw) is not bytes or not raw.startswith(b"@@"):
        return False
    return _valid_identifier_bytes(raw[2:], lowercase_first=False)


def _valid_constant_segment(raw):
    try:
        name = raw.decode("utf-8", "strict")
    except (AttributeError, UnicodeDecodeError):
        return False
    if not name or not _load_constant_prefix().valid_constant_prefix(ord(name[0])):
        return False
    return all(_identifier_continue_codepoint(ord(character)) for character in name[1:])


def _valid_method_name(raw):
    if raw in (b"==", b"!=", b"<", b"<=", b">", b">="):
        return True
    if raw.endswith((b"?", b"!")):
        raw = raw[:-1]
    return _valid_identifier_bytes(raw, lowercase_first=False, keywords=_NON_LOCAL_RECEIVER_WORDS)


def _valid_implicit_method_name(raw):
    """Distinguish a bare local-style call from a constant Path token."""
    if raw.endswith((b"?", b"!")):
        raw = raw[:-1]
    return _valid_identifier_bytes(
        raw, lowercase_first=True, keywords=_NON_LOCAL_RECEIVER_WORDS,
        reject_constant_prefix=True,
    )


def _identifier_continue_codepoint(codepoint):
    return (codepoint == 0x5f or 0x41 <= codepoint <= 0x5a
            or 0x61 <= codepoint <= 0x7a or 0x30 <= codepoint <= 0x39
            or codepoint > 0x9f)


def _valid_identifier_bytes(raw, *, lowercase_first, keywords=(), reject_constant_prefix=False):
    if type(raw) is not bytes or not raw:
        return False
    try:
        text = raw.decode("utf-8", "strict")
    except UnicodeDecodeError:
        return False
    if raw in keywords:
        return False
    first = ord(text[0])
    first_valid = (first == 0x5f or 0x61 <= first <= 0x7a or first > 0x9f)
    if reject_constant_prefix and first > 0x9f:
        first_valid = first_valid and not _load_constant_prefix().valid_constant_prefix(first)
    if not lowercase_first:
        first_valid = first_valid or 0x41 <= first <= 0x5a
    return first_valid and all(_identifier_continue_codepoint(ord(char)) for char in text[1:])


def _load_constant_prefix():
    module_name = "_adamas_attached_block_constant_path_unicode_prefix"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    helper_path = Path(__file__).with_name("constant_path_unicode_prefix.py")
    spec = importlib.util.spec_from_file_location(module_name, helper_path)
    if spec is None or spec.loader is None:
        raise ValueError("the pinned Crystal Unicode constant-prefix table cannot be loaded")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(module_name, None)
        raise
    if not callable(getattr(module, "valid_constant_prefix", None)):
        sys.modules.pop(module_name, None)
        raise ValueError("the pinned Crystal Unicode constant-prefix table has no predicate")
    return module


def _method_signature_source_validator():
    module_name = "_adamas_attached_block_method_signature_source_validation"
    module = sys.modules.get(module_name)
    if module is None:
        helper_path = Path(__file__).with_name("method_signature_source_validation.py")
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise ValueError("the fixed MethodSignature source validator cannot be loaded")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except BaseException:
            sys.modules.pop(module_name, None)
            raise
    validate = getattr(module, "validate_method_signature_corridor", None)
    if not callable(validate):
        raise ValueError("the fixed MethodSignature source validator has no entry point")
    return validate


def _validate_source_path(index, nodes, child_slots, spans, path_index):
    """Authenticate an ordered absolute/qualified constant Path locally."""
    path = nodes[path_index]
    segments = child_slots[path_index]
    start, end = spans[path_index]
    absolute = path.get("path_is_absolute")
    if (path.get("kind") != "Path" or not segments or type(absolute) is not bool
            or not _neutral(path, allowed=("path_is_absolute",))):
        raise ValueError("attached Path source shape/absolute flag is invalid")

    source_tokens = [token for token in index.tokens if start <= token.start and token.end <= end]
    offset = 0
    if absolute:
        if (not source_tokens or source_tokens[0].text != b"::"
                or source_tokens[0].start != start):
            raise ValueError("absolute attached Path lacks its exact leading :: token")
        offset = 1
        if offset >= len(source_tokens):
            raise ValueError("absolute attached Path has no first segment")
        if not _only_horizontal(index.source[source_tokens[0].end:source_tokens[offset].start]):
            raise ValueError("absolute attached Path prefix is outside horizontal trivia")
    elif not source_tokens or source_tokens[0].start != start:
        raise ValueError("relative attached Path does not begin at its first segment")

    if len(source_tokens) != offset + 2 * len(segments) - 1:
        raise ValueError("attached Path tokens differ from ordered PathSegment children")
    previous_end = source_tokens[offset - 1].end if offset else start
    for position, segment_index in enumerate(segments):
        token = source_tokens[offset + 2 * position]
        segment = nodes[segment_index]
        name = segment.get("name")
        try:
            spelling = name.encode("utf-8", "strict")
        except (AttributeError, UnicodeEncodeError):
            raise ValueError("attached PathSegment name is not valid source text") from None
        valid_constant = _valid_constant_segment(spelling)
        if (segment.get("kind") != "PathSegment" or child_slots[segment_index]
                or not _neutral(segment, allowed=("name",))
                or segment.get("path_is_absolute") is not False
                or not valid_constant
                or not token.identifier or token.text != spelling
                or spans[segment_index] != (token.start, token.end)
                or index.source[token.start:token.end] != spelling
                or not _only_horizontal(index.source[previous_end:token.start])):
            raise ValueError("attached PathSegment identity/order differs from source")
        previous_end = token.end
        if position + 1 < len(segments):
            separator = source_tokens[offset + 2 * position + 1]
            next_token = source_tokens[offset + 2 * position + 2]
            if (separator.text != b"::" or separator.start != previous_end
                    or not _only_horizontal(index.source[separator.end:next_token.start])):
                raise ValueError("attached PathSegment separator differs from source ::")
            previous_end = separator.end
    if previous_end != end:
        raise ValueError("attached Path does not end at its final source segment")


def _validate_source_known_leaf(index, nodes, child_slots, spans, node_index):
    """Authenticate source identity for leaf forms whose spelling is known here.

    This is intentionally not a general expression parser. Composite nodes keep
    their ordinary accepted grammar; the walk below only binds recognized
    leaves to their authored token so a candidate cannot relabel a local name
    as a literal or constant at the same span.
    """
    node = nodes[node_index]
    kind = node.get("kind")
    start, end = spans[node_index]
    children = child_slots[node_index]
    if kind in ("Var", "Path", "InstanceVariable", "ClassVariable"):
        _validate_source_receiver_expression(index, nodes, child_slots, spans, node_index)
        return
    if kind == "Call" and node.get("call_form") == "Implicit" and not children:
        _validate_source_receiver_expression(index, nodes, child_slots, spans, node_index)
        return

    if kind in ("BoolLiteral", "NilLiteral"):
        token_index = _source_token_at(index, start)
        raw = index.source[start:end]
        expected = node.get("value") if kind == "BoolLiteral" else "nil"
        valid_value = (type(expected) is str and expected in ("true", "false")) if kind == "BoolLiteral" else node.get("value") is None
        if (not valid_value or children or not _neutral(node, allowed=("value",))
                or token_index is None or index.tokens[token_index].end != end
                or not index.tokens[token_index].identifier
                or raw != expected.encode("ascii")):
            raise ValueError(f"callback {kind} differs from its exact source keyword")
        return

    if kind == "NumberLiteral":
        token_index = _source_token_at(index, start)
        raw = index.source[start:end]
        payload = node.get("integer_literal")
        if (children or type(node.get("value")) is not str
                or not _neutral(node, allowed=("value", "integer_literal"))
                or token_index is None or index.tokens[token_index].end != end
                or index.tokens[token_index].kind != "literal"):
            raise ValueError("callback NumberLiteral does not own one exact source token")
        if (type(payload) is not dict or type(payload.get("raw_spelling")) is not str
                or payload.get("raw_spelling") != raw.decode("ascii", "strict")):
            raise ValueError("callback NumberLiteral spelling differs from its typed source payload")
        return

    if kind == "StringLiteral":
        token_index = _source_token_at(index, start)
        raw = index.source[start:end]
        if (children or type(node.get("value")) is not str
                or not _neutral(node, allowed=("value",))
                or token_index is None or index.tokens[token_index].end != end
                or index.tokens[token_index].kind != "literal"
                or len(raw) < 2 or raw[:1] != b'"' or raw[-1:] != b'"'):
            raise ValueError("callback StringLiteral does not own one exact plain quoted source token")
        body = raw[1:-1]
        if (any(byte in body for byte in (0x00, 0x0A, 0x0D))
                or b'"' in body or b"\\" in body or b"#{" in body):
            raise ValueError("callback StringLiteral source is outside the plain single-line string profile")
        try:
            source_value = body.decode("utf-8", "strict")
        except UnicodeDecodeError:
            raise ValueError("callback StringLiteral source is not valid UTF-8") from None
        if node.get("value") != source_value:
            raise ValueError("callback StringLiteral value differs from its plain source spelling")
        return

    if kind == "CharLiteral":
        token_index = _source_token_at(index, start)
        raw = index.source[start:end]
        value = node.get("value")
        if (children or type(value) is not str or len(value) != 1
                or not _neutral(node, allowed=("value",))
                or token_index is None or index.tokens[token_index].end != end
                or index.tokens[token_index].kind != "literal"
                or len(raw) < 3 or raw[:1] != b"'" or raw[-1:] != b"'"):
            raise ValueError("callback CharLiteral does not own one exact quoted source token")
        body = raw[1:-1]
        if b"\\" not in body:
            try:
                source_value = body.decode("utf-8", "strict")
            except UnicodeDecodeError:
                raise ValueError("callback CharLiteral source is not valid UTF-8") from None
            if len(source_value) != 1 or value != source_value:
                raise ValueError("callback CharLiteral value differs from its plain source spelling")
        return


def _validate_source_known_leaves(index, nodes, child_slots, spans, root_index):
    """Check known leaf identities without imposing a second composite grammar."""
    pending = [(root_index, 0)]
    seen = set()
    while pending:
        node_index, depth = pending.pop()
        if depth > 64:
            raise ValueError("callback argument nesting exceeds the source identity guard")
        if (type(node_index) is not int or not 0 <= node_index < len(nodes)
                or node_index in seen):
            raise ValueError("callback argument subtree is not a tree")
        seen.add(node_index)
        _validate_source_known_leaf(index, nodes, child_slots, spans, node_index)
        pending.extend((child, depth + 1) for child in reversed(child_slots[node_index]))


def _validate_source_receiver_expression(index, nodes, child_slots, spans,
                                         node_index, depth=0):
    """Authenticate the bounded atom/call receiver grammar used by callbacks."""
    if depth > 32:
        raise ValueError("attached callback receiver nesting exceeds the source guard")
    node = nodes[node_index]
    start, end = spans[node_index]
    kind = node.get("kind")
    children = child_slots[node_index]
    if kind == "Var":
        name = node.get("name")
        token_index = _source_token_at(index, start)
        try:
            name_bytes = name.encode("utf-8", "strict") if type(name) is str else None
        except UnicodeEncodeError:
            name_bytes = None
        if (name_bytes is None or not _valid_var_receiver_name(name_bytes)
                or token_index is None or index.tokens[token_index].end != end
                or not index.tokens[token_index].identifier
                or index.tokens[token_index].text != name_bytes
                or not _neutral(node, allowed=("name",)) or children):
            raise ValueError("callback receiver Var differs from its exact source token")
        return
    if kind == "Path":
        _validate_source_path(index, nodes, child_slots, spans, node_index)
        return
    if kind in ("InstanceVariable", "ClassVariable"):
        raw = index.source[start:end]
        name = node.get("name")
        token_index = _source_token_at(index, start)
        try:
            name_bytes = name.encode("utf-8", "strict") if type(name) is str else None
        except UnicodeEncodeError:
            name_bytes = None
        if (token_index is None or index.tokens[token_index].end != end
                or index.tokens[token_index].kind != "literal"
                or not (_valid_instance_variable_spelling(raw)
                        if kind == "InstanceVariable"
                        else _valid_class_variable_spelling(raw))
                or name_bytes != raw
                or not _neutral(node, allowed=("name",)) or children):
            raise ValueError("callback variable receiver differs from its exact source token")
        return
    if kind != "Call":
        raise ValueError("callback receiver expression is outside the bounded source forms")

    form = node.get("call_form")
    name = node.get("name")
    name_span = _span(node.get("name_span"))
    name_start, name_end = name_span
    token_index = _source_token_at(index, name_start)
    try:
        name_bytes = name.encode("utf-8", "strict") if type(name) is str else None
    except UnicodeEncodeError:
        name_bytes = None
    if (name_bytes is None or not _valid_method_name(name_bytes)
            or token_index is None or index.tokens[token_index].end != name_end
            or not (index.tokens[token_index].identifier
                    or index.tokens[token_index].text in (b"==", b"!=", b"<", b"<=", b">", b">="))
            or index.tokens[token_index].text != name_bytes
            or not _neutral(node, allowed=("name", "name_span", "call_form"))):
        raise ValueError("callback Call name differs from its exact source token")

    if form == "Implicit":
        # In Crystal source, an uppercase bare identifier is a constant Path,
        # not an implicit local call.  Keep that lexical distinction here so
        # a raw Path node cannot be relabeled as an Implicit Call to bypass the
        # attached-route PathSegment checks.
        if (children or (start, end) != name_span
                or not _valid_implicit_method_name(name_bytes)):
            raise ValueError("implicit callback receiver is not a childless source call")
        return
    if form not in ("Receiver", "ReceiverParenthesized") or not children:
        raise ValueError("callback receiver Call form is outside the admitted profile")

    receiver_index = children[0]
    receiver_start, receiver_end = spans[receiver_index]
    _validate_source_receiver_expression(
        index, nodes, child_slots, spans, receiver_index, depth + 1,
    )
    corridor = index.source[receiver_end:name_start]
    separator_tokens = [token for token in index.tokens
                        if receiver_end <= token.start and token.end <= name_start]
    if (start != receiver_start or receiver_end > name_start
            or len(separator_tokens) != 1 or separator_tokens[0].text not in (b".", b"&.", b"::")
            or not _only_horizontal(index.source[receiver_end:separator_tokens[0].start])
            or not _only_horizontal(index.source[separator_tokens[0].end:name_start])):
        raise ValueError("callback receiver/name boundary differs from source call syntax")

    if form == "Receiver":
        if len(children) != 1 or end != name_end:
            raise ValueError("receiver callback has unrepresented source suffix bytes")
        return

    opening_index = _source_token_at(index, name_end)
    if opening_index is None or index.tokens[opening_index].text != b"(":
        raise ValueError("parenthesized callback has no exact opening parenthesis")
    closing_index = index.matching.get(opening_index)
    if (closing_index is None or index.tokens[closing_index].end != end
            or not _only_horizontal(index.source[name_end:index.tokens[opening_index].start])):
        raise ValueError("parenthesized callback delimiters differ from its source span")
    argument_segments, _ = index._argument_segments(opening_index, closing_index)
    argument_children = children[1:]
    if len(argument_segments) != len(argument_children):
        raise ValueError("callback positional argument count differs from source")
    for (first, final), argument_index in zip(argument_segments, argument_children, strict=True):
        expected_span = (index.tokens[first].start, index.tokens[final - 1].end)
        if spans[argument_index] != expected_span:
            raise ValueError("callback positional argument order/span differs from source")
        _validate_source_known_leaves(index, nodes, child_slots, spans, argument_index)


def _validate_attached_target_receiver(index, call, call_index, nodes,
                                       child_slots, spans):
    """Bind an admitted receiver node kind and payload to its exact source.

    The normal named-call route does not authenticate Path/Var kind-specific
    source meaning.  This check is deliberately local to the newly admitted
    attached-block route, after its source owner has been established.
    """
    if call.receiver is None:
        return
    call_children = child_slots[call_index]
    if not call_children:
        raise ValueError("attached receiver Call has no receiver child")
    receiver_index = call_children[0]
    start, end = call.receiver
    if spans[receiver_index] != (start, end):
        raise ValueError("attached receiver node span differs from source-derived receiver")
    _validate_source_receiver_expression(
        index, nodes, child_slots, spans, receiver_index,
    )


def _validate_simple_callback(index, nodes, child_slots, spans, callback_index, do_start):
    callback = nodes[callback_index]
    callback_span = spans[callback_index]
    source = index.source
    if callback_span[1] > do_start or not _only_horizontal(source[callback_span[1]:do_start]):
        raise ValueError("attached callback is not horizontally adjacent to do")
    if callback.get("kind") != "Call":
        raise ValueError("attached callback node is not a source call")
    _validate_source_receiver_expression(
        index, nodes, child_slots, spans, callback_index,
    )


def _validate_method_source_owner(index, nodes, child_slots, spans, parents,
                                 parent_slots, method_body_index, source_owner_index,
                                 scope_pairs):
    method_index = parents[method_body_index]
    if method_index < 0:
        raise ValueError("attached callback MethodBody is detached from its MethodDef")
    method = nodes[method_index]
    if (method.get("kind") != "MethodDef" or parent_slots[method_body_index] != 1
            or len(child_slots[method_index]) != 2
            or child_slots[method_index][1] != method_body_index
            or nodes[child_slots[method_index][0]].get("kind") != "MethodSignature"):
        raise ValueError("attached callback MethodBody has no receiver-free MethodDef owner")
    signature_index = child_slots[method_index][0]
    method_name = method.get("name")
    method_name_span = _span(method.get("name_span"))
    method_start, method_end = spans[method_index]
    candidates = []
    for opener, closer in scope_pairs.items():
        if (index.tokens[opener].text == b"def"
                and index.tokens[opener].start == method_start
                and index.tokens[closer].end == method_end):
            candidates.append((opener, closer))
    if len(candidates) != 1:
        raise ValueError("MethodDef span does not identify one exact source method")
    def_index, method_end_index = candidates[0]
    def_token = index.tokens[def_index]
    method_token = index.tokens[def_index + 1] if def_index + 1 < len(index.tokens) else None
    end_token = index.tokens[method_end_index]
    if (method_token is None
            or not (method_token.identifier or method_token.text in (b"==", b"!=", b"<", b"<=", b">", b">="))
            or not _valid_method_name(method_token.text)
            or method_name != method_token.text.decode("utf-8", "strict")
            or method_name_span != (method_token.start, method_token.end)
            or spans[method_index] != (def_token.start, end_token.end)
            or _span(method.get("end_span")) != (end_token.start, end_token.end)
            or not _neutral(method, allowed=("name", "name_span", "end_span"))):
        raise ValueError("MethodDef header/name/end metadata differs from source")

    # The focused helper binds parameters and an optional result subtree to
    # source while this owner guard remains responsible for receiver-free
    # MethodDef identity and ancestry.
    signature_source = _method_signature_source_validator()(
        index, nodes, child_slots, spans, signature_index, def_index,
        method_name_span,
    )
    signature_end = signature_source["span"][1]

    body_start_index = index._method_body_start(def_index)
    if body_start_index is None:
        raise ValueError("source method body start is ambiguous")
    body_end_index = index._method_body_end(body_start_index)
    if body_end_index != method_end_index:
        raise ValueError("source-derived MethodBody does not end at the MethodDef end token")
    body_start = index.tokens[body_start_index].start
    if body_end_index <= body_start_index:
        raise ValueError("attached callback MethodBody has no source statement")
    body_end = index.tokens[body_end_index - 1].end
    if spans[method_body_index] != (body_start, body_end):
        raise ValueError("MethodBody span does not cover the complete source-derived body")
    if not _trivia_only(index.source[body_end:index.tokens[body_end_index].start]):
        raise ValueError("MethodBody trailing source corridor is not trivia")
    # Visibility is checked in both directions: source modifiers require a
    # matching tree wrapper, and a wrapper must be backed by the immediately
    # preceding authored visibility keyword.
    member_index = method_index
    method_parent = parents[method_index]
    prior_index = def_index - 1
    source_visibility = None
    if prior_index >= 0 and index.tokens[prior_index].text in (b"private", b"protected", b"public"):
        source_visibility = index.tokens[prior_index]
    has_wrapper = method_parent >= 0 and nodes[method_parent].get("kind") == "VisibilityModifier"
    if source_visibility is not None and not has_wrapper:
        raise ValueError("source visibility modifier is missing its candidate wrapper")
    if has_wrapper:
        wrapper = nodes[method_parent]
        visibility = wrapper.get("visibility")
        expected = {b"private": "Private", b"protected": "Protected", b"public": "Public"}
        keyword = source_visibility.text if source_visibility is not None else None
        if (keyword is None or expected[keyword] != visibility
                or child_slots[method_parent] != [method_index]
                or spans[method_parent] != (source_visibility.start, spans[method_index][1])
                or not _neutral(wrapper, allowed=("visibility",))
                or not _trivia_only(index.source[source_visibility.end:def_token.start])):
            raise ValueError("attached callback visibility wrapper differs from source")
        member_index = method_parent
    nominal_body_index = parents[member_index]
    if (nominal_body_index < 0 or nodes[nominal_body_index].get("kind") != "NominalBody"
            or parent_slots[member_index] < 0):
        raise ValueError("attached callback method is not a direct nominal member")
    owner_index = parents[nominal_body_index]
    if (owner_index != source_owner_index or owner_index < 0
            or nodes[owner_index].get("kind") not in ("ClassDef", "ModuleDef")
            or not child_slots[owner_index] or child_slots[owner_index][-1] != nominal_body_index):
        raise ValueError("attached callback nominal source owner differs from candidate owner")
    _validate_source_nominal_owner(
        index, nodes, child_slots, spans, owner_index,
        nominal_body_index, def_index, scope_pairs,
    )

    # Exact source statements in MethodBody prevent a raw candidate from
    # moving a nested callback out of its authored method/block context.
    body_ranges = _statement_ranges(index, body_start, body_end, scope_pairs)
    body_children = child_slots[method_body_index]
    if (len(body_children) == 1
            and nodes[body_children[0]].get("kind") == "Expressions"):
        expression_index = body_children[0]
        if spans[expression_index] != (body_start, body_end):
            raise ValueError("sole MethodBody Expressions wrapper does not cover the exact body")
        body_children = child_slots[expression_index]
    child_ranges = [spans[child] for child in body_children]
    if child_ranges != body_ranges:
        raise ValueError("MethodBody direct children omit or reorder source statements")
    return method_index


def _validate_simple_assignment(index, statement_span, call_span, nodes,
                                child_slots, spans, assignment_index, call_index,
                                parents, parent_slots, block_index, *, rhs_index=None):
    source = index.source
    assignment = nodes[assignment_index]
    children = child_slots[assignment_index]
    expected_rhs_index = call_index if rhs_index is None else rhs_index
    rhs_start = spans[expected_rhs_index][0]
    if rhs_index is not None and spans[expected_rhs_index][1] != statement_span[1]:
        raise ValueError("Begin is not the complete source-authenticated Assign.value")
    if (assignment.get("kind") != "Assign" or len(children) != 2
            or children[1] != expected_rhs_index or parents[assignment_index] != block_index
            or parent_slots[assignment_index] < 0
            or spans[assignment_index] != statement_span):
        raise ValueError("named Call or Begin is not the complete RHS of a direct Block Assign")
    lhs = nodes[children[0]]
    if lhs.get("kind") != "Var":
        raise ValueError("attached named Call assignment target is not a simple local Var")
    name = lhs.get("name")
    lhs_span = spans[children[0]]
    try:
        name_bytes = name.encode("utf-8", "strict") if type(name) is str else None
    except UnicodeEncodeError:
        name_bytes = None
    if (name_bytes is None or not _valid_local_name(name_bytes)
            or source[lhs_span[0]:lhs_span[1]] != name_bytes
            or lhs_span[0] != statement_span[0]
            or child_slots[children[0]]
            or not _neutral(lhs, allowed=("name",))
            or not _neutral(assignment)):
        raise ValueError("attached named Call assignment source target is not authenticated")
    between = source[lhs_span[1]:rhs_start]
    between_tokens = [token for token in index.tokens
                      if lhs_span[1] <= token.start and token.end <= rhs_start]
    if (len(between_tokens) != 1 or between_tokens[0].text != b"="
            or not _only_horizontal(source[lhs_span[1]:between_tokens[0].start])
            or not _only_horizontal(source[between_tokens[0].end:rhs_start])):
        raise ValueError("attached assignment is not one exact simple '=' corridor")
    return lhs_span


def _validate_source_type_parameter_list(index, nodes, child_slots, spans,
                                         list_index, cursor_index):
    """Bind one admitted nominal TypeParameterList to its source delimiters."""
    node = nodes[list_index]
    children = child_slots[list_index]
    span = spans[list_index]
    if (node.get("kind") != "TypeParameterList" or not children
            or not _neutral(node)):
        raise ValueError("nominal TypeParameterList shape is outside the source profile")
    if cursor_index >= len(index.tokens) or index.tokens[cursor_index].text != b"(":
        raise ValueError("nominal TypeParameterList has no authored opening parenthesis")
    closing_index = index.matching.get(cursor_index)
    if closing_index is None or closing_index <= cursor_index:
        raise ValueError("nominal TypeParameterList delimiters are unbalanced")
    opening, closing = index.tokens[cursor_index], index.tokens[closing_index]
    if span != (opening.start, closing.end):
        raise ValueError("nominal TypeParameterList span differs from source delimiters")

    source_names = []
    expect_name = True
    cursor = cursor_index + 1
    previous_end = opening.end
    while cursor < closing_index:
        token = index.tokens[cursor]
        if expect_name:
            if not token.identifier or not _valid_constant_segment(token.text):
                raise ValueError("nominal type parameter is not a constant identifier")
            if not _only_horizontal(index.source[previous_end:token.start]):
                raise ValueError("nominal type parameter gap is outside horizontal trivia")
            source_names.append((token.text.decode("utf-8", "strict"),
                                 (token.start, token.end)))
            previous_end = token.end
            expect_name = False
        elif token.text == b",":
            if not _only_horizontal(index.source[previous_end:token.start]):
                raise ValueError("nominal type parameter separator gap is outside horizontal trivia")
            previous_end = token.end
            expect_name = True
        else:
            raise ValueError("nominal type parameter list has an unexpected token")
        cursor += 1
    if not source_names:
        raise ValueError("nominal TypeParameterList cannot be empty")
    # A trailing comma is admitted by NominalDeclarationParser.
    if expect_name and index.tokens[closing_index - 1].text != b",":
        raise ValueError("nominal TypeParameterList ends in an empty parameter")
    if len(children) != len(source_names):
        raise ValueError("nominal TypeParameter children differ from the source list")
    seen = set()
    for child_index, (expected_name, expected_span) in zip(children, source_names, strict=True):
        child = nodes[child_index]
        name = child.get("name")
        if (expected_name in seen or child.get("kind") != "TypeParameter"
                or child_slots[child_index] or name != expected_name
                or spans[child_index] != expected_span
                or not _neutral(child, allowed=("name",))):
            raise ValueError("nominal TypeParameter identity/order differs from source")
        seen.add(expected_name)
    if not _only_horizontal(index.source[previous_end:closing.start]):
        raise ValueError("nominal TypeParameterList closing corridor is outside horizontal trivia")
    return closing_index + 1


def _validate_source_nominal_owner(index, nodes, child_slots, spans, owner_index,
                                   nominal_body_index, def_index, scope_pairs):
    """Authenticate the nearest class/module/struct source shell and children."""
    source_nominals = [
        (opener, closer) for opener, closer in scope_pairs.items()
        if index.tokens[opener].text in (b"class", b"module", b"struct", b"enum")
        and opener < def_index < closer
    ]
    if not source_nominals:
        raise ValueError("attached callback method has no enclosing source nominal")
    owner_open, owner_close = min(
        source_nominals,
        key=lambda pair: index.tokens[pair[1]].end - index.tokens[pair[0]].start,
    )
    owner_token = index.tokens[owner_open]
    owner_end = index.tokens[owner_close]
    owner = nodes[owner_index]
    owner_kind = owner_token.text
    if owner_kind == b"enum":
        raise ValueError("nearest source nominal is an enum outside this method-owner route")

    expected_node_kind = "ModuleDef" if owner_kind == b"module" else "ClassDef"
    is_struct = owner_kind == b"struct"
    abstract_token = (index.tokens[owner_open - 1]
                      if owner_open > 0 and index.tokens[owner_open - 1].text == b"abstract"
                      else None)
    is_abstract = abstract_token is not None
    declaration_start = abstract_token.start if abstract_token is not None else owner_token.start
    if abstract_token is not None and (
            owner_kind != b"class"
            or not _trivia_only(index.source[abstract_token.end:owner_token.start])):
        raise ValueError("abstract nominal prefix is outside the exact class-header profile")
    if (owner.get("kind") != expected_node_kind
            or owner.get("is_struct") is not is_struct
            or owner.get("is_abstract") is not is_abstract
            or spans[owner_index] != (declaration_start, owner_end.end)
            or _span(owner.get("end_span")) != (owner_end.start, owner_end.end)
            or not _neutral(owner, allowed=("is_struct", "is_abstract", "end_span"))):
        raise ValueError("nominal owner kind/flags/span/end differ from source")

    children = child_slots[owner_index]
    if (not children or children[-1] != nominal_body_index
            or nodes[nominal_body_index].get("kind") != "NominalBody"):
        raise ValueError("nominal owner does not end in its direct NominalBody")
    if owner_kind == b"module" and (is_struct or is_abstract):
        raise ValueError("ModuleDef carries class-only source flags")
    if owner_kind == b"struct" and is_abstract:
        raise ValueError("struct cannot carry abstract class syntax")

    expected_slots = [children[0]]
    path_index = children[0]
    _validate_source_path(index, nodes, child_slots, spans, path_index)
    path_start, path_end = spans[path_index]
    if (path_start < owner_token.end
            or not _trivia_only(index.source[owner_token.end:path_start])):
        raise ValueError("nominal kind-to-Path corridor differs from source header")

    cursor = _source_token_at(index, path_end)
    if cursor is None:
        cursor = next((position for position, token in enumerate(index.tokens)
                       if token.start >= path_end), len(index.tokens))
    child_cursor = 1
    if cursor < len(index.tokens) and index.tokens[cursor].text == b"(":
        if child_cursor >= len(children) - 1:
            raise ValueError("source nominal type parameters are absent from candidate children")
        list_index = children[child_cursor]
        cursor = _validate_source_type_parameter_list(
            index, nodes, child_slots, spans, list_index, cursor,
        )
        expected_slots.append(list_index)
        child_cursor += 1

    superclass_seen = False
    while cursor < len(index.tokens) and index.tokens[cursor].start < spans[nominal_body_index][0]:
        token = index.tokens[cursor]
        if token.text == b"<" and owner_kind in (b"class", b"struct"):
            if superclass_seen:
                raise ValueError("nominal source header has more than one superclass path")
            if child_cursor >= len(children) - 1:
                raise ValueError("source superclass is absent from candidate nominal children")
            path_index = children[child_cursor]
            _validate_source_path(index, nodes, child_slots, spans, path_index)
            path_start, path_end = spans[path_index]
            if (path_start < token.end
                    or not _trivia_only(index.source[token.end:path_start])):
                raise ValueError("nominal superclass path does not follow its exact '<' token")
            expected_slots.append(path_index)
            cursor = next((position for position, item in enumerate(index.tokens)
                           if item.start >= path_end), len(index.tokens))
            child_cursor += 1
            superclass_seen = True
            continue
        if token.text == b";":
            # NominalDeclarationParser consumes semicolons as declaration
            # separators after the optional type-parameter/superclass header.
            cursor += 1
            continue
        if token.start >= spans[nominal_body_index][0]:
            break
        # Trivia is represented only by gaps between lexer tokens. Any token
        # other than the one supported type-parameter or superclass shell is
        # an unmodeled nominal-header form and fails closed.
        raise ValueError("nominal source header has unrepresented syntax")

    if child_cursor != len(children) - 1:
        raise ValueError("candidate nominal children contain an unrecognized header node")
    body_start = spans[nominal_body_index][0]
    header_end = (spans[expected_slots[-1]][1] if len(expected_slots) > 1
                  else spans[children[0]][1])
    if not _trivia_only(index.source[header_end:body_start], allow_semicolon=True):
        raise ValueError("nominal header/body separator is not source trivia")
    return owner_open


def validate_attached_block_named_call(index, call, call_index, occurrence,
                                       nodes, child_slots, spans, parents,
                                       parent_slots, *, begin_rhs_index=None):
    """Validate source/candidate ownership; return False only outside any do body."""
    source = index.source
    if begin_rhs_index is not None:
        if (type(begin_rhs_index) is not int
                or not 0 <= begin_rhs_index < len(nodes)
                or call_index != begin_rhs_index
                or nodes[begin_rhs_index].get("kind") != "BeginRescue"
                or spans[begin_rhs_index] != (call.start, call.end)
                or occurrence.key_start != call.start):
            raise ValueError("Begin assignment bridge does not name one exact BeginRescue RHS")
    scope_pairs = _scope_pairs(index)
    do_pairs = [
        (opener, closer) for opener, closer in scope_pairs.items()
        if index.tokens[opener].text == b"do"
        and index.tokens[opener].start < occurrence.key_start < index.tokens[closer].end
    ]
    if not do_pairs:
        return False
    do_index, end_index = min(do_pairs, key=lambda pair: pair[1] - pair[0])
    do_token = index.tokens[do_index]
    end_token = index.tokens[end_index]
    if do_token.line_before or do_index == 0:
        raise ValueError("attached-block do token has no same-line callback source")

    block_candidates = [
        node_index for node_index, node in enumerate(nodes)
        if node.get("kind") == "Block" and spans[node_index] == (do_token.start, end_token.end)
    ]
    if len(block_candidates) != 1:
        raise ValueError("authored do/end has no unique exact Block candidate")
    block_index = block_candidates[0]
    block = nodes[block_index]
    if (_span(block.get("end_span")) != (end_token.start, end_token.end)
            or not _neutral(block, allowed=("end_span", "header_span", "block_parameters"))):
        raise ValueError("Block end/metadata differs from the exact source delimiter")
    header_end = _validate_block_header(index, block, spans[block_index])
    if header_end > end_token.start:
        raise ValueError("Block header extends into its body/end")

    body_ranges = _statement_ranges(index, header_end, end_token.start, scope_pairs)
    block_children = child_slots[block_index]
    if [spans[child] for child in block_children] != body_ranges:
        raise ValueError("Block direct children omit, reorder, or absorb source statements")

    target_stmt = next((slot for slot, bounds in enumerate(body_ranges)
                        if bounds[0] <= call.start and call.end <= bounds[1]), None)
    if target_stmt is None:
        raise ValueError("named Call source does not belong to a direct Block statement")
    statement_span = body_ranges[target_stmt]
    statement_node = block_children[target_stmt]
    if statement_span == (call.start, call.end):
        if begin_rhs_index is not None:
            raise ValueError("Begin assignment bridge reached a direct Block statement")
        if statement_node != call_index or nodes[statement_node].get("kind") != "Call":
            raise ValueError("direct Block Call child differs from the source named Call")
    else:
        _validate_simple_assignment(
            index, statement_span, (call.start, call.end), nodes, child_slots,
            spans, statement_node, call_index, parents, parent_slots, block_index,
            rhs_index=begin_rhs_index,
        )

    call_block_candidates = [
        parent_index for parent_index, children in enumerate(child_slots)
        if nodes[parent_index].get("kind") == "CallWithBlock"
        and len(children) == 2 and children[1] == block_index
    ]
    if len(call_block_candidates) != 1:
        raise ValueError("Block is not the unique second child of a CallWithBlock")
    call_block_index = call_block_candidates[0]
    call_block = nodes[call_block_index]
    callback_index = child_slots[call_block_index][0]
    if (parents[block_index] != call_block_index or parent_slots[block_index] != 1
            or spans[call_block_index] != (spans[callback_index][0], end_token.end)
            or not _neutral(call_block)):
        raise ValueError("CallWithBlock wrapper does not match callback and do/end source spans")
    _validate_simple_callback(index, nodes, child_slots, spans, callback_index, do_token.start)

    statement_parent = parents[call_block_index]
    if statement_parent < 0 or parent_slots[call_block_index] < 0:
        raise ValueError("CallWithBlock has no MethodBody source owner")
    if nodes[statement_parent].get("kind") == "Expressions":
        method_body_index = parents[statement_parent]
        if (method_body_index < 0 or nodes[method_body_index].get("kind") != "MethodBody"
                or child_slots[method_body_index] != [statement_parent]
                or spans[statement_parent] != spans[method_body_index]):
            raise ValueError("CallWithBlock Expressions is not the sole complete MethodBody wrapper")
    elif nodes[statement_parent].get("kind") == "MethodBody":
        method_body_index = statement_parent
    else:
        raise ValueError("CallWithBlock is outside direct MethodBody statement ownership")
    method_index = parents[method_body_index]
    if method_index < 0 or len(child_slots[method_index]) != 2:
        raise ValueError("CallWithBlock source owner has no MethodDef")
    member_index = method_index
    member_parent = parents[method_index]
    if member_parent >= 0 and nodes[member_parent].get("kind") == "VisibilityModifier":
        member_index = member_parent
    nominal_body_index = parents[member_index]
    owner_index = parents[nominal_body_index] if nominal_body_index >= 0 else -1
    _validate_method_source_owner(
        index, nodes, child_slots, spans, parents, parent_slots,
        method_body_index, owner_index, scope_pairs,
    )
    if begin_rhs_index is None:
        _validate_attached_target_receiver(index, call, call_index, nodes, child_slots, spans)
    return True
