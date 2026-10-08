"""Source-owned rules for narrow expression wrappers and leaf expressions."""

from __future__ import annotations

import re
from typing import Any


_DECIMAL_I32 = re.compile(rb"(?:0|[1-9][0-9]{0,8})\Z")
_INSTANCE_NAME = re.compile(rb"@[A-Za-z_][A-Za-z0-9_]*\Z")


def _fail(api: Any, ref: Any, code: str, field: str, reason: str) -> None:
    api.unsupported(ref, code, field, reason)


def _source_range(api: Any, ref: Any, field: str, value: Any, *, allow_empty: bool = False) -> tuple[int, int]:
    if type(value) is not dict or set(value) != {"revision_ref", "start_byte", "end_byte"}:
        _fail(api, ref, "MalformedSourceRange", field, "source range must contain only revision_ref, start_byte, and end_byte")
    start, end = value["start_byte"], value["end_byte"]
    if (
        value["revision_ref"] != "r0"
        or type(start) is not int
        or type(end) is not int
        or not 0 <= start <= end <= len(api.source)
        or (start == end and not allow_empty)
    ):
        _fail(api, ref, "MalformedSourceRange", field, "source range must be a row-local bound byte range")
    return start, end


def _trivia(value: bytes) -> bool:
    return all(byte in (0x20, 0x0A) for byte in value)


def _map_number_literal(api: Any, ref: Any) -> Any:
    node = api.node(ref)
    api.neutral(ref, except_fields=("value", "integer_literal"))
    if api.children(ref):
        _fail(api, ref, "MalformedNumberLiteral", "children", "number literal cannot own syntax children")

    value = node["value"]
    literal = node["integer_literal"]
    if type(value) is not str or type(literal) is not dict or set(literal) != {"kind", "raw_spelling", "value"}:
        _fail(api, ref, "MalformedNumberLiteral", "integer_literal", "only an explicit integer-literal payload is admitted")
    numeric = literal["value"]
    if (
        literal["kind"] != "Decimal"
        or type(literal["raw_spelling"]) is not str
        or type(numeric) is not dict
        or set(numeric) != {"type", "decimal"}
        or numeric["type"] != "Int64"
        or type(numeric["decimal"]) is not str
    ):
        _fail(api, ref, "UnsupportedNumberLiteral", "integer_literal", "only an unsuffixed decimal integer payload is admitted")

    start, end = api.span(ref)
    spelling = api.ascii_bytes(literal["raw_spelling"], ref, "integer_literal.raw_spelling")
    if (
        not _DECIMAL_I32.fullmatch(spelling)
        or value != literal["raw_spelling"]
        or numeric["decimal"] != value
        or end - start != len(spelling)
        or api.source[start:end] != spelling
    ):
        _fail(api, ref, "UnsupportedNumberLiteral", "span", "literal must be one plain decimal token whose source and semantic spellings agree")

    return api.object(ref, "NumberLiteral", {
        **api.base_values(ref, location_start=start, end_location=api.location(end - 1)),
        "value": value,
        "kind": api.enum(ref, "Crystal::NumberKind", "NumberKind", "I32"),
    })


def _map_read_instance_var(api: Any, ref: Any) -> Any:
    node = api.node(ref)
    api.neutral(ref, except_fields=("name", "name_span"))
    children = api.children(ref)
    if len(children) != 1:
        _fail(api, ref, "MalformedReadInstanceVar", "children", "ReadInstanceVar must own exactly one receiver expression")
    name = node["name"]
    if type(name) is not str:
        _fail(api, ref, "MalformedReadInstanceVar", "name", "instance-variable name must be text")
    spelling = api.ascii_bytes(name, ref, "name")
    if not _INSTANCE_NAME.fullmatch(spelling):
        _fail(api, ref, "UnsupportedReadInstanceVar", "name", "only a simple ASCII instance-variable name is admitted")
    name_start, name_end = _source_range(api, ref, "name_span", node["name_span"])
    start, end = api.span(ref)
    obj_start, obj_end = api.span(children[0])
    if (
        api.source[name_start:name_end] != spelling
        or start != obj_start
        or end != name_end
        or obj_end >= name_start
        or api.source[obj_end:name_start] != b"."
    ):
        _fail(api, ref, "ReadInstanceVarSourceMismatch", "span", "receiver, dot, and instance-variable name must form one exact source corridor")

    return api.object(ref, "ReadInstanceVar", {
        **api.base_values(ref, location_start=start, end_location=api.location(name_end - 1)),
        "obj": api.map_node(children[0]),
        "name": name,
    })


def _map_expressions_paren(api: Any, ref: Any) -> Any:
    api.neutral(ref)
    children = api.children(ref)
    if len(children) != 1:
        _fail(api, ref, "UnsupportedExpressionsParen", "children", "only a parenthesized expression with one retained child is admitted")
    start, end = api.span(ref)
    child_start, child_end = api.span(children[0])
    if (
        end - start < 2
        or api.source[start:start + 1] != b"("
        or api.source[end - 1:end] != b")"
        or child_start < start + 1
        or child_end > end - 1
        or not _trivia(api.source[start + 1:child_start])
        or not _trivia(api.source[child_end:end - 1])
    ):
        _fail(api, ref, "ExpressionsParenSourceMismatch", "span", "parenthesized expression must retain one child between its exact delimiter tokens")

    child = api.map_node(children[0])
    return api.object(ref, "Expressions", {
        **api.base_values(ref, location_start=start, location_end=end - 1),
        "expressions": api.sequence("Array(ASTNode)", [child]),
        "keyword": api.enum(ref, "Crystal::Expressions::Keyword", "Keyword", "Paren"),
    })


def map_node(ctx: Any, ref: Any, api: Any) -> Any:
    del ctx
    kind = api.node(ref)["kind"]
    if kind == "NumberLiteral":
        return _map_number_literal(api, ref)
    if kind == "ReadInstanceVar":
        return _map_read_instance_var(api, ref)
    if kind == "ExpressionsParen":
        return _map_expressions_paren(api, ref)
    _fail(api, ref, "ConstructorMappingNotImplemented", "kind", f"no expression-family mapping is admitted for {kind!r}")
