"""Selector-scoped projection for direct visibility-wrapped self methods.

The adapter recognizes only the measured direct NominalBody corridor. It
keeps the Def's own visibility Public and delegates method/type/body behavior
to the existing receiver-method projector with only the measured multiline
typed-header permission enabled.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any


SCHEMA = "visibility-receiver-method-v1"
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"
NAMED_CALL_SCHEMA = "named-call-arguments-v1"

_NODE_FIELDS = frozenset({
    "ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children",
})
_VISIBILITY_FIELDS = _NODE_FIELDS | {"visibility"}
_METHOD_FIELDS = _NODE_FIELDS | {"name", "name_span", "end_span"}
_RECEIVER_FIELDS = _NODE_FIELDS | {"value"}


@dataclass(frozen=True, slots=True)
class _VisibilityClassVariableOwnerCertificate:
    """Scoped proof binding one projected method to its exact wrapper pair."""

    wrapper: dict[str, Any]
    method: dict[str, Any]
    wrapper_ref: int
    method_ref: int

    def authenticates_method(self, method: dict[str, Any]) -> bool:
        children = self.wrapper.get("children")
        return (
            method is self.method
            and type(self.wrapper.get("ref")) is int
            and self.wrapper.get("ref") == self.wrapper_ref
            and type(method.get("ref")) is int
            and method.get("ref") == self.method_ref
            and isinstance(children, list)
            and len(children) == 1
            and children[0] is method
        )


def _fail(message: str) -> None:
    raise ProjectionError(message)


class ProjectionError(ValueError):
    """A visibility-wrapped receiver method is outside the measured corridor."""


def _span(projector: Any, node: dict[str, Any], field: str = "span") -> tuple[int, int]:
    start, end = projector._span(node, field)
    if start < 0 or end < start or end > len(projector.source):
        _fail(f"{node.get('kind')} has an out-of-source {field}")
    return start, end


def _children(projector: Any, node: dict[str, Any]) -> list[dict[str, Any]]:
    return projector._children(node)


def _strict_node(projector: Any, node: dict[str, Any], fields: frozenset[str], label: str) -> None:
    if set(node) != fields:
        _fail(f"{label} carries unrelated or missing candidate fields")
    if any(node.get(flag) is not False for flag in ("path_is_absolute", "is_struct", "is_abstract")):
        _fail(f"{label} carries unrelated declaration flags")


def _is_case_visibility_composition(projector: Any) -> bool:
    """Recognize only the exact source-span Case plus visible-self method tuple."""
    expected = {
        "def_field_schema": DEF_SCHEMA,
        "ast_field_schema": DEF_SCHEMA,
        "visibility_receiver_method_schema": SCHEMA,
        "case_schema": "case-when-full-ast-v1",
    }
    other_selectors = {
        name: value
        for name, value in vars(projector).items()
        if name.endswith("_schema") and name not in expected
    }
    return (
        getattr(projector, "profile", None) == "source-span"
        and getattr(projector, "return_while_mode", None) is None
        and all(getattr(projector, name, None) == value for name, value in expected.items())
        and all(value is None for value in other_selectors.values())
    )


def _is_named_call_visibility_composition(projector: Any) -> bool:
    """Recognize only the closed named-call plus visible-self selector tuple."""
    expected = {
        "def_field_schema": DEF_SCHEMA,
        "ast_field_schema": AST_SCHEMA,
        "named_call_arguments_schema": NAMED_CALL_SCHEMA,
        "visibility_receiver_method_schema": SCHEMA,
    }
    other_selectors = {
        name: value
        for name, value in vars(projector).items()
        if name.endswith("_schema") and name not in expected
    }
    return (
        getattr(projector, "profile", None) == "source-span"
        and getattr(projector, "return_while_mode", None) is None
        and all(getattr(projector, name, None) == value for name, value in expected.items())
        and all(value is None for value in other_selectors.values())
    )


def _identifier_byte(value: int) -> bool:
    return (
        value >= 0x80 or value == 0x5F or value in (0x21, 0x3F) or
        0x30 <= value <= 0x39 or 0x41 <= value <= 0x5A or 0x61 <= value <= 0x7A
    )


def _keyword(projector: Any, start: int, word: bytes, label: str) -> int:
    end = start + len(word)
    source = projector.source
    if (
        start < 0 or end > len(source) or source[start:end] != word or
        (start > 0 and _identifier_byte(source[start - 1])) or
        (end < len(source) and _identifier_byte(source[end]))
    ):
        _fail(f"{label} must own its exact source token")
    return end


def _horizontal_gap(
    projector: Any, start: int, end: int, label: str, *, require_nonempty: bool = False,
) -> None:
    if start > end or not 0 <= start <= end <= len(projector.source):
        _fail(f"{label} has invalid source boundaries")
    gap = projector.source[start:end]
    if require_nonempty and not gap:
        _fail(f"{label} requires horizontal separation")
    if any(value not in (0x20, 0x09) for value in gap):
        _fail(f"{label} must contain only horizontal whitespace")


def _line_prefix(projector: Any, start: int) -> None:
    line_start = projector.source.rfind(b"\n", 0, start) + 1
    _horizontal_gap(projector, line_start, start, "visibility wrapper indentation")


def _layout(projector: Any, wrapper: dict[str, Any], method: dict[str, Any]) -> tuple[str, tuple[int, int]]:
    visibility = wrapper.get("visibility")
    spelling = {"Private": b"private", "Protected": b"protected"}.get(visibility)
    if spelling is None:
        _fail("visibility receiver wrapper requires Private or Protected")

    wrapper_start, wrapper_end = _span(projector, wrapper)
    method_start, method_end = _span(projector, method)
    modifier_end = _keyword(projector, wrapper_start, spelling, "visibility modifier")
    _line_prefix(projector, wrapper_start)
    _horizontal_gap(
        projector, modifier_end, method_start,
        "visibility modifier and def", require_nonempty=True,
    )
    if wrapper_end != method_end:
        _fail("visibility wrapper must end with its directly wrapped MethodDef")

    method_end_span = _span(projector, method, "end_span")
    if method_end_span[1] != method_end:
        _fail("wrapped MethodDef must end at its source-owned end keyword")
    if projector.source[method_start:method_start + 3] != b"def":
        _fail("wrapped MethodDef must begin at its exact def keyword")
    _keyword(projector, method_start, b"def", "wrapped MethodDef")
    if projector.source[method_end_span[0]:method_end_span[1]] != b"end":
        _fail("wrapped MethodDef must own its exact end keyword")
    _keyword(projector, method_end_span[0], b"end", "wrapped MethodDef end")

    children = _children(projector, method)
    receiver_start, receiver_end = _span(projector, children[0])
    receiver_def_gap_start = method_start + 3
    _horizontal_gap(
        projector, receiver_def_gap_start, receiver_start,
        "def and self receiver", require_nonempty=True,
    )
    if projector.source[receiver_start:receiver_end] != b"self":
        _fail("wrapped MethodDef receiver must own the exact self token")
    dot = receiver_end
    if projector.source[dot:dot + 1] != b".":
        _fail("self receiver must be followed by its source-owned dot")
    name_start, name_end = _span(projector, method, "name_span")
    if name_start != dot + 1 or name_end <= name_start:
        _fail("self receiver dot must directly precede the method name")
    name = method.get("name")
    if not isinstance(name, str) or projector.source[name_start:name_end] != name.encode("utf-8"):
        _fail("wrapped MethodDef name_span must own its exact source name")
    return visibility, (wrapper_start, wrapper_end)


def validate_visible_receiver_method_owner(
    projector: Any,
    raw: dict[str, Any],
    context: str,
    *,
    selector: str,
) -> tuple[str, tuple[int, int], dict[str, Any], _VisibilityClassVariableOwnerCertificate | None]:
    """Authenticate the shared exact visibility → direct self-MethodDef owner."""
    if selector == SCHEMA:
        selected = projector.visibility_receiver_method_schema == SCHEMA
        selector_name = "visibility-receiver-method-v1"
    elif selector == "visibility-receiver-class-variable-v1":
        selected = projector.visibility_receiver_class_variable_schema == selector
        selector_name = selector
    else:
        _fail("unknown visibility receiver MethodDef owner selector")
    if not selected:
        _fail("visibility-wrapped receiver MethodDef requires its explicit selector")
    case_composition = selector == SCHEMA and _is_case_visibility_composition(projector)
    named_call_composition = selector == SCHEMA and _is_named_call_visibility_composition(projector)
    if projector.named_call_arguments_schema is not None and not named_call_composition:
        _fail("named-call selector only composes with the exact visible-self method tuple")
    if (
        projector.def_field_schema != DEF_SCHEMA or
        (projector.ast_field_schema != AST_SCHEMA and not case_composition and not named_call_composition) or
        projector.property_schema is not None or projector.nominal_constant_schema is not None or
        projector.union_type_schema is not None or projector.method_ivar_assignment_schema is not None or
        projector.method_ivar_generic_parameter_schema is not None or projector.index_read_schema is not None or
        (projector.case_schema is not None and not case_composition) or projector.case_control_schema is not None or
        (selector == SCHEMA and projector.visibility_receiver_class_variable_schema is not None) or
        (selector != SCHEMA and projector.visibility_receiver_method_schema is not None)
    ):
        _fail(f"{selector_name} requires its isolated call-block-full-ast-v1/generic-types-v2 profile or exact Case composition")
    if context != "nominal":
        _fail("visibility-wrapped receiver MethodDef requires a direct nominal owner")
    _strict_node(projector, raw, _VISIBILITY_FIELDS, "VisibilityModifier")
    wrapper_children = _children(projector, raw)
    if len(wrapper_children) != 1 or projector._child_kind(wrapper_children[0]) != "MethodDef":
        _fail("visibility receiver wrapper must own exactly one MethodDef")

    method = wrapper_children[0]
    _strict_node(projector, method, _METHOD_FIELDS, "wrapped MethodDef")
    method_children = _children(projector, method)
    if (
        len(method_children) != 3 or projector._child_kind(method_children[0]) != "MethodSelfReceiver" or
        projector._child_kind(method_children[1]) != "MethodSignature" or
        projector._child_kind(method_children[2]) != "MethodBody"
    ):
        _fail("visibility wrapper only admits a receiver MethodDef with one signature and one body")
    if selector == SCHEMA and projector._has_direct_class_variable_op_assignment(method_children[2]):
        _fail("visibility-wrapped ClassVariable OpAssign is outside the admitted method-owner corridor")
    receiver = method_children[0]
    _strict_node(projector, receiver, _RECEIVER_FIELDS, "MethodSelfReceiver")
    if receiver.get("value") != "self" or _children(projector, receiver):
        _fail("visibility-wrapped receiver must be the exact self leaf")

    visibility, span = _layout(projector, raw, method)
    certificate = None
    if selector == "visibility-receiver-class-variable-v1":
        wrapper_ref = raw.get("ref")
        method_ref = method.get("ref")
        if type(wrapper_ref) is not int or type(method_ref) is not int:
            _fail("visible ClassVariable owner certificate requires authenticated integer candidate refs")
        certificate = _VisibilityClassVariableOwnerCertificate(
            raw, method, wrapper_ref, method_ref,
        )
    return visibility, span, method, certificate


def project_visible_receiver_method(projector: Any, raw: dict[str, Any], context: str) -> Any:
    """Project one exact Private/Protected → receiver MethodDef owner pair."""
    visibility, span, method, _certificate = validate_visible_receiver_method_owner(
        projector, raw, context, selector=SCHEMA,
    )
    fields = {"modifier": visibility, "has_doc": False}

    def emit_method() -> Any:
        # The explicit wrapper context is the only route that grants the
        # already measured receiver parser its multiline typed-header form.
        projector._claim_ref(method)
        return projector._method(
            method,
            allow_self_parameters=False,
            allow_generic_types=False,
            allow_union_composition=False,
            allow_multiline_typed_header=True,
            allow_case_control=False,
            allow_method_ivar_assignment=False,
            allow_generic_ivar_types=False,
            allow_visibility_receiver_self_result_point=True,
        )

    return projector._make(
        "Crystal::VisibilityModifier",
        span,
        fields,
        children=[("exp", emit_method)],
    )


def project_visible_receiver_class_variable(projector: Any, raw: dict[str, Any], context: str) -> Any:
    """Project a selected visible self method with its narrow ClassVariable body corridor."""
    visibility, span, method, certificate = validate_visible_receiver_method_owner(
        projector, raw, context, selector="visibility-receiver-class-variable-v1",
    )
    if certificate is None:
        _fail("visible ClassVariable body requires its exact owner certificate")
    fields = {"modifier": visibility, "has_doc": False}

    def emit_method() -> Any:
        previous_certificate = projector._active_visibility_receiver_class_variable_owner
        projector._active_visibility_receiver_class_variable_owner = certificate
        try:
            projector._claim_ref(method)
            return projector._method(
                method,
                allow_self_parameters=False,
                allow_generic_types=False,
                allow_union_composition=False,
                allow_multiline_typed_header=True,
                allow_case_control=False,
                allow_method_ivar_assignment=False,
                allow_generic_ivar_types=False,
                allow_visibility_receiver_self_result_point=True,
                allow_visibility_receiver_class_variable=True,
            )
        finally:
            projector._active_visibility_receiver_class_variable_owner = previous_certificate

    return projector._make(
        "Crystal::VisibilityModifier",
        span,
        fields,
        children=[("exp", emit_method)],
    )
