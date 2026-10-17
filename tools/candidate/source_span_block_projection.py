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
_ASSIGN_FIELDS = frozenset({
    "ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children",
})
_INSTANCE_VARIABLE_FIELDS = frozenset({
    "ref", "kind", "span", "name", "path_is_absolute", "is_struct", "is_abstract", "children",
})
_NUMBER_LITERAL_FIELDS = frozenset({
    "ref", "kind", "span", "value", "integer_literal",
    "path_is_absolute", "is_struct", "is_abstract", "children",
})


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


def _validate_method_ivar_assignment(projector: Any, raw: dict[str, Any]) -> None:
    """Validate the one measured source-owned IVar assignment in a direct block."""
    children = _children(projector, raw)
    if (_kind(projector, raw) != "Assign" or set(raw) != _ASSIGN_FIELDS or
            not _valid_flags(raw) or len(children) != 2 or
            _kind(projector, children[0]) != "InstanceVariable" or
            _kind(projector, children[1]) != "NumberLiteral"):
        _fail("method-ivar block requires the exact Assign(InstanceVariable, NumberLiteral) wire shape")

    target, number = children
    if (set(target) != _INSTANCE_VARIABLE_FIELDS or not _valid_flags(target) or
            _children(projector, target)):
        _fail("method-ivar block target must be a leaf InstanceVariable with exact false flags and no metadata")
    target_name = target.get("name")
    target_span = _span(projector, target)
    if (not isinstance(target_name, str) or not projector._valid_instance_variable_spelling(target_name) or
            target_span[0] >= target_span[1] or
            projector.source[target_span[0]:target_span[1]] != target_name.encode("utf-8")):
        _fail("method-ivar block target must own its exact source instance-variable name")

    if (set(number) != _NUMBER_LITERAL_FIELDS or not _valid_flags(number) or
            _children(projector, number)):
        _fail("method-ivar block value must be a leaf NumberLiteral with exact false flags and no metadata")
    payload = number.get("integer_literal")
    if (not isinstance(payload, dict) or set(payload) != {"kind", "raw_spelling", "value"} or
            not isinstance(payload.get("kind"), str) or
            not isinstance(payload.get("raw_spelling"), str) or
            type(payload.get("value")) is not int or number.get("value") != str(payload.get("value"))):
        _fail("method-ivar block NumberLiteral payload must use the exact measured integer fields")
    number_span = _span(projector, number)
    if (number_span[0] >= number_span[1] or
            projector.source[number_span[0]:number_span[1]].decode("utf-8") != payload["raw_spelling"]):
        _fail("method-ivar block NumberLiteral must own its exact source spelling")

    assign_span = _span(projector, raw)
    if assign_span != (target_span[0], number_span[1]):
        _fail("method-ivar block Assign span must run from its target through its NumberLiteral")
    gap_start, gap_end = target_span[1], number_span[0]
    if gap_start >= gap_end:
        _fail("method-ivar block assignment requires one source-owned equals token")
    gap = projector.source[gap_start:gap_end]
    if gap.count(b"=") != 1 or any(byte not in (0x20, 0x09, 0x3D) for byte in gap):
        _fail("method-ivar block assignment gap must contain exactly one equals token and horizontal trivia")


def _is_supported_statement(
    projector: Any,
    raw: dict[str, Any],
    *,
    nested: bool,
    allow_method_ivar_assignment: bool = False,
) -> bool:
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
        if allow_method_ivar_assignment:
            _validate_method_ivar_assignment(projector, raw)
            return True
        if len(children) != 2 or _kind(projector, children[0]) != "Var":
            return False
        value = children[1]
        if _is_class_variable_op_assign(projector, value):
            return True
        return _kind(projector, value) == "CallWithBlock" and _valid_call_with_block_shape(projector, value, nested=True)
    if kind == "CallWithBlock":
        return nested and _valid_call_with_block_shape(projector, raw, nested=True)
    return False


def _is_supported_generic_value_statement(
    projector: Any,
    wrapper: dict[str, Any],
    statement: dict[str, Any],
) -> bool:
    """Admit one block expression only through its exact GenericApplication owner plan."""
    if _kind(projector, statement) not in {"Call", "GenericApplication", "NilPredicate"}:
        return False
    plan = getattr(projector, "_generic_value_projection_plan", None)
    root = getattr(projector, "_active_projection_root", None)
    return bool(
        plan is not None
        and root is not None
        and plan.authenticates_call_with_block_body_statement(root, wrapper, statement)
        and plan.has_authenticated_expression_application(root, statement)
    )


def _is_supported_visibility_class_variable_statement(
    projector: Any,
    raw: dict[str, Any],
    *,
    nested: bool,
) -> bool:
    """Admit only the measured ClassVariable write and CallWithBlock composition."""
    kind = _kind(projector, raw)
    children = _children(projector, raw)
    if kind == "OpAssign":
        return (
            len(children) == 2
            and _kind(projector, children[0]) == "ClassVariable"
            and _kind(projector, children[1]) == "NumberLiteral"
            and raw.get("name") == "+"
        )
    if kind == "Assign":
        return (
            len(children) == 2
            and _kind(projector, children[0]) == "Var"
            and _kind(projector, children[1]) == "OpAssign"
            and _is_supported_visibility_class_variable_statement(
                projector, children[1], nested=False,
            )
        )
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


def _validate_block(
    projector: Any,
    block: dict[str, Any],
    *,
    generic_value_owner: dict[str, Any] | None = None,
    allow_method_ivar_assignment: bool = False,
    visibility_class_variable: bool = False,
) -> tuple[dict[str, Any], tuple[int, int]]:
    block_span = _span(projector, block)
    end_span = _span(projector, block, "end_span")
    body = _children(projector, block)[0]
    body_kind = _kind(projector, body)
    body_children = _children(projector, body)
    if allow_method_ivar_assignment:
        if body_kind != "Assign":
            _fail("method-ivar CallWithBlock requires one direct Assign body node")
        statement = body
    elif body_kind == "Expressions":
        if len(body_children) != 1:
            _fail("CallWithBlock Block supports one measured body statement")
        statement = body_children[0]
        body_start, body_end = _span(projector, body)
        if _span(projector, statement) != (body_start, body_end):
            _fail("CallWithBlock Block Expressions must exactly own its one statement")
        projector._claim_ref(body)
    else:
        statement = body

    supported = (
        _is_supported_generic_value_statement(projector, generic_value_owner, statement)
        if generic_value_owner is not None else
        _is_supported_visibility_class_variable_statement(projector, statement, nested=True)
        if visibility_class_variable else
        _is_supported_statement(
            projector,
            statement,
            nested=True,
            allow_method_ivar_assignment=allow_method_ivar_assignment,
        )
    )
    if not supported:
        _fail(
            "CallWithBlock Block body is outside its authenticated GenericApplication expression corridor"
            if generic_value_owner is not None else
            "CallWithBlock Block body is outside the admitted class-variable statement corridor"
        )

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


def project_call_with_block(
    projector: Any,
    raw: dict[str, Any],
    context: str,
    *,
    postfix_parent: dict[str, Any] | None = None,
    receiver_brace_fact: Any | None = None,
):
    """Project one admitted candidate CallWithBlock to Crystal::Call + Block."""
    if (receiver_brace_fact is not None and
            getattr(projector, "block_parameter_schema", None) != "call-block-params-v1"):
        _fail("receiver-brace CallWithBlock requires the explicit call-block-params-v1 selector")
    if getattr(projector, "block_parameter_schema", False):
        import importlib.util
        import sys
        from pathlib import Path

        module_name = "_adamas_source_span_block_parameter_projection"
        module = sys.modules.get(module_name)
        if module is None:
            helper_path = Path(__file__).with_name("source_span_block_parameter_projection.py")
            spec = importlib.util.spec_from_file_location(module_name, helper_path)
            if spec is None or spec.loader is None:
                raise ProjectionError("cannot load the call-block-parameter source-span projector")
            module = importlib.util.module_from_spec(spec)
            sys.modules[module_name] = module
            try:
                spec.loader.exec_module(module)
            except Exception:
                sys.modules.pop(module_name, None)
                raise
        try:
            return module.project_call_with_block(
                projector, raw, context, postfix_parent=postfix_parent,
                receiver_brace_fact=receiver_brace_fact,
            )
        except module.BlockParameterProjectionError as error:
            raise ProjectionError(str(error)) from error

    original_schema = (
        projector.def_field_schema == "call-block-full-ast-v1" and
        projector.ast_field_schema == "call-block-full-ast-v1"
    )
    property_schema = (
        projector.def_field_schema == "call-block-full-ast-v1" and
        projector.ast_field_schema == "generic-types-v2" and
        projector.property_schema == "property-nominal-v1"
    )
    method_ivar_schema = (
        projector.def_field_schema == "call-block-full-ast-v1" and
        projector.ast_field_schema == "generic-types-v2" and
        projector.method_ivar_assignment_schema == "method-ivar-assignment-v1"
    )
    visibility_class_variable_schema = (
        projector.def_field_schema == "call-block-full-ast-v1" and
        projector.ast_field_schema == "generic-types-v2" and
        projector.visibility_receiver_class_variable_schema == "visibility-receiver-class-variable-v1"
    )
    generic_value_schema = (
        projector.def_field_schema == "call-block-full-ast-v1" and
        projector.ast_field_schema == "generic-types-v2" and
        getattr(projector, "generic_value_schema", None) == "generic-value-v1"
    )
    visibility_class_variable_owner_context = (
        visibility_class_variable_schema
        and context in {
            "visibility-classvar-method-statement",
            "visibility-classvar-block-statement",
        }
        and projector._active_visibility_receiver_class_variable_owner is not None
    )
    if (not original_schema and not property_schema and not method_ivar_schema and
            not visibility_class_variable_schema and not generic_value_schema):
        _fail("CallWithBlock requires the explicit call-block-full-ast-v1 Def and AST schemas")
    if generic_value_schema:
        plan = projector._generic_value_projection_plan
        root = projector._active_projection_root
        if (
            context not in {"method-statement", "method-block-assign-value"}
            or root is None
            or plan is None
            or not plan.authenticates_call_with_block(root, raw, context)
        ):
            _fail("generic-value CallWithBlock requires its exact authenticated MethodBody owner")
    elif method_ivar_schema:
        if context != "method-ivar-method-statement":
            _fail("method-ivar CallWithBlock requires its direct nominal MethodBody owner slot")
    elif visibility_class_variable_schema and context.startswith("visibility-classvar-"):
        if not visibility_class_variable_owner_context:
            _fail("visibility ClassVariable CallWithBlock requires its active exact visible-self method owner")
    elif context not in {"method-statement", "method-block-statement", "method-block-assign-value"}:
        _fail("CallWithBlock is only admitted in a method statement or local-assignment RHS slot")
    direct_method_statement = context in {"method-statement", "visibility-classvar-method-statement"}
    if not _valid_call_with_block_shape(projector, raw, nested=not direct_method_statement):
        _fail("CallWithBlock requires the exact measured receiver Call and Block children")

    call, block = _children(projector, raw)
    receiver, call_span, name_span = _validate_call(projector, call)
    statement, block_span = _validate_block(
        projector,
        block,
        generic_value_owner=raw if generic_value_schema else None,
        allow_method_ivar_assignment=method_ivar_schema and context == "method-ivar-method-statement",
        visibility_class_variable=visibility_class_variable_owner_context,
    )
    receiver_span = _span(projector, receiver)
    wrapper_span = _span(projector, raw)
    if (wrapper_span != (receiver_span[0], block_span[1]) or call_span[1] >= block_span[0] or
            not _trivia_ends_at(projector, call_span[1], block_span[0])):
        _fail("CallWithBlock must own its receiver Call, complete trivia, and final Block")

    call_name = call["name"]
    call_id = projector.next_id
    projector._claim_ref(call)
    projector._claim_ref(block)
    if generic_value_schema:
        # generic-types-v2 composes the full Block representation with the
        # generic-value projection. Keep its exact vocabulary and shape; the
        # older property/ivar profiles use a separate compact representation.
        block_fields = {
            "argument_count": 0,
            "splat_index": None,
            "has_splat": False,
            "has_unpacks": False,
            "unpack_indices": [],
        }
    elif property_schema or method_ivar_schema or visibility_class_variable_schema:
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
                        context=(
                            "method-ivar-block-statement"
                            if method_ivar_schema and context == "method-ivar-method-statement"
                            else "visibility-classvar-block-statement"
                            if visibility_class_variable_owner_context
                            else "expression"
                            if generic_value_schema
                            else "method-block-statement"
                            if _kind(projector, statement) in {"Assign", "CallWithBlock"}
                            else "method-statement"
                        ),
                    ),
                )],
            )),
        ],
    )
