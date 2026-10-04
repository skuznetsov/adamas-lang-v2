"""Focused full-AST projection for the measured call-attached-block corridor.

This module is deliberately a projector helper, not a parser. It validates the
candidate's source-owned CallWithBlock topology before emitting Crystal's
Call/Block AST nodes.
"""

from __future__ import annotations

from typing import Any


class ProjectionError(ValueError):
    """A candidate CallWithBlock cannot be represented by the selected AST profile."""


_CALL_FIELDS = frozenset({
    "ref", "kind", "span", "name", "call_form", "name_span",
    "path_is_absolute", "is_struct", "is_abstract", "children",
})
_CALL_BLOCK_FIELDS = frozenset({
    "ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children",
})
_BLOCK_FIELDS = frozenset({
    "ref", "kind", "span", "end_span", "path_is_absolute", "is_struct", "is_abstract", "children",
})
_FALSE_FLAGS = ("path_is_absolute", "is_struct", "is_abstract")


def _fail(message: str) -> None:
    raise ProjectionError(message)


def _span(projector: Any, raw: dict[str, Any], field: str = "span") -> tuple[int, int]:
    return projector._span(raw, field)


def _kind(projector: Any, raw: dict[str, Any]) -> str:
    return projector._child_kind(raw)


def _children(projector: Any, raw: dict[str, Any]) -> list[dict[str, Any]]:
    return projector._children(raw)


def _valid_flags(raw: dict[str, Any]) -> bool:
    return all(raw.get(flag) is False for flag in _FALSE_FLAGS)


def _valid_name(projector: Any, name: Any) -> bool:
    return isinstance(name, str) and bool(name) and projector._valid_method_name(name)


def _is_class_variable_op_assign(projector: Any, raw: dict[str, Any]) -> bool:
    if _kind(projector, raw) != "OpAssign":
        return False
    children = _children(projector, raw)
    return len(children) == 2 and _kind(projector, children[0]) == "ClassVariable"


def _is_supported_statement(projector: Any, raw: dict[str, Any], *, nested: bool) -> bool:
    """Check the measured direct/local-RHS block statement grammar recursively."""
    kind = _kind(projector, raw)
    children = _children(projector, raw)
    if _is_class_variable_op_assign(projector, raw):
        return True
    if (
        nested and kind == "Call" and
        projector.def_field_schema == "call-block-full-ast-v1" and
        projector.ast_field_schema == "generic-types-v2" and
        projector.property_schema == "property-nominal-v1" and
        set(raw) == _CALL_FIELDS and _valid_flags(raw) and
        raw.get("name") == "property" and raw.get("call_form") == "ImplicitArguments" and
        len(children) == 1 and _kind(projector, children[0]) == "Call" and
        set(children[0]) == _CALL_FIELDS and
        _valid_flags(children[0]) and children[0].get("call_form") == "Implicit" and
        _valid_name(projector, children[0].get("name")) and
        not _children(projector, children[0])
    ):
        # This single ordinary command-call shape is needed by the measured
        # Property-profile block fixture; normal Call emission validates its
        # exact source spans and token ownership after this structural gate.
        return True
    if kind == "Assign":
        if len(children) != 2 or _kind(projector, children[0]) != "Var":
            return False
        value = children[1]
        if _is_class_variable_op_assign(projector, value):
            return True
        return _kind(projector, value) == "CallWithBlock" and _valid_call_with_block_shape(projector, value, nested=True)
    if kind == "CallWithBlock":
        return nested and _valid_call_with_block_shape(projector, raw, nested=True)
    return False


def _valid_call_with_block_shape(projector: Any, raw: dict[str, Any], *, nested: bool) -> bool:
    if (_kind(projector, raw) != "CallWithBlock" or set(raw) != _CALL_BLOCK_FIELDS or
            not _valid_flags(raw)):
        return False
    children = _children(projector, raw)
    if len(children) != 2 or [_kind(projector, child) for child in children] != ["Call", "Block"]:
        return False
    call, block = children
    if (set(call) != _CALL_FIELDS or not _valid_flags(call) or call.get("call_form") != "Receiver" or
            not _valid_name(projector, call.get("name"))):
        return False
    if len(_children(projector, call)) != 1:
        return False
    if (set(block) != _BLOCK_FIELDS or not _valid_flags(block) or
            len(_children(projector, block)) != 1):
        return False
    return True


def _trivia_ends_at(projector: Any, start: int, end: int) -> bool:
    return start < end and projector._skip_syntax_trivia(start, end) == end


def _keyword_boundary(source: bytes, end: int) -> bool:
    if end >= len(source):
        return True
    byte = source[end]
    return not (
        byte == 0x5F or 0x30 <= byte <= 0x39 or 0x41 <= byte <= 0x5A or
        0x61 <= byte <= 0x7A or byte >= 0x80 or byte in (0x21, 0x3F)
    )


def _validate_call(projector: Any, call: dict[str, Any]) -> tuple[dict[str, Any], tuple[int, int], tuple[int, int]]:
    name = call.get("name")
    name_span = _span(projector, call, "name_span")
    call_span = _span(projector, call)
    receiver = _children(projector, call)[0]
    receiver_span = _span(projector, receiver)
    if (not _valid_name(projector, name) or name_span[0] >= name_span[1] or
            call_span != (receiver_span[0], name_span[1]) or
            projector.source[name_span[0]:name_span[1]] != name.encode("utf-8") or
            not _keyword_boundary(projector.source, name_span[1])):
        _fail("CallWithBlock receiver Call must own its exact complete method name")

    # The measured call corridor is receiver, one dot, optional syntax trivia,
    # and the method name. Trivia may surround the dot but cannot contain a
    # second token or statement separator.
    dot = projector._skip_syntax_trivia(receiver_span[1], name_span[0])
    if dot is None or dot >= name_span[0] or projector.source[dot:dot + 1] != b".":
        _fail("CallWithBlock receiver Call requires one source-owned dot")
    if projector._skip_syntax_trivia(dot + 1, name_span[0]) != name_span[0]:
        _fail("CallWithBlock receiver dot must be followed only by syntax trivia")
    return receiver, call_span, name_span


def _validate_block(projector: Any, block: dict[str, Any]) -> tuple[dict[str, Any], tuple[int, int]]:
    block_span = _span(projector, block)
    end_span = _span(projector, block, "end_span")
    body = _children(projector, block)[0]
    body_kind = _kind(projector, body)
    body_children = _children(projector, body)
    if body_kind == "Expressions":
        if len(body_children) != 1:
            _fail("CallWithBlock Block supports one measured body statement")
        statement = body_children[0]
        body_start, body_end = _span(projector, body)
        if _span(projector, statement) != (body_start, body_end):
            _fail("CallWithBlock Block Expressions must exactly own its one statement")
        projector._claim_ref(body)
    else:
        statement = body

    if not _is_supported_statement(projector, statement, nested=True):
        _fail("CallWithBlock Block body is outside the admitted class-variable statement corridor")

    if (block_span[0] >= block_span[1] or end_span[0] >= end_span[1] or
            end_span[1] != block_span[1] or projector.source[end_span[0]:end_span[1]] != b"end" or
            not _keyword_boundary(projector.source, end_span[1])):
        _fail("Block must own its exact closing end token")
    if projector.source[block_span[0]:block_span[0] + 2] != b"do":
        _fail("Block must begin with its exact do token")
    do_end = block_span[0] + 2
    body_start = _span(projector, body)[0]
    if not _trivia_ends_at(projector, do_end, body_start):
        _fail("Block do token must be separated from its body by complete syntax trivia")
    body_end = _span(projector, body)[1]
    if not _trivia_ends_at(projector, body_end, end_span[0]):
        _fail("Block body must be separated from its closing end by complete syntax trivia")
    return statement, block_span


def project_call_with_block(projector: Any, raw: dict[str, Any], context: str):
    """Project one admitted candidate CallWithBlock to Crystal::Call + Block."""
    original_schema = (
        projector.def_field_schema == "call-block-full-ast-v1" and
        projector.ast_field_schema == "call-block-full-ast-v1"
    )
    property_schema = (
        projector.def_field_schema == "call-block-full-ast-v1" and
        projector.ast_field_schema == "generic-types-v2" and
        projector.property_schema == "property-nominal-v1"
    )
    if not original_schema and not property_schema:
        _fail("CallWithBlock requires the explicit call-block-full-ast-v1 Def and AST schemas")
    if context not in {"method-statement", "method-block-statement", "method-block-assign-value"}:
        _fail("CallWithBlock is only admitted in a method statement or local-assignment RHS slot")
    if not _valid_call_with_block_shape(projector, raw, nested=context != "method-statement"):
        _fail("CallWithBlock requires the exact measured receiver Call and Block children")

    call, block = _children(projector, raw)
    receiver, call_span, name_span = _validate_call(projector, call)
    statement, block_span = _validate_block(projector, block)
    receiver_span = _span(projector, receiver)
    wrapper_span = _span(projector, raw)
    if (wrapper_span != (receiver_span[0], block_span[1]) or call_span[1] >= block_span[0] or
            not _trivia_ends_at(projector, call_span[1], block_span[0])):
        _fail("CallWithBlock must own its receiver Call, complete trivia, and final Block")

    call_name = call["name"]
    call_id = projector.next_id
    projector._claim_ref(call)
    projector._claim_ref(block)
    if property_schema:
        # generic-types-v2 records the owning Call relationship as a Block
        # flag pair. The Call is emitted as this Block's direct parent below.
        block_fields = {
            "arg_count": 0,
            "splat_index": None,
            "has_unpacks": False,
            "has_call": True,
        }
    else:
        # Preserve the original call-block-full-ast-v1 field vocabulary.
        block_fields = {
            "owner_call_id": call_id,
            "arg_count": 0,
            "splat_index": None,
            "unpack_indices": None,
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
                children=[(
                    "body",
                    lambda: projector.emit(
                        statement,
                        context="method-block-statement" if _kind(projector, statement) in {"Assign", "CallWithBlock"}
                        else "method-statement",
                    ),
                )],
            )),
        ],
    )
