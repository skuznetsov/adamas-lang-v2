"""Source-authenticated projection for ordinary local-variable OpAssign nodes.

This helper is selected only for a Var-target OpAssign. The existing
ClassVariable projection remains owned by the normalizer's separate branch.
"""

from __future__ import annotations

import re
import sys
from typing import Any


class LocalOpAssignProjectionError(ValueError):
    """A local OpAssign wire node does not own its exact source form."""


_NODE_REQUIRED_FIELDS = frozenset({
    "ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children",
})
_NODE_OPTIONAL_FIELDS = frozenset({
    "name", "value", "call_form", "name_span", "visibility", "end_span",
    "integer_literal", "header_span", "block_parameters",
})
_NODE_FIELDS = _NODE_REQUIRED_FIELDS | _NODE_OPTIONAL_FIELDS
_NULLABLE_FIELDS = frozenset({
    "name", "value", "call_form", "name_span", "visibility", "end_span",
    "integer_literal", "header_span",
})
_IDENTIFIER = re.compile(r"[A-Za-z_][A-Za-z0-9_]*\Z", re.ASCII)
_OPERATORS = {"+", "-", "*"}
_CONTEXTS = {"expression", "method-statement", "method-local-assign-value", "source-root-local-op-assign"}


def _span(node: Any, label: str, source_length: int) -> tuple[int, int]:
    if type(node) is not dict:
        raise LocalOpAssignProjectionError(f"{label} must be a candidate node")
    value = node.get("span")
    if (
        not isinstance(value, list)
        or len(value) != 2
        or any(type(part) is not int for part in value)
        or value[0] < 0
        or value[1] <= value[0]
        or value[1] > source_length
    ):
        raise LocalOpAssignProjectionError(f"{label} has a malformed or out-of-source span")
    return value[0], value[1]


def _selected_block_fact_valid(
    projector: Any,
    raw: dict[str, Any],
    children: Any,
    span: tuple[int, int],
    fact: Any,
) -> bool:
    module = sys.modules.get("_adamas_source_span_implicit_method_call_block_projection")
    if module is None:
        return False
    fact_type = module.__dict__.get("ImplicitMethodCallBlockLocalOpAssignFact")
    validator = module.__dict__.get("validate_local_op_assign_fact")
    if fact_type is None or type(fact) is not fact_type or not callable(validator):
        return False
    return validator(projector, raw, children, span, fact) is True


def _validate_neutral_node_shape(
    node: dict[str, Any],
    label: str,
    *,
    kind: str,
    required_fields: frozenset[str],
    non_neutral_fields: frozenset[str] = frozenset(),
) -> None:
    """Accept the portable sparse shape or neutral full rows, never extra payload."""
    fields = node.keys()
    if not required_fields <= fields or not fields <= _NODE_FIELDS:
        raise LocalOpAssignProjectionError(
            f"{label} does not have the supported nested candidate node fields"
        )
    if node.get("kind") != kind:
        raise LocalOpAssignProjectionError(f"{label} must be a {kind} node")
    if any(type(node[field]) is not bool or node[field] is not False for field in (
        "path_is_absolute", "is_struct", "is_abstract",
    )):
        raise LocalOpAssignProjectionError(f"{label} carries non-neutral declaration flags")
    if type(node["children"]) is not list:
        raise LocalOpAssignProjectionError(f"{label}.children must be an ordered array")
    for field in _NULLABLE_FIELDS - non_neutral_fields:
        if field in node and node[field] is not None:
            raise LocalOpAssignProjectionError(f"{label}.{field} carries unrelated metadata")
    if "block_parameters" in node and node["block_parameters"] != []:
        raise LocalOpAssignProjectionError(f"{label}.block_parameters carries unrelated metadata")


def local_var_name(source: bytes, node: Any, label: str = "local target") -> str:
    """Validate the serializer's neutral Var leaf and return its source name."""
    if type(source) is not bytes or type(node) is not dict:
        raise LocalOpAssignProjectionError(f"{label} requires exact source bytes and one Var node")
    _validate_neutral_node_shape(
        node,
        label,
        kind="Var",
        required_fields=_NODE_REQUIRED_FIELDS | {"name"},
        non_neutral_fields=frozenset({"name"}),
    )
    if node["children"]:
        raise LocalOpAssignProjectionError(f"{label} must be a neutral leaf Var")
    name = node.get("name")
    if not isinstance(name, str) or name == "_" or _IDENTIFIER.fullmatch(name) is None:
        raise LocalOpAssignProjectionError(f"{label} must use an ordinary local identifier")
    start, end = _span(node, label, len(source))
    if source[start:end] != name.encode("ascii"):
        raise LocalOpAssignProjectionError(f"{label} name does not match its exact source span")
    return name


def validate_source_root_local_binding(
    source: bytes,
    raw: Any,
    children: Any,
    *,
    skip_syntax_trivia: Any,
) -> str:
    """Return a binding name only for a source-owned direct ``Var = value`` row."""
    if type(source) is not bytes or type(raw) is not dict:
        raise LocalOpAssignProjectionError("source-root binding requires exact source bytes and one Assign node")
    _validate_neutral_node_shape(
        raw,
        "source-root binding",
        kind="Assign",
        required_fields=_NODE_REQUIRED_FIELDS,
    )
    if not isinstance(children, list) or len(children) != 2 or any(type(child) is not dict for child in children):
        raise LocalOpAssignProjectionError("source-root binding requires exactly ordered [Var, value] children")

    target, value = children
    target_name = local_var_name(source, target, "source-root binding target")
    target_start, target_end = _span(target, "source-root binding target", len(source))
    value_start, value_end = _span(value, "source-root binding value", len(source))
    assign_span = _span(raw, "source-root binding", len(source))
    if value.get("kind") == "Nop":
        raise LocalOpAssignProjectionError("source-root binding requires a nonempty value")
    if (
        assign_span != (target_start, value_end)
        or target_end > value_start
    ):
        raise LocalOpAssignProjectionError("source-root binding span must cover its ordered target and value")

    operator_start = skip_syntax_trivia(target_end, value_start)
    if (
        operator_start is None
        or operator_start >= value_start
        or source[operator_start : operator_start + 1] != b"="
        or skip_syntax_trivia(operator_start + 1, value_start) != value_start
    ):
        raise LocalOpAssignProjectionError("source-root binding must own one exact = token between target and value")
    return target_name


def validate_local_op_assign(
    source: bytes,
    raw: Any,
    children: Any,
    span: tuple[int, int],
    *,
    context: str,
    skip_syntax_trivia: Any,
    selected_block_fact: Any = None,
    projector: Any = None,
) -> tuple[dict[str, Any], dict[str, Any], tuple[int, int], str]:
    """Validate one ordinary local OpAssign and return its owned target/value/token."""
    if type(source) is not bytes or type(raw) is not dict:
        raise LocalOpAssignProjectionError("local OpAssign requires exact source bytes and one candidate node")
    if context == "method-block-statement":
        if not _selected_block_fact_valid(
            projector, raw, children, span, selected_block_fact
        ):
            raise LocalOpAssignProjectionError(
                "method-block OpAssign requires its exact live selected Block-child fact"
            )
    elif context not in _CONTEXTS:
        raise LocalOpAssignProjectionError("local OpAssign is outside an admitted local expression context")
    _validate_neutral_node_shape(
        raw,
        "local OpAssign",
        kind="OpAssign",
        required_fields=_NODE_REQUIRED_FIELDS | {"name", "name_span"},
        non_neutral_fields=frozenset({"name", "name_span"}),
    )
    if not isinstance(children, list) or len(children) != 2 or any(type(child) is not dict for child in children):
        raise LocalOpAssignProjectionError("local OpAssign requires exactly ordered [Var, value] children")

    target, value = children
    if target.get("kind") != "Var":
        raise LocalOpAssignProjectionError("local OpAssign target must be an ordinary Var")
    local_var_name(source, target, "local OpAssign target")
    target_start, target_end = _span(target, "local OpAssign target", len(source))
    value_start, value_end = _span(value, "local OpAssign value", len(source))
    if value.get("kind") == "Nop":
        raise LocalOpAssignProjectionError("local OpAssign requires a nonempty value")

    operator = raw.get("name")
    if not isinstance(operator, str) or operator not in _OPERATORS:
        raise LocalOpAssignProjectionError("local OpAssign operator must be one of +=, -=, or *=")
    name_span = raw.get("name_span")
    if (
        not isinstance(name_span, list)
        or len(name_span) != 2
        or any(type(part) is not int for part in name_span)
    ):
        raise LocalOpAssignProjectionError("local OpAssign requires its exact operator name_span")
    operator_span = (name_span[0], name_span[1])
    operator_start, operator_end = operator_span
    if (
        span != _span(raw, "local OpAssign", len(source))
        or span != (target_start, value_end)
        or target_end > operator_start
        or operator_end != operator_start + 2
        or operator_end > value_start
        or source[operator_start:operator_end] != (operator + "=").encode("ascii")
        or skip_syntax_trivia(target_end, operator_start) != operator_start
        or skip_syntax_trivia(operator_end, value_start) != value_start
    ):
        raise LocalOpAssignProjectionError(
            "local OpAssign must own one exact operator token between ordered target and value spans"
        )
    return target, value, operator_span, operator


def project_local_op_assign(
    projector: Any,
    raw: dict[str, Any],
    children: list[dict[str, Any]],
    span: tuple[int, int],
    *,
    context: str,
    selected_block_fact: Any = None,
) -> Any:
    """Validate and emit the exact Pin-shaped local OpAssign node."""
    try:
        target, value, operator_span, operator = validate_local_op_assign(
            projector.source,
            raw,
            children,
            span,
            context=context,
            skip_syntax_trivia=projector._skip_syntax_trivia,
            selected_block_fact=selected_block_fact,
            projector=projector,
        )
    except LocalOpAssignProjectionError as error:
        raise error
    return projector._make(
        "Crystal::OpAssign",
        span,
        {"op": operator},
        name_span=operator_span,
        children=[
            ("target", lambda: projector.emit(target, context="expression")),
            ("value", lambda: projector.emit(value, context="expression")),
        ],
    )
