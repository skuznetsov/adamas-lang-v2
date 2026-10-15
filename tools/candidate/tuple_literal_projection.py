"""Source-owned validation for the explicitly selected TupleLiteral route.

The standalone source-span selector and the V5 candidate wire share this
layout checker. Tokenization is performed once per source index and the
existing assignment-RHS lexer supplies bounded comment and quote masking.
Unsupported command, heredoc, macro, single-slash, and percent forms fail
closed at the same narrow frontier as the production scanner.
"""
from __future__ import annotations

from bisect import bisect_left
from pathlib import Path
import importlib.util
import sys
from typing import Any


SELECTOR = "tuple-full-ast-v1"
TUPLE_KIND = "TupleLiteral"
PIN_TUPLE_KIND = "Crystal::TupleLiteral"
# Keep this source-owned boundary aligned with TupleLiteralValidator's
# expression-kind admission. Parent ownership and native lowering remain the
# parser/lowerer boundaries; this list only rejects malformed candidate edges.
TUPLE_ELEMENT_KINDS = frozenset({
    "Expressions",
    "ExpressionsParen",
    "NumberLiteral",
    "Var",
    "Call",
    "ClassVariable",
    "BoolLiteral",
    "NilLiteral",
    "NilPredicate",
    "NilableCast",
    "CharLiteral",
    "StringLiteral",
    "Path",
    "InstanceVariable",
    "ReadInstanceVar",
    "Or",
    "And",
    "Ternary",
    "Not",
    "HashLiteral",
    "ArrayLiteral",
    "TupleLiteral",
    "IsAPredicate",
    "RangeLiteral",
    "ShorthandBlock",
    "ImplicitBlockReceiver",
    "ProcLiteral",
    "ProcLiteralArrow",
    "OpAssign",
})


class TupleLiteralProjectionError(ValueError):
    """A tuple candidate or Pin node is not source-owned by the exact selector."""


def validate_selector(
    selector: str | None,
    *,
    profile: str,
    def_field_schema: str,
    ast_field_schema: str,
    property_schema: str | None = None,
    nominal_constant_schema: str | None = None,
    other_selectors: dict[str, Any] | None = None,
) -> bool:
    """Admit TupleLiteral only on one of its two measured exact routes."""
    if selector is None:
        return False
    if selector != SELECTOR:
        raise TupleLiteralProjectionError(f"unknown TupleLiteral projection selector: {selector}")
    unrelated = sorted(
        name for name, value in (other_selectors or {}).items()
        if value is not None
    )
    if unrelated:
        raise TupleLiteralProjectionError(
            "tuple-full-ast-v1 does not compose with other owner selectors: "
            + ", ".join(unrelated)
        )
    base_route = (
        def_field_schema == "call-block-full-ast-v1"
        and ast_field_schema == "generic-types-v2"
    )
    source_span_route = (
        profile == "source-span"
        and property_schema is None
        and nominal_constant_schema is None
    )
    nominal_constant_route = (
        profile == "nominal-constant-full-ast-v1"
        and property_schema == "property-nominal-v1"
        and nominal_constant_schema == "nominal-constant-v1"
    )
    if not base_route or not (source_span_route or nominal_constant_route):
        raise TupleLiteralProjectionError(
            "tuple-full-ast-v1 requires either the standalone source-span route or "
            "the exact nominal-constant composition, both with call-block-full-ast-v1 "
            "Def and generic-types-v2 AST schemas"
        )
    return True


def _load_assignment_lexer() -> Any:
    name = "_adamas_tuple_projection_assignment_lexer"
    existing = sys.modules.get(name)
    if existing is not None:
        return existing
    path = Path(__file__).with_name("source_closure_candidate_tree") / "assignment_rhs_if_validation.py"
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise TupleLiteralProjectionError("the fixed source token index cannot be loaded")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(name, None)
        raise
    return module


def _utf8_boundary(source: bytes, offset: int) -> bool:
    return (
        type(offset) is int
        and 0 <= offset <= len(source)
        and (offset == 0 or offset == len(source) or source[offset] & 0xC0 != 0x80)
    )


def _pin_span(source: bytes, node: Any, label: str) -> tuple[int, int]:
    if type(node) is not dict:
        raise TupleLiteralProjectionError(f"{label} is not a Pin AST node")
    location = node.get("location")
    end_location = node.get("end_location")
    if (
        type(location) is not dict
        or type(end_location) is not dict
        or type(location.get("byte_offset")) is not int
        or type(end_location.get("byte_offset")) is not int
    ):
        raise TupleLiteralProjectionError(f"{label} has no authored Pin source span")
    start = location["byte_offset"]
    last = end_location["byte_offset"]
    if not 0 <= start <= last < len(source):
        raise TupleLiteralProjectionError(f"{label} Pin source span is outside the source")
    first = source[last]
    width = 1 if first < 0x80 else 2 if first < 0xE0 else 3 if first < 0xF0 else 4
    end = last + width
    if not _utf8_boundary(source, start) or not _utf8_boundary(source, end):
        raise TupleLiteralProjectionError(f"{label} Pin source span splits a UTF-8 scalar")
    return start, end


class TupleLiteralSourceIndex:
    """One bounded opaque-literal-masked token index for all tuples in a source."""

    def __init__(self, source: bytes):
        if type(source) is not bytes:
            raise TupleLiteralProjectionError("tuple source indexing requires exact bytes")
        lexer = _load_assignment_lexer()
        try:
            self.tokens = lexer._lex(source)
        except Exception as error:
            raise TupleLiteralProjectionError(f"tuple source tokenization failed: {error}") from error
        self.source = source
        self.starts = [token.start for token in self.tokens]
        self._reject_unsupported_source_tokens()
        self._macro_covered_prefix = self._index_macro_ranges()

    def _reject_unsupported_source_tokens(self) -> None:
        """Reject scanner-unsupported forms hidden or exposed by the index lexer."""
        for index, token in enumerate(self.tokens):
            if token.text == b"`":
                raise TupleLiteralProjectionError(
                    "TupleLiteral source ownership does not admit command literals"
                )
            if token.text == b"/" or token.text == b"%":
                raise TupleLiteralProjectionError(
                    "TupleLiteral source ownership does not admit single-slash or percent forms"
                )
            if token.text == b"<literal>" and self.source[token.start:token.end].startswith((b"/", b"%")):
                raise TupleLiteralProjectionError(
                    "TupleLiteral source ownership does not admit single-slash or percent literals"
                )
            if token.text != b"<<" or index + 2 >= len(self.tokens):
                continue
            marker = self.tokens[index + 1]
            delimiter = self.tokens[index + 2]
            if (
                marker.text in {b"-", b"~"}
                and marker.end == delimiter.start
                and self.source[token.start:marker.end] == b"<<" + marker.text
                and delimiter.text
                and (delimiter.text[0:1].isalpha() or delimiter.text.startswith(b"_"))
                and marker.start == token.end
            ):
                raise TupleLiteralProjectionError(
                    "TupleLiteral source ownership does not admit heredoc literals"
                )

    def _index_macro_ranges(self) -> list[int]:
        """Build a byte prefix marking contiguous Crystal ``{{...}}`` macros."""
        stack: list[int] = []
        matching: dict[int, int] = {}
        macro_ranges: list[tuple[int, int]] = []
        for index, token in enumerate(self.tokens):
            if token.text == b"{":
                stack.append(index)
            elif token.text == b"}":
                if stack:
                    opening = stack.pop()
                    matching[opening] = index
        for opening in range(len(self.tokens) - 1):
            first = self.tokens[opening]
            second = self.tokens[opening + 1]
            if (
                first.text != b"{"
                or second.text != b"{"
                or first.end != second.start
            ):
                continue
            inner_close = matching.get(opening + 1)
            outer_close = matching.get(opening)
            if (
                inner_close is not None
                and outer_close is not None
                and inner_close + 1 == outer_close
                and self.tokens[inner_close].text == b"}"
                and self.tokens[outer_close].text == b"}"
                and self.tokens[inner_close].end == self.tokens[outer_close].start
            ):
                macro_ranges.append((first.start, self.tokens[outer_close].end))
            else:
                # An unmatched or malformed macro opener makes the remainder
                # opaque to source ownership. In particular, a tuple span
                # must not borrow braces from an unterminated macro body.
                macro_ranges.append((first.start, len(self.source)))

        # Prefix sum over a difference array makes each later span-membership
        # check O(1), even when a source contains many nested macro ranges.
        difference = [0] * (len(self.source) + 1)
        for start, end in macro_ranges:
            difference[start] += 1
            difference[end] -= 1
        covered_prefix = [0] * (len(self.source) + 1)
        active = 0
        for offset in range(len(self.source)):
            active += difference[offset]
            covered_prefix[offset + 1] = covered_prefix[offset] + (1 if active else 0)
        return covered_prefix

    def _tokens(self, start: int, end: int) -> list[Any]:
        if (
            type(start) is not int
            or type(end) is not int
            or not 0 <= start < end <= len(self.source)
            or not _utf8_boundary(self.source, start)
            or not _utf8_boundary(self.source, end)
        ):
            raise TupleLiteralProjectionError("tuple source span is empty, out of bounds, or not UTF-8 aligned")
        first = bisect_left(self.starts, start)
        after = bisect_left(self.starts, end)
        if first > 0 and self.tokens[first - 1].end > start:
            raise TupleLiteralProjectionError("tuple source span begins inside an opaque lexical token")
        selected = self.tokens[first:after]
        if any(token.start < start or token.end > end for token in selected):
            raise TupleLiteralProjectionError("tuple source span cuts through a lexical token")
        return selected

    def validate_layout(
        self,
        parent_span: tuple[int, int],
        child_spans: list[tuple[int, int]],
    ) -> None:
        start, end = parent_span
        if not isinstance(child_spans, list) or not child_spans:
            raise TupleLiteralProjectionError("TupleLiteral requires at least one ordered element")
        tokens = self._tokens(start, end)
        if self._macro_covered_prefix[end] != self._macro_covered_prefix[start]:
            raise TupleLiteralProjectionError("TupleLiteral source span overlaps a contiguous macro expression")
        if (
            len(tokens) < 3
            or tokens[0].text != b"{"
            or (tokens[0].start, tokens[0].end) != (start, start + 1)
            or tokens[-1].text != b"}"
            or (tokens[-1].start, tokens[-1].end) != (end - 1, end)
        ):
            raise TupleLiteralProjectionError("TupleLiteral span must own its authored opening and closing braces")
        open_token = tokens[0]
        close_token = tokens[-1]
        cursor = 1
        previous_end = open_token.end
        for index, span in enumerate(child_spans):
            if (
                not isinstance(span, tuple)
                or len(span) != 2
                or type(span[0]) is not int
                or type(span[1]) is not int
            ):
                raise TupleLiteralProjectionError(f"TupleLiteral element {index} has no exact source span")
            child_start, child_end = span
            if (
                not open_token.end <= child_start < child_end <= close_token.start
                or child_start < previous_end
                or not _utf8_boundary(self.source, child_start)
                or not _utf8_boundary(self.source, child_end)
            ):
                raise TupleLiteralProjectionError("TupleLiteral elements must be nonempty, ordered, and inside its braces")

            gap_tokens: list[Any] = []
            while cursor < len(tokens) - 1 and tokens[cursor].end <= child_start:
                gap_tokens.append(tokens[cursor])
                cursor += 1
            expected_gap = [] if index == 0 else [b","]
            if [token.text for token in gap_tokens] != expected_gap:
                raise TupleLiteralProjectionError("TupleLiteral elements require exactly one authored comma separator")
            if index > 0 and (
                b"\n" in self.source[previous_end:gap_tokens[0].start]
                or b"\r" in self.source[previous_end:gap_tokens[0].start]
            ):
                raise TupleLiteralProjectionError("TupleLiteral comma separators cannot be preceded by a line break")

            child_tokens = self._tokens(child_start, child_end)
            if not child_tokens or child_tokens[0].start != child_start or child_tokens[-1].end != child_end:
                raise TupleLiteralProjectionError(f"TupleLiteral element {index} span does not cover its expression tokens")
            for token in child_tokens:
                raw_token = self.source[token.start:token.end]
                if token.text == b"<literal>" and raw_token.startswith(b'"'):
                    if (
                        len(raw_token) < 2
                        or not raw_token.endswith(b'"')
                        or b"\\" in raw_token
                        or b"#{" in raw_token
                    ):
                        raise TupleLiteralProjectionError(
                            "TupleLiteral cannot use escaped or interpolated string scanner forms"
                        )
            while cursor < len(tokens) - 1 and tokens[cursor].end <= child_end:
                if tokens[cursor].start < child_start or tokens[cursor].end > child_end:
                    raise TupleLiteralProjectionError("TupleLiteral child and parent token boundaries disagree")
                cursor += 1
            previous_end = child_end

        trailing_tokens: list[Any] = []
        while cursor < len(tokens) - 1:
            trailing_tokens.append(tokens[cursor])
            cursor += 1
        if [token.text for token in trailing_tokens] not in ([], [b","]):
            raise TupleLiteralProjectionError("TupleLiteral permits only an optional trailing comma before its closing brace")
        if trailing_tokens and (
            b"\n" in self.source[previous_end:trailing_tokens[0].start]
            or b"\r" in self.source[previous_end:trailing_tokens[0].start]
        ):
            raise TupleLiteralProjectionError("TupleLiteral trailing comma cannot be preceded by a line break")


def _validate_raw_tuple_metadata(raw: Any) -> tuple[int, int]:
    if type(raw) is not dict or raw.get("kind") != TUPLE_KIND:
        raise TupleLiteralProjectionError("candidate node is not a TupleLiteral")
    if set(raw) != {
        "ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children",
    }:
        raise TupleLiteralProjectionError("TupleLiteral must not carry unrelated syntax metadata")
    if (
        type(raw.get("ref")) is not int
        or raw.get("path_is_absolute") is not False
        or raw.get("is_struct") is not False
        or raw.get("is_abstract") is not False
    ):
        raise TupleLiteralProjectionError("TupleLiteral must not carry unrelated syntax metadata")
    span = raw.get("span")
    if (
        not isinstance(span, list)
        or len(span) != 2
        or any(type(part) is not int for part in span)
    ):
        raise TupleLiteralProjectionError("TupleLiteral has no exact candidate source span")
    return span[0], span[1]


def validate_candidate_tuple(
    source_index: TupleLiteralSourceIndex,
    raw: Any,
    children: list[dict[str, Any]],
    child_spans: list[tuple[int, int]],
) -> None:
    span = _validate_raw_tuple_metadata(raw)
    if raw.get("children") is not children or len(children) != len(child_spans):
        raise TupleLiteralProjectionError("TupleLiteral child count differs from its ordered source elements")
    source_index.validate_layout(span, child_spans)


def validate_wire_tuple_literals(
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    spans: list[tuple[int, int]],
    source: bytes,
) -> None:
    source_index = TupleLiteralSourceIndex(source)
    for index, node in enumerate(nodes):
        if node.get("kind") != TUPLE_KIND:
            continue
        children = child_slots[index]
        if (
            not children
            or node.get("name") is not None
            or node.get("value") is not None
            or node.get("call_form") is not None
            or node.get("name_span") is not None
            or node.get("path_is_absolute") is not False
            or node.get("is_struct") is not False
            or node.get("is_abstract") is not False
            or node.get("visibility") is not None
            or node.get("end_span") is not None
            or node.get("integer_literal") is not None
            or node.get("header_span") is not None
            or node.get("block_parameters") != []
        ):
            raise TupleLiteralProjectionError("TupleLiteral wire node has invalid metadata or no elements")
        for child_index, child_slot in enumerate(children):
            if (
                type(child_slot) is not int
                or not 0 <= child_slot < len(nodes)
                or nodes[child_slot].get("kind") not in TUPLE_ELEMENT_KINDS
            ):
                raise TupleLiteralProjectionError(
                    f"TupleLiteral element {child_index} is not an admitted expression kind"
                )
        source_index.validate_layout(spans[index], [spans[child] for child in children])


def validate_pin_tuple_literal(
    node: Any,
    source_index: TupleLiteralSourceIndex,
) -> None:
    if type(node) is not dict or node.get("kind") != PIN_TUPLE_KIND:
        raise TupleLiteralProjectionError("Pin node is not Crystal::TupleLiteral")
    fields = node.get("fields")
    children = node.get("children")
    if (
        type(fields) is not dict
        or set(fields) != {"elements_count"}
        or type(fields.get("elements_count")) is not int
        or type(children) is not list
        or not children
        or fields["elements_count"] != len(children)
    ):
        raise TupleLiteralProjectionError(
            "Crystal::TupleLiteral requires only elements_count matching a nonempty ordered child list"
        )
    expected_edges = [f"elements[{index}]" for index in range(len(children))]
    child_spans: list[tuple[int, int]] = []
    for index, child in enumerate(children):
        if (
            type(child) is not dict
            or set(child) != {"edge", "node"}
            or child.get("edge") != expected_edges[index]
            or type(child.get("node")) is not dict
        ):
            raise TupleLiteralProjectionError("Crystal::TupleLiteral child edges must be contiguous and source ordered")
        child_spans.append(_pin_span(source_index.source, child["node"], f"TupleLiteral child {index}"))
    parent_span = _pin_span(source_index.source, node, "Crystal::TupleLiteral")
    source_index.validate_layout(parent_span, child_spans)
