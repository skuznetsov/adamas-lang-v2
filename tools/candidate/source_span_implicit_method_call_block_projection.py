"""Source-derived projection for one opt-in implicit call/block corridor.

The normalizer enables this path only under its exact successor selector. It
never consumes Pin metadata. It recognizes one direct CallWithBlock in an
ordinary direct MethodDef body, validates the Block source corridor, and
delegates the existing parameter-header validator at emission.
"""

from __future__ import annotations

from dataclasses import dataclass
import importlib.util
import re
import sys
from typing import Any

IMPLICIT_METHOD_CALL_BLOCK_SCHEMA = "source-span-method-implicit-call-block-v1"
FUNCTION_CONTROL_FLOW_SCHEMA = "source-span-function-if-while-v1"
_COMMON = frozenset({
    "ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children",
})
_CALL = _COMMON | {"call_form", "name", "name_span"}
_METHOD = _COMMON | {"name", "name_span", "end_span"}
_BLOCK = _COMMON | {"end_span", "block_parameters", "header_span"}
_NAME = re.compile(rb"[A-Za-z_][A-Za-z0-9_]*\Z")
_IDENTIFIER_BYTE = frozenset(b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_!?=")
_SOURCE_TRIVIA = frozenset(b" \t\r\n\f\v")
_FORBIDDEN_BLOCK_DESCENDANTS = frozenset({
    "Block", "CallWithBlock", "ClassDef", "Def", "FunctionDef", "If", "MethodDef",
    "Unless", "Until", "While",
})


class ImplicitMethodCallBlockProjectionError(ValueError):
    """Candidate/source pair is outside the opt-in implicit-call Block route."""


def validate_profile(
    selector: str | None,
    profile: str,
    def_field_schema: str | None,
    ast_field_schema: str | None,
    block_parameter_schema: str | None,
    block_ast_schema: str | None,
    visibility_receiver_method_schema: str | None,
    function_control_flow_schema: str | None,
    other_selectors: dict[str, Any],
) -> bool:
    """Accept only the exact eight-selector successor; leave older routes closed."""
    if selector is None:
        return False
    if selector != IMPLICIT_METHOD_CALL_BLOCK_SCHEMA:
        raise ImplicitMethodCallBlockProjectionError(
            f"unsupported implicit method-call Block schema: {selector!r}"
        )
    expected = (
        "source-span",
        "call-block-full-ast-v1",
        "generic-types-v2",
        "call-block-params-v1",
        "source-span-full-ast-block-v1",
        "visibility-receiver-method-v1",
        FUNCTION_CONTROL_FLOW_SCHEMA,
    )
    actual = (
        profile,
        def_field_schema,
        ast_field_schema,
        block_parameter_schema,
        block_ast_schema,
        visibility_receiver_method_schema,
        function_control_flow_schema,
    )
    if actual != expected:
        raise ImplicitMethodCallBlockProjectionError(
            "implicit method-call Block requires the exact Block/visibility/FunctionDef-control tuple"
        )
    if type(other_selectors) is not dict or any(value is not None for value in other_selectors.values()):
        raise ImplicitMethodCallBlockProjectionError(
            "implicit method-call Block excludes every other selector"
        )
    return True


def _span(node: dict[str, Any], field: str, source_length: int) -> tuple[int, int]:
    value = node.get(field)
    if (
        type(value) is not list
        or len(value) != 2
        or type(value[0]) is not int
        or type(value[1]) is not int
        or not 0 <= value[0] < value[1] <= source_length
    ):
        raise ImplicitMethodCallBlockProjectionError(f"{node.get('kind')} has an invalid {field}")
    return value[0], value[1]


def _node(node: Any, kind: str, fields: frozenset[str], source_length: int) -> tuple[int, int]:
    if (
        type(node) is not dict
        or set(node) != fields
        or node.get("kind") != kind
        or type(node.get("ref")) is not int
        or node.get("path_is_absolute") is not False
        or node.get("is_struct") is not False
        or node.get("is_abstract") is not False
        or type(node.get("children")) is not list
        or any(type(child) is not dict for child in node["children"])
    ):
        raise ImplicitMethodCallBlockProjectionError(f"{kind} has an unsupported candidate shape")
    return _span(node, "span", source_length)


def _children(node: dict[str, Any]) -> tuple[dict[str, Any], ...]:
    return tuple(node["children"])


def _only(children: tuple[dict[str, Any], ...], kind: str, label: str) -> dict[str, Any]:
    found = [child for child in children if child.get("kind") == kind]
    if len(found) != 1:
        raise ImplicitMethodCallBlockProjectionError(f"{label} requires one direct {kind}")
    return found[0]


def _contained(outer: tuple[int, int], inner: tuple[int, int], label: str) -> None:
    if not outer[0] <= inner[0] < inner[1] <= outer[1]:
        raise ImplicitMethodCallBlockProjectionError(f"{label} is outside its owner span")


def _keyword_boundary(source: bytes, start: int, token: bytes) -> bool:
    end = start + len(token)
    if not 0 <= start <= end <= len(source) or source[start:end] != token:
        return False
    before_ok = start == 0 or source[start - 1] not in _IDENTIFIER_BYTE
    after_ok = end == len(source) or source[end] not in _IDENTIFIER_BYTE
    return before_ok and after_ok


def _trivia_only(source: bytes, start: int, end: int) -> bool:
    """Accept only whitespace and complete line comments in an ownership gap."""
    if not 0 <= start <= end <= len(source):
        return False
    cursor = start
    while cursor < end:
        if source[cursor] in _SOURCE_TRIVIA:
            cursor += 1
        elif source[cursor] == 0x23:  # Crystal line comment.
            cursor += 1
            while cursor < end and source[cursor] not in (0x0A, 0x0D):
                cursor += 1
        else:
            return False
    return True


def _source_name(name: Any, name_span: tuple[int, int], source: bytes, label: str) -> bytes:
    if type(name) is not str:
        raise ImplicitMethodCallBlockProjectionError(f"{label} name must be a source-authored ASCII identifier")
    try:
        encoded = name.encode("ascii", "strict")
    except UnicodeEncodeError as error:
        raise ImplicitMethodCallBlockProjectionError(
            f"{label} name must be a source-authored ASCII identifier"
        ) from error
    if (
        not _NAME.fullmatch(encoded)
        or source[name_span[0]:name_span[1]] != encoded
        or not _keyword_boundary(source, name_span[0], encoded)
    ):
        raise ImplicitMethodCallBlockProjectionError(
            f"{label} name span must own its exact source-authored identifier"
        )
    return encoded


def _ordered_child_spans(
    children: tuple[dict[str, Any], ...], owner_span: tuple[int, int], source_length: int, label: str
) -> tuple[tuple[int, int], ...]:
    spans = tuple(_span(child, "span", source_length) for child in children)
    previous_end = owner_span[0]
    for span in spans:
        _contained(owner_span, span, label)
        if span[0] < previous_end:
            raise ImplicitMethodCallBlockProjectionError(f"{label} children are not source-ordered or overlap")
        previous_end = span[1]
    return spans


def _walk(root: dict[str, Any]):
    pending = [root]
    while pending:
        node = pending.pop()
        yield node
        children = node.get("children")
        if type(children) is list:
            pending.extend(reversed(children))


def _horizontal(source: bytes, start: int, end: int) -> bool:
    return 0 <= start <= end <= len(source) and all(byte in (0x20, 0x09) for byte in source[start:end])


def _method_owner(source: bytes, method: dict[str, Any], method_span: tuple[int, int]) -> None:
    name = method.get("name")
    name_span = _span(method, "name_span", len(source))
    if not _keyword_boundary(source, method_span[0], b"def"):
        raise ImplicitMethodCallBlockProjectionError("ordinary MethodDef must begin at a bounded def keyword")
    _source_name(name, name_span, source, "ordinary MethodDef")
    if (
        not method_span[0] + 3 <= name_span[0] < name_span[1] <= method_span[1]
        or not _horizontal(source, method_span[0] + 3, name_span[0])
    ):
        raise ImplicitMethodCallBlockProjectionError(
            "ordinary MethodDef must own its source-authored def keyword and method name"
        )


def _statement_layout(
    source: bytes,
    children: tuple[dict[str, Any], ...],
    spans: tuple[tuple[int, int], ...],
    owner_span: tuple[int, int],
    label: str,
    *,
    check_leading_gap: bool = True,
) -> None:
    if not children or len(children) != len(spans):
        raise ImplicitMethodCallBlockProjectionError(f"{label} requires ordered nonempty statement spans")
    previous_end = owner_span[0] if check_leading_gap else spans[0][0]
    for index, span in enumerate(spans):
        if span[0] < previous_end or not _contained_no_raise(owner_span, span):
            raise ImplicitMethodCallBlockProjectionError(
                f"{label} statements are not source-ordered or contained"
            )
        if (index or check_leading_gap) and not _trivia_only(source, previous_end, span[0]):
            raise ImplicitMethodCallBlockProjectionError(f"{label} statement gap contains unsupported source")
        previous_end = span[1]


def _contained_no_raise(outer: tuple[int, int], inner: tuple[int, int]) -> bool:
    return outer[0] <= inner[0] < inner[1] <= outer[1]


def _end_token(source: bytes, span: tuple[int, int], label: str) -> None:
    if (
        span[1] - span[0] != 3
        or source[span[0]:span[1]] != b"end"
        or not _keyword_boundary(source, span[0], b"end")
    ):
        raise ImplicitMethodCallBlockProjectionError(f"{label} must own its exact bounded end keyword")


def _freeze_json(value: Any) -> Any:
    """Snapshot candidate header metadata without retaining mutable containers."""
    if value is None or type(value) in {bool, int, str}:
        return value
    if type(value) is list:
        return tuple(_freeze_json(item) for item in value)
    if type(value) is dict and all(type(key) is str for key in value):
        return tuple((key, _freeze_json(item)) for key, item in sorted(value.items()))
    raise ImplicitMethodCallBlockProjectionError("Block parameter/header metadata has an unsupported value")


def _block_header_signature(block: dict[str, Any], source_length: int) -> tuple[Any, Any]:
    """Capture only the parameter/header values whose source guard is reused."""
    parameters = block.get("block_parameters")
    header_span = block.get("header_span")
    if type(parameters) is not list:
        raise ImplicitMethodCallBlockProjectionError("Block requires an ordered block_parameters list")
    if header_span is not None:
        _span(block, "header_span", source_length)
    return _freeze_json(parameters), _freeze_json(header_span)


def _block_parameter_projection_module() -> Any:
    """Load the existing narrow authored-parameter/header validator."""
    module_name = "_adamas_source_span_block_parameter_projection"
    module = sys.modules.get(module_name)
    if module is None:
        from pathlib import Path

        helper_path = Path(__file__).with_name("source_span_block_parameter_projection.py")
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise ImplicitMethodCallBlockProjectionError(
                "cannot load the Block parameter source-span projector"
            )
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except Exception:
            sys.modules.pop(module_name, None)
            raise
    return module


def build_implicit_method_call_block_plan(
    source: bytes, root: dict[str, Any]
) -> "ImplicitMethodCallBlockPlan":
    """Build one root-scoped fact from candidate structure and exact source bytes."""
    if type(source) is not bytes:
        raise ImplicitMethodCallBlockProjectionError("source must be immutable bytes")
    root_span = _node(root, "Expressions", _COMMON, len(source))
    root_children = _children(root)
    root_child_spans = _ordered_child_spans(root_children, root_span, len(source), "top-level Expressions")
    _statement_layout(source, root_children, root_child_spans, root_span, "top-level Expressions")
    class_def = _only(root_children, "ClassDef", "top-level Expressions")
    class_span = _node(class_def, "ClassDef", _COMMON | {"end_span"}, len(source))
    _contained(root_span, class_span, "ClassDef")
    if not _keyword_boundary(source, class_span[0], b"class"):
        raise ImplicitMethodCallBlockProjectionError("ClassDef must begin at its authored class keyword")
    class_children = _children(class_def)
    if len(class_children) != 2 or class_children[0].get("kind") != "Path" or class_children[1].get("kind") != "NominalBody":
        raise ImplicitMethodCallBlockProjectionError("ClassDef requires its exact Path then NominalBody shape")
    class_child_spans = _ordered_child_spans(class_children, class_span, len(source), "ClassDef")
    if not _trivia_only(source, class_span[0] + len(b"class"), class_child_spans[0][0]):
        raise ImplicitMethodCallBlockProjectionError("ClassDef path must follow its class keyword through trivia")
    if not _trivia_only(source, class_child_spans[0][1], class_child_spans[1][0]):
        raise ImplicitMethodCallBlockProjectionError("ClassDef children must be separated only by syntax trivia")
    nominal = class_children[1]
    nominal_span = _node(nominal, "NominalBody", _COMMON, len(source))
    _contained(class_span, nominal_span, "NominalBody")
    nominal_children = _children(nominal)
    nominal_child_spans = _ordered_child_spans(nominal_children, nominal_span, len(source), "NominalBody")
    _statement_layout(source, nominal_children, nominal_child_spans, nominal_span, "NominalBody")
    methods = [child for child in nominal_children if child.get("kind") == "MethodDef"]
    if len(methods) != 1:
        raise ImplicitMethodCallBlockProjectionError("NominalBody requires one direct ordinary MethodDef owner")
    method = methods[0]
    method_span = _node(method, "MethodDef", _METHOD, len(source))
    _contained(nominal_span, method_span, "MethodDef")
    _method_owner(source, method, method_span)
    method_end = _span(method, "end_span", len(source))
    if method_end[1] != method_span[1]:
        raise ImplicitMethodCallBlockProjectionError("MethodDef span must end at its candidate-owned end_span")
    _end_token(source, method_end, "MethodDef")
    class_end = _span(class_def, "end_span", len(source))
    if (
        class_end[1] != class_span[1]
        or nominal_span[1] > class_end[0]
        or not _trivia_only(source, nominal_span[1], class_end[0])
    ):
        raise ImplicitMethodCallBlockProjectionError("ClassDef body/end boundary is not source-derived")
    _end_token(source, class_end, "ClassDef")
    method_children = _children(method)
    if len(method_children) != 2 or method_children[0].get("kind") != "MethodSignature" or method_children[1].get("kind") != "MethodBody":
        raise ImplicitMethodCallBlockProjectionError("MethodDef requires signature then MethodBody")
    method_child_spans = _ordered_child_spans(method_children, method_span, len(source), "MethodDef")
    signature, body = method_children
    signature_span = _node(signature, "MethodSignature", _COMMON, len(source))
    body_span = _node(body, "MethodBody", _COMMON, len(source))
    _contained(method_span, signature_span, "MethodSignature")
    _contained(method_span, body_span, "MethodBody")
    if (
        signature_span[0] != _span(method, "name_span", len(source))[1]
        or signature_span[1] > body_span[0]
        or not _trivia_only(source, method_child_spans[0][1], method_child_spans[1][0])
        or not _trivia_only(source, body_span[1], method_end[0])
    ):
        raise ImplicitMethodCallBlockProjectionError(
            "MethodSignature, MethodBody, and closing end must match the direct MethodDef source layout"
        )
    body_children = _children(body)
    if len(body_children) != 1 or body_children[0].get("kind") != "Expressions":
        raise ImplicitMethodCallBlockProjectionError("MethodBody requires one direct Expressions node")
    expressions = body_children[0]
    expressions_span = _node(expressions, "Expressions", _COMMON, len(source))
    _contained(body_span, expressions_span, "MethodBody Expressions")
    if expressions_span != body_span:
        raise ImplicitMethodCallBlockProjectionError("MethodBody Expressions must own the exact body span")
    statements = _children(expressions)
    spans = _ordered_child_spans(statements, expressions_span, len(source), "MethodBody")
    _statement_layout(source, statements, spans, expressions_span, "MethodBody")
    wrappers = [node for node in _walk(root) if node.get("kind") == "CallWithBlock"]
    direct_wrappers = [statement for statement in statements if statement.get("kind") == "CallWithBlock"]
    if len(wrappers) != 1 or len(direct_wrappers) != 1 or wrappers[0] is not direct_wrappers[0]:
        raise ImplicitMethodCallBlockProjectionError(
            "the opt-in route requires one CallWithBlock directly owned by the selected ordinary MethodBody"
        )
    wrapper = direct_wrappers[0]
    wrapper_span = _node(wrapper, "CallWithBlock", _COMMON, len(source))
    _contained(expressions_span, wrapper_span, "CallWithBlock")
    wrapper_children = _children(wrapper)
    if len(wrapper_children) != 2 or wrapper_children[0].get("kind") != "Call" or wrapper_children[1].get("kind") != "Block":
        raise ImplicitMethodCallBlockProjectionError("CallWithBlock requires ordered Call and Block children")
    wrapper_child_spans = _ordered_child_spans(wrapper_children, wrapper_span, len(source), "CallWithBlock")
    call, block = wrapper_children
    call_span = _node(call, "Call", _CALL, len(source))
    block_span = _node(block, "Block", _BLOCK, len(source))
    call_name_span = _span(call, "name_span", len(source))
    call_name_bytes = _source_name(call.get("name"), call_name_span, source, "implicit Call")
    if (
        call.get("call_form") != "Implicit"
        or call.get("children")
        or call_name_span != call_span
        or source[call_span[0]:call_span[1]] != call_name_bytes
    ):
        raise ImplicitMethodCallBlockProjectionError(
            "the selected Call must be a childless source-owned Implicit method name"
        )
    if (
        wrapper_span != (call_span[0], block_span[1])
        or call_span[1] >= block_span[0]
        or wrapper_child_spans[0] != call_span
        or wrapper_child_spans[1] != block_span
        or not _keyword_boundary(source, block_span[0], b"do")
        or not _trivia_only(source, call_span[1], block_span[0])
    ):
        raise ImplicitMethodCallBlockProjectionError(
            "CallWithBlock must cover its implicit Call and final do-Block with supported trivia"
        )
    _contained(wrapper_span, call_span, "implicit Call")
    _contained(wrapper_span, block_span, "Block")
    block_children = _children(block)
    block_statement_spans = _ordered_child_spans(block_children, block_span, len(source), "Block body")
    _statement_layout(
        source, block_children, block_statement_spans, block_span, "Block body", check_leading_gap=False
    )
    for child in _walk(block):
        if child is block:
            continue
        if child.get("kind") in _FORBIDDEN_BLOCK_DESCENDANTS:
            raise ImplicitMethodCallBlockProjectionError(
                f"Block body contains unsupported nested control or owner node {child.get('kind')}"
            )
    block_end = _span(block, "end_span", len(source))
    _end_token(source, block_end, "Block")
    if (
        block_end[1] != block_span[1]
        or block_statement_spans[-1][1] > block_end[0]
        or not _trivia_only(source, block_statement_spans[-1][1], block_end[0])
    ):
        raise ImplicitMethodCallBlockProjectionError("Block body/end boundary is not source-derived")
    wrapper_index = next(index for index, statement in enumerate(statements) if statement is wrapper)
    if spans[wrapper_index] != wrapper_span:
        raise ImplicitMethodCallBlockProjectionError(
            "CallWithBlock wrapper span must equal its direct MethodBody statement span"
        )
    return ImplicitMethodCallBlockPlan(
        source=source,
        root=root,
        root_children=root_children,
        root_span=root_span,
        class_def=class_def,
        class_span=class_span,
        class_end_span=class_end,
        class_children=class_children,
        nominal=nominal,
        nominal_span=nominal_span,
        nominal_children=_children(nominal),
        method=method,
        method_span=method_span,
        method_children=method_children,
        signature=signature,
        signature_span=signature_span,
        body=body,
        body_span=body_span,
        body_children=body_children,
        expressions=expressions,
        expressions_span=expressions_span,
        statements=statements,
        statement_spans=spans,
        wrapper=wrapper,
        wrapper_children=wrapper_children,
        wrapper_span=wrapper_span,
        call=call,
        call_span=call_span,
        block=block,
        block_span=block_span,
        block_children=block_children,
        block_statement_spans=block_statement_spans,
        block_end_span=block_end,
        block_header_signature=_block_header_signature(block, len(source)),
        call_name=call["name"],
    )


@dataclass(frozen=True)
class ImplicitMethodCallBlockFact:
    wrapper: dict[str, Any]
    call: dict[str, Any]
    block: dict[str, Any]
    owner_method: dict[str, Any]
    wrapper_span: tuple[int, int]
    call_span: tuple[int, int]
    block_span: tuple[int, int]
    method_name: str
    call_name: str


@dataclass(frozen=True)
class ImplicitMethodCallBlockLocalOpAssignFact:
    """Opaque admission for one selected direct Block-body local OpAssign."""

    plan: "ImplicitMethodCallBlockPlan"
    source: bytes
    root: dict[str, Any]
    wrapper_fact: ImplicitMethodCallBlockFact
    raw: dict[str, Any]
    child_index: int
    children: tuple[dict[str, Any], ...]
    raw_span: tuple[int, int]
    target_span: tuple[int, int]
    value_span: tuple[int, int]


@dataclass(frozen=True)
class ImplicitMethodCallBlockPlan:
    source: bytes
    root: dict[str, Any]
    root_children: tuple[dict[str, Any], ...]
    root_span: tuple[int, int]
    class_def: dict[str, Any]
    class_span: tuple[int, int]
    class_end_span: tuple[int, int]
    class_children: tuple[dict[str, Any], ...]
    nominal: dict[str, Any]
    nominal_span: tuple[int, int]
    nominal_children: tuple[dict[str, Any], ...]
    method: dict[str, Any]
    method_span: tuple[int, int]
    method_children: tuple[dict[str, Any], ...]
    signature: dict[str, Any]
    signature_span: tuple[int, int]
    body: dict[str, Any]
    body_span: tuple[int, int]
    body_children: tuple[dict[str, Any], ...]
    expressions: dict[str, Any]
    expressions_span: tuple[int, int]
    statements: tuple[dict[str, Any], ...]
    statement_spans: tuple[tuple[int, int], ...]
    wrapper: dict[str, Any]
    wrapper_children: tuple[dict[str, Any], ...]
    wrapper_span: tuple[int, int]
    call: dict[str, Any]
    call_span: tuple[int, int]
    block: dict[str, Any]
    block_span: tuple[int, int]
    block_children: tuple[dict[str, Any], ...]
    block_statement_spans: tuple[tuple[int, int], ...]
    block_end_span: tuple[int, int]
    block_header_signature: tuple[Any, Any]
    call_name: str

    def fact_for_wrapper(
        self, active_source: bytes | None, active_root: dict[str, Any] | None, wrapper: dict[str, Any]
    ) -> ImplicitMethodCallBlockFact | None:
        if (
            active_source is not self.source
            or type(active_source) is not bytes
            or active_source != self.source
            or active_root is not self.root
            or wrapper is not self.wrapper
        ):
            return None
        try:
            current = build_implicit_method_call_block_plan(active_source, active_root)
        except ImplicitMethodCallBlockProjectionError:
            return None
        refs = (
            (current.root_children, self.root_children),
            (current.class_children, self.class_children),
            (current.nominal_children, self.nominal_children),
            (current.method_children, self.method_children),
            (current.body_children, self.body_children),
            (current.statements, self.statements),
            (current.wrapper_children, self.wrapper_children),
            (current.block_children, self.block_children),
        )
        if any(len(a) != len(b) or any(x is not y for x, y in zip(a, b)) for a, b in refs):
            return None
        identity_pairs = (
            (current.class_def, self.class_def), (current.nominal, self.nominal),
            (current.method, self.method), (current.signature, self.signature),
            (current.body, self.body), (current.expressions, self.expressions),
            (current.wrapper, self.wrapper), (current.call, self.call), (current.block, self.block),
        )
        if any(a is not b for a, b in identity_pairs):
            return None
        span_pairs = (
            (current.root_span, self.root_span), (current.class_span, self.class_span),
            (current.nominal_span, self.nominal_span), (current.method_span, self.method_span),
            (current.signature_span, self.signature_span), (current.body_span, self.body_span),
            (current.expressions_span, self.expressions_span),
            (current.class_end_span, self.class_end_span),
            (current.wrapper_span, self.wrapper_span), (current.call_span, self.call_span),
            (current.block_span, self.block_span), (current.block_end_span, self.block_end_span),
            (current.statement_spans, self.statement_spans),
            (current.block_statement_spans, self.block_statement_spans),
            (current.block_header_signature, self.block_header_signature),
        )
        if any(a != b for a, b in span_pairs) or current.call_name != self.call_name:
            return None
        return ImplicitMethodCallBlockFact(
            wrapper=self.wrapper,
            call=self.call,
            block=self.block,
            owner_method=self.method,
            wrapper_span=self.wrapper_span,
            call_span=self.call_span,
            block_span=self.block_span,
            method_name=self.method["name"],
            call_name=self.call_name,
        )

    def fact_for_local_op_assign(
        self,
        active_source: bytes | None,
        active_root: dict[str, Any] | None,
        raw: dict[str, Any],
    ) -> ImplicitMethodCallBlockLocalOpAssignFact | None:
        """Authorize only a direct selected Block child; reuse the full owner-plan guard."""
        if type(self) is not ImplicitMethodCallBlockPlan or type(active_source) is not bytes or type(raw) is not dict:
            return None
        wrapper_fact = self.fact_for_wrapper(active_source, active_root, self.wrapper)
        if wrapper_fact is None:
            return None
        matches = [index for index, child in enumerate(self.block_children) if child is raw]
        raw_children = raw.get("children")
        if (
            len(matches) != 1
            or raw.get("kind") != "OpAssign"
            or type(raw_children) is not list
            or len(raw_children) != 2
            or any(type(child) is not dict for child in raw_children)
            or raw_children[0].get("kind") != "Var"
        ):
            return None
        try:
            raw_span = _span(raw, "span", len(active_source))
            target_span = _span(raw_children[0], "span", len(active_source))
            value_span = _span(raw_children[1], "span", len(active_source))
        except (ImplicitMethodCallBlockProjectionError, TypeError, KeyError):
            return None
        return ImplicitMethodCallBlockLocalOpAssignFact(
            plan=self,
            source=active_source,
            root=active_root,
            wrapper_fact=wrapper_fact,
            raw=raw,
            child_index=matches[0],
            children=tuple(raw_children),
            raw_span=raw_span,
            target_span=target_span,
            value_span=value_span,
        )


def validate_local_op_assign_fact(
    projector: Any,
    raw: dict[str, Any],
    children: Any,
    span: tuple[int, int],
    fact: Any,
) -> bool:
    """Revalidate the opaque selected-child fact against the active project root."""
    if type(fact) is not ImplicitMethodCallBlockLocalOpAssignFact:
        return False
    plan = getattr(projector, "_implicit_method_call_block_projection_plan", None)
    source = getattr(projector, "source", None)
    root = getattr(projector, "_active_projection_root", None)
    if (
        type(plan) is not ImplicitMethodCallBlockPlan
        or type(fact.wrapper_fact) is not ImplicitMethodCallBlockFact
        or getattr(projector, "implicit_method_call_block_schema", None)
        != IMPLICIT_METHOD_CALL_BLOCK_SCHEMA
        or plan is not fact.plan
        or source is not fact.source
        or root is not fact.root
        or raw is not fact.raw
        or type(children) is not list
        or len(children) != 2
        or any(actual is not expected for actual, expected in zip(children, fact.children))
        or type(span) is not tuple
        or span != fact.raw_span
    ):
        return False
    current = plan.fact_for_local_op_assign(source, root, raw)
    return bool(
        current is not None
        and current.plan is fact.plan
        and current.raw is fact.raw
        and current.child_index == fact.child_index
        and len(current.children) == len(fact.children)
        and all(actual is expected for actual, expected in zip(current.children, fact.children))
        and current.raw_span == fact.raw_span
        and current.target_span == fact.target_span
        and current.value_span == fact.value_span
        and current.wrapper_fact.wrapper is fact.wrapper_fact.wrapper
        and current.wrapper_fact.call is fact.wrapper_fact.call
        and current.wrapper_fact.block is fact.wrapper_fact.block
        and current.wrapper_fact.owner_method is fact.wrapper_fact.owner_method
    )


def project_implicit_method_call_block(
    projector: Any,
    raw: dict[str, Any],
    context: str,
    plan: ImplicitMethodCallBlockPlan | None,
):
    """Emit only the current selected fact; caller's Pin tree is not consulted."""
    root = getattr(projector, "_active_projection_root", None)
    fact = None if plan is None else plan.fact_for_wrapper(projector.source, root, raw)
    if fact is None or context != "method-statement":
        raise ImplicitMethodCallBlockProjectionError(
            "implicit method-call Block requires its live direct MethodBody fact"
        )
    call, block = fact.call, fact.block
    block_children = projector._children(block)
    body_spans = [projector._span(child) for child in block_children]
    parameters_module = _block_parameter_projection_module()
    try:
        parameters = parameters_module._validate_parameter_header(
            projector, block, body_spans[0][0], body_end=body_spans[-1][1]
        )
    except parameters_module.BlockParameterProjectionError as error:
        raise ImplicitMethodCallBlockProjectionError(str(error)) from error
    if set(block) != _BLOCK or not all(block.get(key) is False for key in ("path_is_absolute", "is_struct", "is_abstract")):
        raise ImplicitMethodCallBlockProjectionError("Block lost its exact full-AST parameter/header contract")
    projector._claim_ref(call)
    projector._claim_ref(block)
    block_edges = [
        (f"args[{index}]", lambda item=item: projector._make(
            "Crystal::Var", item["name_span"], {"name": item["name"], "has_doc": False}, point=True,
        ))
        for index, item in enumerate(parameters)
    ]
    if len(block_children) == 1:
        block_edges.append(("body", lambda: projector.emit(block_children[0], context="method-block-statement")))
    else:
        block_edges.append(("body", lambda: projector._expressions([
            lambda item=item: projector.emit(item, context="method-block-statement")
            for item in block_children
        ])))
    block_fields = {
        "argument_count": len(parameters),
        "splat_index": None,
        "has_splat": False,
        "has_unpacks": False,
        "unpack_indices": [],
    }
    return projector._make(
        "Crystal::Call",
        fact.wrapper_span,
        {
            "name": fact.call_name,
            "name_size": len(fact.call_name.encode("utf-8")),
            "has_obj": False,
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
        name_span=fact.call_span,
        children=[("block", lambda: projector._make(
            "Crystal::Block", fact.block_span, block_fields, children=block_edges,
        ))],
    )
