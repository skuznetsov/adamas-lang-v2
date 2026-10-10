"""Source-authentic projection for authored parameters on ordinary Crystal blocks.

This is a narrow AST serializer for the call-block-params-v1 wire schema. It
does not affect parser admission or the historical parameterless-block schema.
"""

from __future__ import annotations

from typing import Any


class BlockParameterProjectionError(ValueError):
    """A block-parameter wire cannot be reconstructed from its source bytes."""


_BLOCK_FIELDS = frozenset({
    "ref", "kind", "span", "end_span", "path_is_absolute", "is_struct",
    "is_abstract", "children", "block_parameters", "header_span",
})
_FULL_AST_BLOCK_SCHEMA = "source-span-full-ast-block-v1"


def _fail(message: str) -> None:
    raise BlockParameterProjectionError(message)


def _span(projector: Any, raw: dict[str, Any], field: str = "span") -> tuple[int, int]:
    return projector._span(raw, field)


def _kind(projector: Any, raw: dict[str, Any]) -> str:
    return projector._child_kind(raw)


def _children(projector: Any, raw: dict[str, Any]) -> list[dict[str, Any]]:
    return projector._children(raw)


def _flags_false(raw: dict[str, Any]) -> bool:
    return all(raw.get(name) is False for name in ("path_is_absolute", "is_struct", "is_abstract"))


def _skip(projector: Any, start: int, end: int) -> int:
    if not 0 <= start <= end <= len(projector.source):
        _fail("Block parameter header gap is outside source")
    if any(byte not in (0x20, 0x09) for byte in projector.source[start:end]):
        _fail("Block parameter header accepts horizontal space only")
    return end


def _skip_complete_trivia(projector: Any, start: int, end: int) -> int:
    """Accept ordinary Crystal trivia only outside the parameter header."""
    if not 0 <= start <= end <= len(projector.source):
        _fail("Block parameter trivia gap is outside source")
    if projector._skip_syntax_trivia(start, end) != end:
        _fail("Block parameter trivia gap contains unsupported source")
    return end


def _identifier_end(source: bytes, start: int, limit: int) -> int:
    """Return the end of a bounded ASCII local identifier, or fail closed."""
    if start >= limit:
        _fail("Block parameter header is missing an authored local name")
    first = source[start]
    if not (0x61 <= first <= 0x7A or first == 0x5F):
        _fail("Block parameter names must use the measured ASCII local-name form")
    cursor = start + 1
    while cursor < limit:
        byte = source[cursor]
        if (0x41 <= byte <= 0x5A or 0x61 <= byte <= 0x7A or
                0x30 <= byte <= 0x39 or byte == 0x5F):
            cursor += 1
        else:
            break
    if first == 0x5F and cursor == start + 1:
        _fail("a standalone underscore is not an authored block local name")
    return cursor


_RESERVED_LOCAL_NAMES = frozenset({
    "abstract", "alias", "alignof", "annotation", "as", "asm", "begin", "break", "case",
    "class", "def", "do", "else", "elsif", "end", "ensure", "enum", "extend", "false",
    "for", "fun", "if", "in", "include", "instance_alignof", "instance_sizeof", "is_a?",
    "lib", "macro", "module", "next", "nil", "nil?", "of", "offsetof", "out", "pointerof",
    "private", "protected", "require", "rescue", "respond_to?", "return", "select", "self",
    "sizeof", "struct", "super", "then", "true", "type", "typeof", "uninitialized", "union",
    "unless", "until", "verbatim", "when", "while", "with", "yield",
})


def _validate_parameter_header(
    projector: Any,
    block: dict[str, Any],
    body_start: int,
    *,
    receiver_brace_fact: Any | None = None,
    body_end: int | None = None,
) -> list[dict[str, Any]]:
    parameters = block.get("block_parameters")
    header_value = block.get("header_span")
    if not isinstance(parameters, list):
        _fail("call-block-params-v1 Block requires an ordered block_parameters list")
    block_span = _span(projector, block)
    end_span = _span(projector, block, "end_span")
    if receiver_brace_fact is not None:
        fact = receiver_brace_fact
        if (
            len(parameters) != 1
            or block_span != (fact.brace_start_byte, fact.brace_end_byte)
            or end_span != (fact.brace_end_byte - 1, fact.brace_end_byte)
            or not isinstance(header_value, list)
            or len(header_value) != 2
            or tuple(header_value) != (fact.header_start_byte, fact.header_end_byte)
            or body_end is None
            or (body_start, body_end) != (fact.body_start_byte, fact.body_end_byte)
        ):
            _fail("receiver-brace Block must match its source-authenticated brace/header/body ranges")
        parameter = parameters[0]
        expected_name_span = [fact.parameter_start_byte, fact.parameter_end_byte]
        if (
            not isinstance(parameter, dict)
            or set(parameter) != {"name", "name_span"}
            or parameter.get("name") != fact.parameter_name
            or parameter.get("name_span") != expected_name_span
            or projector.source[fact.parameter_start_byte:fact.parameter_end_byte]
            != fact.parameter_name.encode("utf-8")
        ):
            _fail("receiver-brace Block must retain its exact source-authenticated parameter")
        if (
            any(byte not in (0x20, 0x09) for byte in projector.source[block_span[0] + 1:fact.header_start_byte])
            or projector.source[fact.header_start_byte:fact.header_start_byte + 1] != b"|"
            or projector.source[fact.header_end_byte - 1:fact.header_end_byte] != b"|"
            or any(byte not in (0x20, 0x09) for byte in projector.source[fact.header_end_byte:body_start])
            or any(byte not in (0x20, 0x09) for byte in projector.source[body_end:end_span[0]])
            or b"\n" in projector.source[block_span[0]:block_span[1]]
            or b"\r" in projector.source[block_span[0]:block_span[1]]
        ):
            _fail("receiver-brace Block header, body, and closing brace must share one horizontal source line")
        if projector.source[block_span[0]:block_span[0] + 1] != b"{":
            _fail("receiver-brace Block must begin at its authored opening brace")
        return [{"name": fact.parameter_name, "name_span": expected_name_span}]
    do_end = block_span[0] + 2
    if (block_span[1] <= do_end or projector.source[block_span[0]:do_end] != b"do" or
            not _load_legacy_helper()._keyword_boundary(projector.source, do_end)):
        _fail("Block must begin with the exact do keyword")

    if not parameters:
        if header_value is not None:
            _fail("parameterless Block must carry a null header_span")
        _skip_complete_trivia(projector, do_end, body_start)
        return []

    if (not isinstance(header_value, list) or len(header_value) != 2 or
            any(type(value) is not int for value in header_value)):
        _fail("parameterized Block requires an exact half-open header_span")
    header_start, header_end = header_value
    if not block_span[0] <= do_end <= header_start < header_end <= body_start <= end_span[0]:
        _fail("Block header must lie between its do token and body")
    _skip(projector, do_end, header_start)
    source = projector.source
    if source[header_start:header_start + 1] != b"|" or source[header_end - 1:header_end] != b"|":
        _fail("Block header_span must own its opening and closing pipe tokens")

    projected_parameters: list[dict[str, Any]] = []
    seen_names: set[str] = set()
    cursor = header_start + 1
    closing_pipe = header_end - 1
    for index, parameter in enumerate(parameters):
        if not isinstance(parameter, dict) or set(parameter) != {"name", "name_span"}:
            _fail("each block_parameters entry must contain exactly name and name_span")
        name = parameter.get("name")
        name_span_value = parameter.get("name_span")
        if (not isinstance(name, str) or not name or not name.isascii() or
                not isinstance(name_span_value, list) or len(name_span_value) != 2 or
                any(type(value) is not int for value in name_span_value)):
            _fail("block parameter name and source span must be exact ASCII source facts")
        cursor = _skip(projector, cursor, min(name_span_value[0], closing_pipe))
        name_start, name_end = name_span_value
        expected_name_start = cursor
        while expected_name_start < closing_pipe and source[expected_name_start] in (0x20, 0x09):
            expected_name_start += 1
        if (name_start != expected_name_start or name_end <= name_start or name_end > closing_pipe or
                _identifier_end(source, name_start, closing_pipe) != name_end or
                source[name_start:name_end] != name.encode("ascii")):
            _fail("block parameter name_span must own its exact authored local identifier")
        if name == "_" or name in _RESERVED_LOCAL_NAMES or name in seen_names:
            _fail("block parameter name must be a unique, non-reserved local identifier")
        seen_names.add(name)
        projected_parameters.append({"name": name, "name_span": (name_start, name_end)})
        cursor = name_end
        while cursor < closing_pipe and source[cursor] in (0x20, 0x09):
            cursor += 1
        if index + 1 < len(parameters):
            if cursor >= closing_pipe or source[cursor:cursor + 1] != b",":
                _fail("ordered block parameter names must be separated by one comma")
            cursor += 1
        elif cursor != closing_pipe:
            _fail("Block header contains an unprojected parameter or token")

    if cursor != closing_pipe:
        _fail("Block header does not end after the final authored parameter")
    _skip_complete_trivia(projector, header_end, body_start)
    return projected_parameters


def _load_legacy_helper():
    import importlib.util
    import sys
    from pathlib import Path

    module_name = "_adamas_source_span_block_projection"
    module = sys.modules.get(module_name)
    if module is None:
        helper_path = Path(__file__).with_name("source_span_block_projection.py")
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            _fail("cannot load the frozen call-block structural validator")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except Exception:
            sys.modules.pop(module_name, None)
            raise
    return module


def _validate_postfix_parent(projector: Any, raw: dict[str, Any], parent: dict[str, Any]) -> None:
    if _kind(projector, parent) not in {"If", "Unless"}:
        _fail("parameterized CallWithBlock condition requires an If/Unless parent")
    parent_children = _children(projector, parent)
    if len(parent_children) != 3 or parent_children[0].get("ref") != raw.get("ref"):
        _fail("parameterized CallWithBlock must be the direct condition child")
    condition_span = _span(projector, raw)
    then_span = _span(projector, parent_children[1])
    parent_span = _span(projector, parent)
    if parent_span != (then_span[0], condition_span[1]) or then_span[1] >= condition_span[0]:
        _fail("parameterized CallWithBlock parent must have exact postfix source ownership")
    keyword = b"if" if _kind(projector, parent) == "If" else b"unless"
    gap = projector.source[then_span[1]:condition_span[0]]
    if not __import__("re").fullmatch(rb"[ \t]+" + keyword + rb"[ \t]+", gap):
        _fail("parameterized CallWithBlock condition must follow its then value via exact postfix keyword")


def project_call_with_block(
    projector: Any,
    raw: dict[str, Any],
    context: str,
    *,
    postfix_parent: dict[str, Any] | None = None,
    receiver_brace_fact: Any | None = None,
):
    """Project an exact receiver CallWithBlock, inserting authored Vars first."""
    if (not getattr(projector, "block_parameter_schema", False) or
            projector.def_field_schema != "call-block-full-ast-v1" or
            projector.ast_field_schema != "generic-types-v2"):
        _fail("Block parameter projection requires the isolated call-block-params-v1 schema")
    if context not in {
        "method-statement", "method-block-statement", "method-block-assign-value",
        "method-call-block-condition",
    }:
        _fail("CallWithBlock is outside a measured method statement, local RHS, or postfix condition slot")
    if context == "method-call-block-condition":
        if postfix_parent is None:
            _fail("CallWithBlock condition requires its authenticated postfix parent")
        _validate_postfix_parent(projector, raw, postfix_parent)
    elif postfix_parent is not None:
        _fail("postfix parent evidence is valid only for the direct condition slot")

    legacy = _load_legacy_helper()
    children = _children(projector, raw)
    if len(children) != 2:
        _fail("CallWithBlock must contain exactly a receiver Call and a Block")
    call, block = children
    if _kind(projector, block) != "Block" or set(block) != _BLOCK_FIELDS or not _flags_false(block):
        _fail("Block must use the exact call-block-params-v1 fields and false nominal flags")
    parameters_value = block.get("block_parameters")
    if not isinstance(parameters_value, list):
        _fail("call-block-params-v1 Block requires an ordered block_parameters list")
    block_children = _children(projector, block)
    if not block_children:
        _fail("Block body must contain at least one measured statement")
    if receiver_brace_fact is not None and len(block_children) != 1:
        _fail("receiver-brace Block must contain exactly one supported body expression")
    body_spans = [_span(projector, body) for body in block_children]
    body_start = body_spans[0][0]
    body_end = body_spans[-1][1]
    parameters = _validate_parameter_header(
        projector,
        block,
        body_start,
        receiver_brace_fact=receiver_brace_fact,
        body_end=body_end,
    )

    legacy_block = {key: value for key, value in block.items() if key not in {"block_parameters", "header_span"}}
    if (set(raw) != legacy._CALL_BLOCK_FIELDS or not legacy._valid_flags(raw) or
            set(call) != legacy._CALL_FIELDS or not legacy._valid_flags(call) or
            _kind(projector, call) != "Call" or _kind(projector, block) != "Block" or
            set(legacy_block) != legacy._BLOCK_FIELDS or not legacy._valid_flags(legacy_block)):
        _fail("CallWithBlock requires the exact measured receiver Call and parameterized Block fields")
    if _kind(projector, call) != "Call":
        _fail("CallWithBlock receiver child must be a Call")
    if len(_children(projector, call)) != 1:
        _fail("CallWithBlock receiver Call must contain exactly one receiver child")
    receiver, call_span, name_span = legacy._validate_call(projector, call)

    # Reuse the frozen body's complete token/statement validation when it is a
    # single supported statement. The parameter schema additionally supports
    # ordered Expressions bodies by letting the normal projector validate and
    # emit each body node in its existing expression grammar.
    block_span = _span(projector, block)
    end_span = _span(projector, block, "end_span")
    if receiver_brace_fact is not None:
        if (
            block_span != (receiver_brace_fact.brace_start_byte, receiver_brace_fact.brace_end_byte)
            or end_span != (receiver_brace_fact.brace_end_byte - 1, receiver_brace_fact.brace_end_byte)
            or projector.source[end_span[0]:end_span[1]] != b"}"
        ):
            _fail("receiver-brace Block must own its source-authenticated opening and matched closing brace")
    elif (block_span[0] >= block_span[1] or end_span[0] >= end_span[1] or
            end_span[1] != block_span[1] or projector.source[end_span[0]:end_span[1]] != b"end" or
            not legacy._keyword_boundary(projector.source, end_span[1]) or
            projector.source[block_span[0]:block_span[0] + 2] != b"do"):
        _fail("Block must own its exact do and closing end tokens")
    previous_end = body_start
    for child, (child_start, child_end) in zip(block_children, body_spans):
        if child_start < previous_end or child_end <= child_start:
            _fail("Block body children must be nonempty and source ordered")
        if projector._skip_syntax_trivia(previous_end, child_start) != child_start:
            _fail("Block body children must be separated only by syntax trivia")
        previous_end = child_end
    if receiver_brace_fact is None:
        if not legacy._trivia_ends_at(projector, body_end, end_span[0]):
            _fail("Block body must be separated from its closing end by complete syntax trivia")

    receiver_span = _span(projector, receiver)
    wrapper_span = _span(projector, raw)
    if (wrapper_span != (receiver_span[0], block_span[1]) or call_span[1] >= block_span[0] or
            not legacy._trivia_ends_at(projector, call_span[1], block_span[0])):
        _fail("CallWithBlock must own its receiver Call, complete trivia, and final Block")

    call_name = call["name"]
    call_id = projector.next_id
    projector._claim_ref(call)
    projector._claim_ref(block)

    block_children_edges = [
        (f"args[{index}]", lambda item=item: projector._make(
            "Crystal::Var", item["name_span"], {"name": item["name"], "has_doc": False}, point=True,
        ))
        for index, item in enumerate(parameters)
    ]
    if len(block_children) == 1:
        block_children_edges.append((
            "body",
            lambda: projector.emit(block_children[0], context="method-block-statement"),
        ))
    else:
        block_children_edges.append((
            "body",
            lambda: projector._expressions([
                lambda item=item: projector.emit(item, context="method-block-statement")
                for item in block_children
            ]),
        ))
    if getattr(projector, "block_ast_schema", None) == _FULL_AST_BLOCK_SCHEMA:
        block_fields = {
            "argument_count": len(parameters),
            "splat_index": None,
            "has_splat": False,
            "has_unpacks": False,
            "unpack_indices": [],
        }
    else:
        # Preserve the historical call-block-params-v1 AST vocabulary unless
        # the independent full-AST Block field selector is explicit.
        block_fields = {
            "arg_count": len(parameters),
            "splat_index": None,
            "has_unpacks": False,
            "has_call": True,
        }
    return projector._make(
        "Crystal::Call", wrapper_span,
        {
            "name": call_name,
            "name_size": len(call_name.encode("utf-8")),
            "has_obj": True,
            "visibility": "Public",
            "global": False,
            "expansion": False,
            "args_in_brackets": False,
            "has_parentheses": False,
            "has_named_args": False,
            "has_block": True,
            "has_block_arg": False,
            "has_doc": False,
        },
        name_span=name_span,
        children=[
            ("obj", lambda: projector.emit(receiver, context="expression")),
            ("block", lambda: projector._make(
            "Crystal::Block", block_span,
                block_fields,
                children=block_children_edges,
            )),
        ],
    )
