"""Source-owned projection guards for GenericApplication values.

This module validates one opt-in selector and builds an exact-complete-root
owner plan.  It deliberately leaves the existing GenericType projection route
unchanged; GenericType children cross into a value only through this plan.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any


SELECTOR = "generic-value-v1"
_GENERIC_FIELDS = frozenset({
    "ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children",
})
_ASSIGN_FIELDS = _GENERIC_FIELDS
_CALL_FORMS = frozenset({"Receiver", "ReceiverParenthesized", "ParenthesizedDirect"})


class GenericValueProjectionError(ValueError):
    """The selected GenericApplication projection is outside its sealed route."""


def validate_selector(
    selector: str | None,
    *,
    profile: str | None,
    def_field_schema: str,
    ast_field_schema: str,
    other_selectors: dict[str, Any],
) -> bool:
    """Validate the exact full-AST selector tuple and report whether selected."""
    if selector not in {None, SELECTOR}:
        raise GenericValueProjectionError(f"unknown GenericApplication projection schema: {selector}")
    if selector is None:
        return False
    if (
        profile != "source-span"
        or def_field_schema != "call-block-full-ast-v1"
        or ast_field_schema != "generic-types-v2"
        or any(value is not None for value in other_selectors.values())
    ):
        raise GenericValueProjectionError(
            "generic-value-v1 requires source-span / call-block-full-ast-v1 / generic-types-v2 "
            "without other owner selectors"
        )
    return True


@dataclass
class GenericValueOwnerPlan:
    """A per-root certificate mapping value applications and type children."""

    root: dict[str, Any]
    application_contexts: dict[int, str]
    type_node_ids: frozenset[int]
    call_with_block_contexts: dict[int, str]
    call_with_block_body_statements: dict[int, frozenset[int]]

    def matches(self, root: dict[str, Any]) -> bool:
        return self.root is root

    def context_for_application(self, root: dict[str, Any], raw: dict[str, Any]) -> str | None:
        if not self.matches(root):
            return None
        return self.application_contexts.get(id(raw))

    def authenticates_application(self, root: dict[str, Any], raw: dict[str, Any], context: str) -> bool:
        return self.context_for_application(root, raw) == context

    def authenticates_type_node(self, root: dict[str, Any], raw: dict[str, Any]) -> bool:
        return self.matches(root) and id(raw) in self.type_node_ids

    def authenticates_call_with_block(
        self, root: dict[str, Any], raw: dict[str, Any], context: str,
    ) -> bool:
        return self.matches(root) and self.call_with_block_contexts.get(id(raw)) == context

    def authenticates_call_with_block_body_statement(
        self, root: dict[str, Any], wrapper: dict[str, Any], statement: dict[str, Any],
    ) -> bool:
        return (
            self.matches(root)
            and id(statement) in self.call_with_block_body_statements.get(id(wrapper), frozenset())
        )

    def has_authenticated_expression_application(
        self, root: dict[str, Any], statement: dict[str, Any],
    ) -> bool:
        if not self.matches(root):
            return False
        found = False
        pending = [statement]
        while pending:
            node = pending.pop()
            if node.get("kind") == "GenericApplication":
                found = True
                if self.application_contexts.get(id(node)) != "expression":
                    return False
            pending.extend(node.get("children", []))
        return found


def _kind(projector: Any, raw: dict[str, Any]) -> str:
    return projector._child_kind(raw)


def _children(projector: Any, raw: dict[str, Any]) -> list[dict[str, Any]]:
    return projector._children(raw)


def _false_flags(raw: dict[str, Any]) -> bool:
    return all(raw.get(name) is False for name in ("path_is_absolute", "is_struct", "is_abstract"))


def _walk_type_arguments(projector: Any, application: dict[str, Any]) -> set[int]:
    """Validate the exact GenericType-shaped payload and collect authenticated type refs."""
    allowed = {"Path", "NilableType", "GenericType"}
    type_nodes: set[int] = set()

    def visit(node: dict[str, Any], *, root_application: bool = False) -> None:
        kind = _kind(projector, node)
        children = _children(projector, node)
        if set(node) != _GENERIC_FIELDS:
            raise GenericValueProjectionError(
                f"{kind} in a GenericApplication must use the exact payload-free type shape"
            )
        if root_application:
            if kind != "GenericApplication" or not _false_flags(node) or len(children) < 2:
                raise GenericValueProjectionError(
                    "GenericApplication requires a relative Path base and at least one ordered type argument"
                )
            base = children[0]
            if _kind(projector, base) != "Path" or base.get("path_is_absolute") is not False:
                raise GenericValueProjectionError(
                    "GenericApplication requires one relative Path base"
                )
            type_children = children[1:]
            if any(_kind(projector, child) not in allowed for child in type_children):
                raise GenericValueProjectionError(
                    "GenericApplication arguments must be ordered Path, NilableType, or GenericType nodes"
                )
            base_span = projector._span(base)
            argument_spans = [projector._span(child) for child in type_children]
            if not projector._valid_generic_type_layout(base_span, argument_spans, projector._span(node)):
                raise GenericValueProjectionError(
                    "GenericApplication children do not own an adjacent relative Path and exact generic delimiters"
                )
            for child in type_children:
                visit(child)
            return

        if kind not in allowed:
            raise GenericValueProjectionError("GenericApplication type child is outside the admitted type grammar")
        type_nodes.add(id(node))
        if kind == "Path":
            if (
                type(node.get("path_is_absolute")) is not bool
                or node.get("is_struct") is not False
                or node.get("is_abstract") is not False
                or not children
                or any(_kind(projector, segment) != "PathSegment" for segment in children)
            ):
                raise GenericValueProjectionError("Path GenericApplication type argument has invalid path fields")
            return
        if not _false_flags(node):
            raise GenericValueProjectionError(
                f"{kind} in a GenericApplication must use the exact relative type shape"
            )
        if kind == "NilableType":
            if len(children) != 1 or _kind(projector, children[0]) not in allowed:
                raise GenericValueProjectionError("NilableType GenericApplication argument requires one type child")
            visit(children[0])
            return
        if kind == "GenericType":
            if len(children) < 2 or _kind(projector, children[0]) != "Path":
                raise GenericValueProjectionError("nested GenericType requires a Path base and ordered type arguments")
            nested_base = children[0]
            if (
                set(nested_base) != _GENERIC_FIELDS
                or type(nested_base.get("path_is_absolute")) is not bool
                or nested_base.get("is_struct") is not False
                or nested_base.get("is_abstract") is not False
            ):
                raise GenericValueProjectionError("nested GenericType base has unrelated metadata")
            if any(_kind(projector, child) not in allowed for child in children[1:]):
                raise GenericValueProjectionError("nested GenericType arguments are outside the admitted type grammar")
            if not projector._valid_generic_type_layout(
                projector._span(nested_base),
                [projector._span(child) for child in children[1:]],
                projector._span(node),
            ):
                raise GenericValueProjectionError("nested GenericType arguments do not own exact source delimiters")
            for child in children[1:]:
                visit(child)
            return
        raise GenericValueProjectionError("unsupported GenericApplication type argument")

    visit(application, root_application=True)
    return type_nodes


def build_owner_plan(projector: Any, root: dict[str, Any]) -> GenericValueOwnerPlan:
    """Authenticate only method statements and their measured expression corridors."""
    application_contexts: dict[int, str] = {}
    type_node_ids: set[int] = set()
    call_with_block_contexts: dict[int, str] = {}
    call_with_block_body_statements: dict[int, frozenset[int]] = {}
    all_nodes: list[dict[str, Any]] = []
    seen_objects: set[int] = set()

    def collect(node: dict[str, Any]) -> None:
        identity = id(node)
        if identity in seen_objects:
            raise GenericValueProjectionError("GenericApplication source tree contains an aliased node")
        seen_objects.add(identity)
        all_nodes.append(node)
        for child in _children(projector, node):
            collect(child)

    collect(root)

    def add_application(node: dict[str, Any], context: str) -> None:
        # Structural and source-span validation happens before the emitter is
        # allowed to reinterpret the root as Crystal::Generic.
        child_type_ids = _walk_type_arguments(projector, node)
        if id(node) in application_contexts:
            raise GenericValueProjectionError("GenericApplication is reached through more than one owner edge")
        application_contexts[id(node)] = context
        type_node_ids.update(child_type_ids)

    def visit_call(node: dict[str, Any]) -> None:
        children = _children(projector, node)
        form = node.get("call_form")
        if form not in _CALL_FORMS:
            return
        if form == "Receiver":
            if len(children) == 1:
                visit_expression(children[0], application_context="expression")
            return
        if form == "ReceiverParenthesized":
            if children:
                for child in children:
                    visit_expression(child, application_context="expression")
        elif form == "ParenthesizedDirect":
            for child in children:
                visit_expression(child, application_context="expression")

    def visit_block_body(block: dict[str, Any]) -> list[dict[str, Any]]:
        children = _children(projector, block)
        parameters = block.get("block_parameters", [])
        if parameters not in (None, []) or len(children) != 1:
            return []
        body = children[0]
        statements = _children(projector, body) if _kind(projector, body) == "Expressions" else [body]
        for statement in statements:
            visit_expression(statement, application_context="expression")
        return statements

    def has_immediate_generic_receiver(call: dict[str, Any]) -> bool:
        children = _children(projector, call)
        return (
            call.get("call_form") == "Receiver"
            and len(children) == 1
            and _kind(projector, children[0]) == "GenericApplication"
        )

    def has_plain_receiver_call(call: dict[str, Any]) -> bool:
        children = _children(projector, call)
        return (
            call.get("call_form") == "Receiver"
            and len(children) == 1
            and not any(_kind(projector, item) == "GenericApplication" for item in _walk_subtree(projector, call))
        )

    def visit_call_with_block(
        node: dict[str, Any],
        *,
        context: str,
        allow_plain_method_call: bool = False,
    ) -> None:
        children = _children(projector, node)
        if len(children) != 2 or [_kind(projector, child) for child in children] != ["Call", "Block"]:
            return
        call, block = children
        generic_receiver = has_immediate_generic_receiver(call)
        if not generic_receiver and not (allow_plain_method_call and has_plain_receiver_call(call)):
            return
        applications_before = len(application_contexts)
        if generic_receiver:
            visit_call(call)
        body_statements = visit_block_body(block)
        if len(application_contexts) > applications_before:
            call_with_block_contexts[id(node)] = context
            call_with_block_body_statements[id(node)] = frozenset(
                id(statement) for statement in body_statements
            )

    def visit_expression(node: dict[str, Any], *, application_context: str) -> None:
        kind = _kind(projector, node)
        if kind == "GenericApplication":
            add_application(node, application_context)
        elif kind == "Call":
            visit_call(node)
        elif kind == "NilPredicate":
            children = _children(projector, node)
            if len(children) == 1:
                visit_expression(children[0], application_context=application_context)
        # IndexRead and every unmeasured operator/control/tuple edge remain
        # outside this selector. The dedicated index-read route is separate.

    def valid_assignment(node: dict[str, Any]) -> tuple[dict[str, Any], dict[str, Any]] | None:
        children = _children(projector, node)
        if (
            _kind(projector, node) != "Assign"
            or set(node) != _ASSIGN_FIELDS
            or not _false_flags(node)
            or len(children) != 2
            or _kind(projector, children[0]) not in {"Var", "InstanceVariable"}
            or _children(projector, children[0])
        ):
            return None
        return children[0], children[1]

    def visit_statement(node: dict[str, Any], *, application_context: str) -> None:
        kind = _kind(projector, node)
        if kind == "Assign":
            assignment = valid_assignment(node)
            if assignment is None:
                return
            _target, value = assignment
            value_kind = _kind(projector, value)
            if value_kind == "GenericApplication":
                add_application(value, "method-statement")
            elif value_kind == "CallWithBlock":
                visit_call_with_block(value, context="method-block-assign-value")
            elif value_kind == "Call" and has_immediate_generic_receiver(value):
                visit_call(value)
            else:
                return
        elif kind == "CallWithBlock":
            visit_call_with_block(
                node,
                context="method-statement",
                allow_plain_method_call=True,
            )
        elif kind == "GenericApplication":
            add_application(node, "method-statement")
        else:
            visit_expression(node, application_context="expression")

    def method_statements(method: dict[str, Any]) -> list[dict[str, Any]]:
        children = _children(projector, method)
        bodies = [child for child in children if _kind(projector, child) == "MethodBody"]
        if len(bodies) != 1 or not children or children[-1] is not bodies[0]:
            return []
        body_children = _children(projector, bodies[0])
        if len(body_children) != 1:
            return []
        body = body_children[0]
        return _children(projector, body) if _kind(projector, body) == "Expressions" else [body]

    for node in all_nodes:
        if _kind(projector, node) != "MethodDef":
            continue
        for statement in method_statements(node):
            visit_statement(statement, application_context="method-statement")

    applications = [node for node in all_nodes if _kind(projector, node) == "GenericApplication"]
    if len(applications) != len(application_contexts):
        raise GenericValueProjectionError(
            "GenericApplication is outside the authenticated MethodBody, assignment, Call, or block corridor"
        )
    return GenericValueOwnerPlan(
        root,
        application_contexts,
        frozenset(type_node_ids),
        call_with_block_contexts,
        call_with_block_body_statements,
    )


def _walk_subtree(projector: Any, root: dict[str, Any]):
    pending = [root]
    while pending:
        node = pending.pop()
        yield node
        pending.extend(_children(projector, node))


def project_application(projector: Any, raw: dict[str, Any], context: str) -> Any:
    """Emit an authenticated GenericApplication as a Pin Crystal::Generic node."""
    root = projector._active_projection_root
    plan = projector._generic_value_projection_plan
    if (
        projector.generic_value_schema != SELECTOR
        or root is None
        or plan is None
        or not plan.authenticates_application(root, raw, context)
    ):
        raise GenericValueProjectionError(
            "GenericApplication requires its exact source-authenticated value owner and context"
        )
    children = _children(projector, raw)
    span = projector._span(raw)
    edges = [("name", lambda: projector.emit(children[0], context="type"))]
    edges.extend(
        (
            f"type_vars[{index}]",
            lambda child=child: projector.emit(child, context="generic-value-type-argument"),
        )
        for index, child in enumerate(children[1:])
    )
    return projector._make(
        "Crystal::Generic",
        span,
        {"named_args_present": False, "suffix": "None"},
        children=edges,
    )
