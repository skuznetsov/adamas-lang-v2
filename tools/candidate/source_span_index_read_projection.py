"""Exact SourceSpan projection for measured Crystal bracket read calls.

Candidate input carries its CallForm, name, zero-width name_span, spans, and
ordered child edges. Pin-only fields such as name_size and args_in_brackets
are derived here and checked by the frozen AST comparison.
"""

from __future__ import annotations

import sys
from typing import Any


class ProjectionError(ValueError):
    """Candidate index-read Call is outside the measured source corridor."""


INDEX_READ_SCHEMA = "index-read-v1"
DEF_SCHEMA = "shared-types-v1"
AST_SCHEMA = "generic-types-v2"

_NODE_FIELDS = frozenset({
    "ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children",
})
_CALL_FIELDS = _NODE_FIELDS | {"name", "name_span", "call_form"}


def _fail(message: str) -> None:
    raise ProjectionError(message)


def _consumer_index_read_authorized(projector: Any, raw: dict[str, Any]) -> bool:
    """Require the active complete-root Array consumer certificate."""
    module = sys.modules.get("_adamas_empty_typed_array_projection")
    plan = getattr(projector, "_empty_typed_array_projection_plan", None)
    plan_type = getattr(module, "EmptyTypedArrayConsumerProjectionPlan", None)
    if module is None or plan_type is None or type(plan) is not plan_type:
        _fail("consumer IndexRead requires its active complete-root owner plan")
    try:
        return plan.authenticates_index_read(projector, raw)
    except module.EmptyTypedArrayProjectionError as error:
        _fail(f"consumer IndexRead owner authentication failed: {error}")


def project_index_read(projector: Any, raw: dict[str, Any], context: str) -> Any:
    """Project one directly-owned `receiver[index]` / `receiver[index]?` Call."""
    composed_mode = "return-while-method-index-read-v1"
    composed_route = getattr(projector, "return_while_mode", None) == composed_mode
    if projector.index_read_schema != INDEX_READ_SCHEMA and not composed_route:
        _fail("IndexRead Call requires the explicit index-read-v1 selector")
    if composed_route:
        if projector.index_read_schema is not None or context != "expression":
            _fail("Return/While IndexRead requires its exact expression-only composition profile")
        if raw.get("call_form") != "IndexRead" or raw.get("name") != "[]":
            _fail("Return/While composition admits ordinary IndexRead only")
        module = sys.modules.get("_adamas_source_span_return_while_projection")
        plan = getattr(projector, "_return_while_projection_plan", None)
        plan_type = getattr(module, "ReturnWhileProjectionPlan", None)
        if module is None or plan_type is None or type(plan) is not plan_type:
            _fail("Return/While IndexRead requires its active exact-root projection plan")
        selectors = {
            name: value for name, value in vars(projector).items()
            if name.endswith("_schema") and name not in {"def_field_schema", "ast_field_schema"}
        }
        try:
            if not module.validate_profile(
                composed_mode, projector.profile, projector.def_field_schema,
                projector.ast_field_schema, selectors,
            ) or plan.mode != composed_mode or not plan.authenticates_index_read(
                projector.source, getattr(projector, "_active_projection_root", None), raw,
            ):
                _fail("IndexRead is not granted by this exact Return/While source root")
        except module.ReturnWhileProjectionError as error:
            _fail(f"Return/While IndexRead authentication failed: {error}")
    plan = getattr(projector, "_empty_typed_array_projection_plan", None)
    consumer_route = (
        getattr(projector, "_empty_typed_array_route", None) == "consumer"
        or getattr(plan, "route", None) == "consumer"
        or getattr(projector, "profile", None) == "empty-typed-array-consumer-full-ast-v1"
        or getattr(projector, "empty_typed_array_schema", None) is not None
        or getattr(projector, "nominal_if_else_schema", None) is not None
        or getattr(projector, "nominal_unless_else_schema", None) is not None
    )
    if composed_route:
        pass
    elif consumer_route:
        if (
            projector.profile != "empty-typed-array-consumer-full-ast-v1"
            or projector.empty_typed_array_schema != "empty-typed-array-v1"
            or projector.empty_typed_hash_schema is not None
            or projector.def_field_schema != "call-block-full-ast-v1"
            or projector.ast_field_schema != AST_SCHEMA
            or projector.nominal_if_else_schema != "nominal-if-else-v1"
            or projector.nominal_unless_else_schema != "nominal-unless-else-v1"
            or projector.property_schema is not None
            or projector.nominal_constant_schema is not None
            or projector.union_type_schema is not None
            or projector.method_ivar_assignment_schema is not None
            or projector.method_ivar_generic_parameter_schema is not None
            or projector.case_schema is not None
            or projector.case_control_schema is not None
            or projector.visibility_multiline_signature_schema is not None
            or projector.visibility_receiver_method_schema is not None
            or projector.visibility_receiver_class_variable_schema is not None
            or projector.block_parameter_schema is not None
            or projector.block_ast_schema is not None
            or projector.index_write_schema is not None
            or projector.source_root_require_prefix_schema is not None
            or projector.unary_not_schema is not None
            or projector.shorthand_block_schema is not None
        ):
            _fail("consumer index-read-v1 requires its exact Array/If/Unless consumer tuple")
        if context != "method-statement":
            _fail("consumer IndexRead is outside its measured direct method-body slot")
        if raw.get("call_form") != "IndexRead" or raw.get("name") != "[]":
            _fail("consumer IndexRead admits only the captured ordinary [] control")
        if not _consumer_index_read_authorized(projector, raw):
            _fail("consumer IndexRead is not the exact active complete-root control")
    else:
        if (projector.def_field_schema != DEF_SCHEMA or projector.ast_field_schema != AST_SCHEMA or
                projector.property_schema is not None or projector.nominal_constant_schema is not None or
                projector.union_type_schema is not None or projector.method_ivar_assignment_schema is not None or
                projector.method_ivar_generic_parameter_schema is not None or
                projector.case_schema is not None or projector.case_control_schema is not None):
            _fail("index-read-v1 requires the isolated shared-types-v1/generic-types-v2 profile")
        if context not in {"expression", "method-statement"}:
            _fail("IndexRead Call is outside the measured expression owner")
    if context not in {"expression", "method-statement"}:
        _fail("IndexRead Call is outside the measured expression owner")
    if set(raw) != _CALL_FIELDS or raw.get("kind") != "Call":
        _fail("IndexRead Call carries unrelated or missing candidate fields")
    if any(raw.get(flag) is not False for flag in ("path_is_absolute", "is_struct", "is_abstract")):
        _fail("IndexRead Call carries unrelated declaration flags")

    form = raw.get("call_form")
    expected_name = {"IndexRead": "[]", "IndexReadSafe": "[]?"}.get(form)
    if expected_name is None or raw.get("name") != expected_name:
        _fail("IndexRead Call requires the exact measured form and name")

    call_start, call_end = projector._span(raw)
    name_start, name_end = projector._span(raw, "name_span")
    children = projector._children(raw)
    if len(children) != 2 or any(not isinstance(child, dict) for child in children):
        _fail("IndexRead Call requires ordered receiver and single index children")
    # Candidate wire children are direct syntax-node objects in array order.
    # Pin edge labels (obj, args[0]) are projected output, not wire inputs.
    receiver, index = children
    receiver_start, receiver_end = projector._span(receiver)
    index_start, index_end = projector._span(index)
    if receiver_start >= receiver_end or index_start >= index_end:
        _fail("IndexRead receiver and its single index expression must have nonempty spans")

    source = projector.source
    opening = receiver_end
    if (call_start != receiver_start or name_start != opening or name_end != opening or
            opening >= len(source) or source[opening:opening + 1] != b"["):
        _fail("IndexRead opener must immediately follow its receiver and own a zero-width name location")
    # The recursively validated index child owns any nested reads. Its end
    # determines this Call's one outer close; no raw bracket counting is used.
    if projector._skip_syntax_trivia(opening + 1, index_start) != index_start:
        _fail("IndexRead opener must be followed only by complete admitted syntax trivia before its index")
    closing = call_end - (2 if form == "IndexReadSafe" else 1)
    if closing < index_end or closing >= len(source) or source[closing:closing + 1] != b"]":
        _fail("IndexRead requires its source-owned outer closing bracket after the index child")
    if projector._skip_syntax_trivia(index_end, closing) != closing:
        _fail("IndexRead index must be followed only by complete admitted syntax trivia before its outer close")
    if form == "IndexRead":
        expected_end = closing + 1
        if source[expected_end:expected_end + 1] == b"?":
            _fail("ordinary IndexRead cannot capture an adjacent safe suffix")
    else:
        if source[closing + 1:closing + 2] != b"?":
            _fail("IndexReadSafe requires its adjacent source-owned question suffix")
        expected_end = closing + 2
    if call_end != expected_end:
        _fail("IndexRead span must end at its owned closing bracket and optional suffix")

    fields = {
        "name": expected_name,
        "name_size": 0,
        "has_obj": True,
        "visibility": "Public",
        "global": False,
        "expansion": False,
        "args_in_brackets": True,
        "has_parentheses": False,
        "has_named_args": False,
        "has_block": False,
        "has_block_arg": False,
        "has_doc": False,
    }
    return projector._make(
        "Crystal::Call",
        (call_start, call_end),
        fields,
        name_span=(opening, opening),
        children=[
            ("obj", lambda: projector.emit(receiver, context="expression")),
            ("args[0]", lambda: projector.emit(index, context="expression")),
        ],
    )
