"""Narrow source-derived projection plan for direct FunctionDef If/While nodes.

This module deliberately does not consume Pin metadata.  The selected control
nodes, their owner, and the authored ``else`` byte are derived from the raw
candidate tree and the source bytes alone.  Pin fields are compared later by
the normalizer.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any


FUNCTION_CONTROL_FLOW_SCHEMA = "source-span-function-if-while-v1"
SOURCE_SPAN_PROFILE = "source-span"
DEFINITION_FIELD_SCHEMA = "call-block-full-ast-v1"
AST_FIELD_SCHEMA = "generic-types-v2"
BLOCK_PARAMETER_SCHEMA = "call-block-params-v1"
BLOCK_AST_SCHEMA = "source-span-full-ast-block-v1"
VISIBILITY_RECEIVER_METHOD_SCHEMA = "visibility-receiver-method-v1"

_COMMON_KEYS = frozenset(
    {
        "ref",
        "kind",
        "span",
        "path_is_absolute",
        "is_struct",
        "is_abstract",
        "children",
    }
)
_CONTROL_KINDS = frozenset(
    {
        "If",
        "Unless",
        "While",
        "Until",
        "Case",
        "CaseWhen",
        "Select",
        "For",
        "Begin",
        "Rescue",
        "Ensure",
    }
)
_IDENTIFIER_START = frozenset(b"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_")
_IDENTIFIER_CONTINUE = frozenset(
    b"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_0123456789?!"
)
_HORIZONTAL_SPACE = frozenset((0x20, 0x09, 0x0C))


class FunctionControlFlowProjectionError(ValueError):
    """The raw source/candidate pair is outside this exact projection route."""


def validate_function_control_flow_profile(
    selector: str | None,
    profile: str,
    def_field_schema: str | None,
    ast_field_schema: str | None,
    block_parameter_schema: str | None,
    block_ast_schema: str | None,
    visibility_receiver_method_schema: str | None,
    other_selectors: dict[str, Any],
) -> bool:
    """Validate the exact successor tuple without changing legacy profiles."""

    if selector is None:
        return False
    if selector != FUNCTION_CONTROL_FLOW_SCHEMA:
        raise FunctionControlFlowProjectionError(
            f"unsupported function control-flow schema: {selector!r}"
        )
    expected = (
        SOURCE_SPAN_PROFILE,
        DEFINITION_FIELD_SCHEMA,
        AST_FIELD_SCHEMA,
        BLOCK_PARAMETER_SCHEMA,
        BLOCK_AST_SCHEMA,
        VISIBILITY_RECEIVER_METHOD_SCHEMA,
    )
    actual = (
        profile,
        def_field_schema,
        ast_field_schema,
        block_parameter_schema,
        block_ast_schema,
        visibility_receiver_method_schema,
    )
    if actual != expected:
        raise FunctionControlFlowProjectionError(
            "function control-flow schema requires the exact source-span "
            "FunctionDef/Block/visibility selector tuple"
        )
    if type(other_selectors) is not dict or any(
        value is not None for value in other_selectors.values()
    ):
        raise FunctionControlFlowProjectionError(
            "function control-flow schema excludes every other selector"
        )
    return True


@dataclass(frozen=True)
class FunctionControlFlowPlan:
    """One identity-bound direct FunctionDef control corridor."""

    source: bytes
    root: dict[str, Any]
    root_children: tuple[dict[str, Any], ...]
    root_span: tuple[int, int]
    function: dict[str, Any]
    function_span: tuple[int, int]
    function_children: tuple[dict[str, Any], ...]
    signature: dict[str, Any]
    signature_span: tuple[int, int]
    body: dict[str, Any]
    body_span: tuple[int, int]
    body_children: tuple[dict[str, Any], ...]
    body_expressions: dict[str, Any]
    body_expressions_span: tuple[int, int]
    body_statements: tuple[dict[str, Any], ...]
    body_statement_spans: tuple[tuple[int, int], ...]
    if_node: dict[str, Any]
    if_children: tuple[dict[str, Any], ...]
    if_span: tuple[int, int]
    while_node: dict[str, Any]
    while_children: tuple[dict[str, Any], ...]
    while_span: tuple[int, int]
    else_byte: int

    def _matches_current_tree(
        self,
        active_source: bytes | None,
        active_root: dict[str, Any] | None,
    ) -> bool:
        """Rebuild the source/tree proof before consuming a saved node fact.

        The frozen dataclass protects only the plan's references. Candidate
        dictionaries and their child arrays remain mutable, so identity alone
        cannot prove that a selected node is still attached to its original
        owner. Re-running the small bounded plan builder checks the live
        root-to-node path and the source-derived token facts at each use.
        """
        if (
            active_root is not self.root
            or active_source is not self.source
            or type(active_source) is not bytes
            or active_source != self.source
        ):
            return False
        try:
            current = build_function_control_flow_plan(active_source, active_root)
        except FunctionControlFlowProjectionError:
            return False
        return (
            _same_identity_sequence(current.root_children, self.root_children)
            and current.root_span == self.root_span
            and current.function is self.function
            and current.function_span == self.function_span
            and _same_identity_sequence(current.function_children, self.function_children)
            and current.signature is self.signature
            and current.signature_span == self.signature_span
            and current.body is self.body
            and current.body_span == self.body_span
            and _same_identity_sequence(current.body_children, self.body_children)
            and current.body_expressions is self.body_expressions
            and current.body_expressions_span == self.body_expressions_span
            and _same_identity_sequence(current.body_statements, self.body_statements)
            and current.body_statement_spans == self.body_statement_spans
            and current.if_node is self.if_node
            and _same_identity_sequence(current.if_children, self.if_children)
            and current.if_span == self.if_span
            and current.while_node is self.while_node
            and _same_identity_sequence(current.while_children, self.while_children)
            and current.while_span == self.while_span
            and current.else_byte == self.else_byte
        )

    def authored_else_byte(
        self,
        active_source: bytes | None,
        active_root: dict[str, Any] | None,
        raw_node: dict[str, Any],
        children: list[dict[str, Any]],
        span: tuple[int, int],
    ) -> int | None:
        if (
            not self._matches_current_tree(active_source, active_root)
            or raw_node is not self.if_node
            or span != self.if_span
            or len(children) != len(self.if_children)
            or any(actual is not expected for actual, expected in zip(children, self.if_children))
        ):
            return None
        return self.else_byte

    def owns_while(
        self,
        active_source: bytes | None,
        active_root: dict[str, Any] | None,
        raw_node: dict[str, Any],
        children: list[dict[str, Any]],
        span: tuple[int, int],
    ) -> bool:
        return (
            self._matches_current_tree(active_source, active_root)
            and raw_node is self.while_node
            and span == self.while_span
            and len(children) == len(self.while_children)
            and all(actual is expected for actual, expected in zip(children, self.while_children))
        )


def build_function_control_flow_plan(
    source: bytes, root: dict[str, Any]
) -> FunctionControlFlowPlan:
    """Find and validate one direct FunctionDef If/While sequence from source.

    The admitted body contains one direct If with an authored else, immediately
    followed by one direct While.  Nested or additional control nodes are
    refused.  The closing ``end`` and ``else`` positions are lexed from source;
    Pin end_location is intentionally not accepted by this API.
    """

    if type(source) is not bytes:
        raise FunctionControlFlowProjectionError("source must be immutable bytes")
    if type(root) is not dict:
        raise FunctionControlFlowProjectionError("candidate root must be an object")
    root_span = _span(root, "root", len(source))
    _require_node(root, "Expressions", _COMMON_KEYS, "root")
    root_children = _children(root, "root")
    functions = [node for node in root_children if node.get("kind") == "FunctionDef"]
    if len(functions) != 1:
        raise FunctionControlFlowProjectionError(
            "function control-flow route requires one top-level FunctionDef"
        )
    function = functions[0]
    function_span = _span(function, "FunctionDef", len(source))
    _require_node(
        function,
        "FunctionDef",
        _COMMON_KEYS | {"name", "name_span"},
        "FunctionDef",
    )
    _require_contained(root_span, function_span, "FunctionDef is outside root")
    signature_body_list = _children(function, "FunctionDef")
    signature_body = tuple(signature_body_list)
    if (
        len(signature_body) != 2
        or signature_body[0].get("kind") != "FunctionSignature"
        or signature_body[1].get("kind") != "FunctionBody"
    ):
        raise FunctionControlFlowProjectionError(
            "FunctionDef must own one signature followed by one FunctionBody"
        )
    signature = signature_body[0]
    body = signature_body[1]
    signature_span = _span(signature, "FunctionSignature", len(source))
    _require_node(body, "FunctionBody", _COMMON_KEYS, "FunctionBody")
    body_span = _span(body, "FunctionBody", len(source))
    _require_contained(function_span, signature_span, "FunctionSignature is outside FunctionDef")
    _require_contained(function_span, body_span, "FunctionBody is outside FunctionDef")
    _require_ordered((signature_span, body_span), "FunctionDef signature and body")
    body_children_list = _children(body, "FunctionBody")
    body_children = tuple(body_children_list)
    if len(body_children) != 1 or body_children[0].get("kind") != "Expressions":
        raise FunctionControlFlowProjectionError(
            "FunctionBody must contain one Expressions node"
        )
    body_expressions = body_children[0]
    _require_node(
        body_expressions, "Expressions", _COMMON_KEYS, "FunctionBody Expressions"
    )
    body_expressions_span = _span(
        body_expressions, "FunctionBody Expressions", len(source)
    )
    _require_contained(
        body_span, body_expressions_span, "FunctionBody Expressions is outside FunctionBody"
    )
    statements = tuple(_children(body_expressions, "FunctionBody Expressions"))
    statement_spans = [
        _span(statement, "FunctionBody statement", len(source)) for statement in statements
    ]
    _require_ordered(statement_spans, "FunctionBody statements")
    for statement_span in statement_spans:
        _require_contained(
            body_expressions_span,
            statement_span,
            "FunctionBody statement is outside its Expressions owner",
        )
    if_indices = [i for i, statement in enumerate(statements) if statement.get("kind") == "If"]
    while_indices = [
        i for i, statement in enumerate(statements) if statement.get("kind") == "While"
    ]
    if len(if_indices) != 1 or len(while_indices) != 1 or while_indices[0] != if_indices[0] + 1:
        raise FunctionControlFlowProjectionError(
            "FunctionDef requires one direct If immediately followed by one direct While"
        )
    if_node = statements[if_indices[0]]
    while_node = statements[while_indices[0]]
    _require_node(if_node, "If", _COMMON_KEYS, "direct FunctionDef If")
    _require_node(while_node, "While", _COMMON_KEYS, "direct FunctionDef While")
    if_span = _span(if_node, "direct FunctionDef If", len(source))
    while_span = _span(while_node, "direct FunctionDef While", len(source))
    _require_contained(body_span, if_span, "If is outside FunctionBody")
    _require_contained(body_span, while_span, "While is outside FunctionBody")
    if if_span[1] > while_span[0]:
        raise FunctionControlFlowProjectionError("direct If and While overlap")

    if_children = tuple(_children(if_node, "direct FunctionDef If"))
    while_children = tuple(_children(while_node, "direct FunctionDef While"))
    if len(if_children) != 3:
        raise FunctionControlFlowProjectionError(
            "direct FunctionDef If requires condition, then-body, and else-body"
        )
    if len(while_children) != 2:
        raise FunctionControlFlowProjectionError(
            "direct FunctionDef While requires condition and body"
        )
    if_child_spans = [
        _span(child, "If child", len(source)) for child in if_children
    ]
    while_child_spans = [
        _span(child, "While child", len(source)) for child in while_children
    ]
    _require_ordered(if_child_spans, "If children")
    _require_ordered(while_child_spans, "While children")
    for child_span in if_child_spans:
        _require_contained(if_span, child_span, "If child is outside If")
    for child_span in while_child_spans:
        _require_contained(while_span, child_span, "While child is outside While")

    allowed_controls = {id(if_node), id(while_node)}
    for node in _walk(function):
        if node.get("kind") in _CONTROL_KINDS and id(node) not in allowed_controls:
            raise FunctionControlFlowProjectionError(
                "nested or extra control node is outside the FunctionDef corridor"
            )

    if_byte, _ = if_span
    condition_start, condition_end = if_child_spans[0]
    then_start, then_end = if_child_spans[1]
    else_start, else_end = if_child_spans[2]
    if not _keyword_at(source, if_byte, b"if"):
        raise FunctionControlFlowProjectionError("If span does not start at the if keyword")
    header_start = if_byte + 2
    header = _scan_gap(source, header_start, condition_start)
    if header.tokens or not header.horizontal_space:
        raise FunctionControlFlowProjectionError(
            "If keyword must be separated from its condition by horizontal space"
        )
    condition_gap = _scan_gap(source, condition_end, then_start)
    if condition_gap.tokens or not condition_gap.line_separator:
        raise FunctionControlFlowProjectionError(
            "If condition must end at a statement separator before its then-body"
        )
    else_gap = _scan_gap(source, then_end, else_start)
    if (
        len(else_gap.tokens) != 1
        or else_gap.tokens[0][0] != b"else"
        or not else_gap.line_separator
        or not _word_boundary(source, else_gap.tokens[0][1], else_gap.tokens[0][2])
    ):
        raise FunctionControlFlowProjectionError(
            "direct If requires one authored else keyword before its else-body"
        )
    else_byte = else_gap.tokens[0][1]
    closing_start = if_span[1] - 3
    if closing_start < else_end or source[closing_start : if_span[1]] != b"end":
        raise FunctionControlFlowProjectionError(
            "direct If span must end at its own source-authored end keyword"
        )
    closing_gap = _scan_gap(source, else_end, if_span[1])
    if (
        len(closing_gap.tokens) != 1
        or closing_gap.tokens[0] != (b"end", closing_start, if_span[1])
        or not _word_boundary(source, closing_start, if_span[1])
    ):
        raise FunctionControlFlowProjectionError(
            "direct If closing end must match its source span, not nested or trivia text"
        )
    while_byte = while_span[0]
    if not _keyword_at(source, while_byte, b"while"):
        raise FunctionControlFlowProjectionError(
            "While span does not start at the while keyword"
        )

    return FunctionControlFlowPlan(
        source=source,
        root=root,
        root_children=tuple(root_children),
        root_span=root_span,
        function=function,
        function_span=function_span,
        function_children=signature_body,
        signature=signature,
        signature_span=signature_span,
        body=body,
        body_span=body_span,
        body_children=body_children,
        body_expressions=body_expressions,
        body_expressions_span=body_expressions_span,
        body_statements=statements,
        body_statement_spans=tuple(statement_spans),
        if_node=if_node,
        if_children=if_children,
        if_span=if_span,
        while_node=while_node,
        while_children=while_children,
        while_span=while_span,
        else_byte=else_byte,
    )


def _same_identity_sequence(
    current: tuple[dict[str, Any], ...], expected: tuple[dict[str, Any], ...]
) -> bool:
    return len(current) == len(expected) and all(
        actual is wanted for actual, wanted in zip(current, expected)
    )


@dataclass(frozen=True)
class _GapScan:
    tokens: tuple[tuple[bytes, int, int], ...]
    line_separator: bool
    horizontal_space: bool


def _scan_gap(source: bytes, start: int, end: int) -> _GapScan:
    if start < 0 or end < start or end > len(source):
        raise FunctionControlFlowProjectionError("invalid source gap bounds")
    tokens: list[tuple[bytes, int, int]] = []
    line_separator = False
    horizontal_space = False
    i = start
    while i < end:
        byte = source[i]
        if byte in _HORIZONTAL_SPACE:
            horizontal_space = True
            i += 1
            continue
        if byte in (0x0A, 0x0D):
            line_separator = True
            if byte == 0x0D and i + 1 < end and source[i + 1] == 0x0A:
                i += 2
            else:
                i += 1
            continue
        if byte == ord("#"):
            i += 1
            while i < end and source[i] not in (0x0A, 0x0D):
                i += 1
            continue
        if byte in (ord("\""), ord("'")):
            literal_end = _skip_quoted(source, i, end)
            tokens.append((b"<literal>", i, literal_end))
            i = literal_end
            continue
        if byte == ord("%"):
            literal_end = _skip_percent_literal(source, i, end)
            if literal_end is not None:
                tokens.append((b"<literal>", i, literal_end))
                i = literal_end
                continue
        if byte in _IDENTIFIER_START or byte >= 0x80:
            token_start = i
            i += 1
            while i < end and (
                source[i] in _IDENTIFIER_CONTINUE or source[i] >= 0x80
            ):
                i += 1
            tokens.append((source[token_start:i], token_start, i))
            continue
        tokens.append((source[i : i + 1], i, i + 1))
        i += 1
    return _GapScan(tuple(tokens), line_separator, horizontal_space)


def _skip_quoted(source: bytes, start: int, limit: int) -> int:
    quote = source[start]
    triple = quote == ord('"') and source[start : start + 3] == b'"""'
    opener = 3 if triple else 1
    i = start + opener
    while i < limit:
        if source[i] == ord("\\"):
            i = min(limit, i + 2)
            continue
        if triple and source[i : i + 3] == b'"""':
            return i + 3
        if not triple and source[i] == quote:
            return i + 1
        i += 1
    return limit


def _skip_percent_literal(source: bytes, start: int, limit: int) -> int | None:
    i = start + 1
    if i < limit and source[i] in b"qQwWiIxr":
        i += 1
    if i >= limit or source[i] in _IDENTIFIER_CONTINUE or source[i] in _HORIZONTAL_SPACE:
        return None
    opener = source[i]
    pairs = {ord("("): ord(")"), ord("["): ord("]"), ord("{"): ord("}"), ord("<"): ord(">")}
    closer = pairs.get(opener, opener)
    nested = opener in pairs
    depth = 1
    i += 1
    while i < limit:
        if source[i] == ord("\\"):
            i = min(limit, i + 2)
            continue
        if nested and source[i] == opener:
            depth += 1
        elif source[i] == closer:
            depth -= 1
            if depth == 0:
                return i + 1
        i += 1
    return limit


def _keyword_at(source: bytes, start: int, keyword: bytes) -> bool:
    end = start + len(keyword)
    return (
        start >= 0
        and end <= len(source)
        and source[start:end] == keyword
        and _word_boundary(source, start, end)
    )


def _word_boundary(source: bytes, start: int, end: int) -> bool:
    def continues(byte: int) -> bool:
        return byte in _IDENTIFIER_CONTINUE or byte >= 0x80

    return (start == 0 or not continues(source[start - 1])) and (
        end == len(source) or not continues(source[end])
    )


def _require_node(
    node: dict[str, Any], kind: str, keys: frozenset[str], label: str
) -> None:
    if type(node) is not dict or set(node) != keys or node.get("kind") != kind:
        raise FunctionControlFlowProjectionError(f"{label} has an unsupported candidate shape")
    if type(node.get("children")) is not list:
        raise FunctionControlFlowProjectionError(f"{label} children must be an array")


def _children(node: dict[str, Any], label: str) -> list[dict[str, Any]]:
    children = node.get("children")
    if type(children) is not list or any(type(child) is not dict for child in children):
        raise FunctionControlFlowProjectionError(f"{label} children must be objects")
    return children


def _span(node: dict[str, Any], label: str, source_length: int) -> tuple[int, int]:
    raw = node.get("span")
    if (
        type(raw) is not list
        or len(raw) != 2
        or type(raw[0]) is not int
        or type(raw[1]) is not int
        or raw[0] < 0
        or raw[1] <= raw[0]
        or raw[1] > source_length
    ):
        raise FunctionControlFlowProjectionError(f"{label} has an invalid source span")
    return raw[0], raw[1]


def _require_contained(
    parent: tuple[int, int], child: tuple[int, int], message: str
) -> None:
    if child[0] < parent[0] or child[1] > parent[1]:
        raise FunctionControlFlowProjectionError(message)


def _require_ordered(spans: list[tuple[int, int]], label: str) -> None:
    previous_end: int | None = None
    for span in spans:
        if previous_end is not None and span[0] < previous_end:
            raise FunctionControlFlowProjectionError(f"{label} overlap or are unordered")
        previous_end = span[1]


def _walk(root: dict[str, Any]):
    pending = [root]
    seen: set[int] = set()
    while pending:
        node = pending.pop()
        if id(node) in seen:
            raise FunctionControlFlowProjectionError("candidate tree contains a repeated node")
        seen.add(id(node))
        yield node
        children = node.get("children")
        if type(children) is not list or any(type(child) is not dict for child in children):
            raise FunctionControlFlowProjectionError("candidate tree has invalid children")
        pending.extend(reversed(children))
