"""Narrow full-AST projection for nominal Property declarations.

This adapter recognizes only a source-owned Property call in the direct
NominalBody slot selected by the caller.  It does not grant Property syntax to
ordinary expressions, method bodies, or arbitrary VisibilityModifier payloads.
"""

from __future__ import annotations

from typing import Any, Callable


class ProjectionError(ValueError):
    """A candidate Property tree is outside the explicit Property schema."""


PROPERTY_SCHEMA = "property-nominal-v1"
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"

_NODE_FIELDS = frozenset({
    "ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children",
})
_CALL_FIELDS = _NODE_FIELDS | {"name", "name_span", "call_form"}
_PROPERTY_CALL_FIELDS = _CALL_FIELDS
_TYPE_DECLARATION_FIELDS = _NODE_FIELDS
_VISIBILITY_FIELDS = _NODE_FIELDS | {"visibility"}
_PROPERTY_INITIALIZER_KINDS = frozenset({
    "Expressions", "ExpressionsParen", "NumberLiteral", "Var", "Call", "BoolLiteral", "NilLiteral",
    "StringLiteral", "Path", "ClassVariable", "InstanceVariable", "ReadInstanceVar", "NilPredicate",
    "NilableCast", "Or", "And",
})


def _fail(message: str) -> None:
    raise ProjectionError(message)


def _kind(projector: Any, raw: dict[str, Any]) -> str:
    return projector._child_kind(raw)


def _span(projector: Any, raw: dict[str, Any], field: str = "span") -> tuple[int, int]:
    start, end = projector._span(raw, field)
    if start < 0 or end < start or end > len(projector.source):
        _fail(f"{raw.get('kind')} has an out-of-source {field}")
    return start, end


def _children(projector: Any, raw: dict[str, Any]) -> list[dict[str, Any]]:
    return projector._children(raw)


def _strict_node_shape(raw: dict[str, Any], fields: frozenset[str], label: str) -> None:
    if set(raw) != fields:
        _fail(f"{label} carries unrelated or missing candidate fields")
    if any(raw.get(flag) is not False for flag in ("path_is_absolute", "is_struct", "is_abstract")):
        _fail(f"{label} carries unrelated declaration flags")


def _identifier_byte(byte: int) -> bool:
    return (
        byte >= 0x80 or byte == 0x5F or byte in (0x21, 0x3F) or
        0x30 <= byte <= 0x39 or 0x41 <= byte <= 0x5A or 0x61 <= byte <= 0x7A
    )


def _keyword(projector: Any, span: tuple[int, int], word: bytes, label: str) -> None:
    start, end = span
    source = projector.source
    if (
        end - start != len(word) or source[start:end] != word or
        (start > 0 and _identifier_byte(source[start - 1])) or
        (end < len(source) and _identifier_byte(source[end]))
    ):
        _fail(f"{label} must own its exact source token")


def _horizontal_gap(projector: Any, start: int, end: int, label: str, *, require_nonempty: bool = False) -> None:
    if start > end:
        _fail(f"{label} has reversed source boundaries")
    gap = projector.source[start:end]
    if require_nonempty and not gap:
        _fail(f"{label} requires horizontal separation")
    if any(byte not in (0x20, 0x09) for byte in gap):
        _fail(f"{label} must contain only horizontal whitespace")


def _trivia_gap(projector: Any, start: int, end: int, label: str) -> None:
    if start > end or projector._skip_syntax_trivia(start, end) != end:
        _fail(f"{label} must contain only admitted syntax trivia")


def _line_prefix(projector: Any, start: int, label: str) -> None:
    line_start = projector.source.rfind(b"\n", 0, start) + 1
    _horizontal_gap(projector, line_start, start, label)


def _identifier_span(projector: Any, raw: dict[str, Any]) -> tuple[int, int]:
    """Require the candidate node span to own the complete authored identifier."""
    kind = _kind(projector, raw)
    start, end = _span(projector, raw)
    if kind == "Call":
        if (set(raw) != _CALL_FIELDS or not isinstance(raw.get("name"), str) or
                raw.get("call_form") != "Implicit" or _children(projector, raw)):
            _fail("bare Call argument requires a string name")
        token = _span(projector, raw, "name_span")
        _keyword(projector, token, raw["name"].encode("utf-8"), "bare Call argument")
        if (start, end) != token:
            _fail("bare Call argument span must own its exact name token")
        return token
    if kind == "Var":
        name = raw.get("name")
        if (set(raw) != _NODE_FIELDS | {"name"} or not isinstance(name, str) or not name or _children(projector, raw)):
            _fail("Var argument requires a nonempty name")
        encoded = name.encode("utf-8")
        if end - start != len(encoded) or projector.source[start:end] != encoded:
            _fail("Var span must own its exact source name")
        token = (start, end)
        _keyword(projector, token, encoded, "Var argument")
        return token
    _fail("Property target must be a Var or a bare Call name")


def _property_argument_span(projector: Any, raw: dict[str, Any]) -> tuple[int, int]:
    """Return the lexical extent used to validate separators between arguments."""
    kind = _kind(projector, raw)
    span = _span(projector, raw)
    if kind in {"Var", "Call"}:
        token = _identifier_span(projector, raw)
        if span != token:
            _fail("bare Property argument does not own its name token")
        return token
    if kind in {"Assign", "TypeDeclaration"}:
        if span[0] >= span[1]:
            _fail(f"{kind} Property argument requires a nonempty source span")
        return span
    _fail(f"{kind} is outside the admitted Property argument forms")


def _property_call_layout(
    projector: Any,
    raw: dict[str, Any],
    *,
    visibility: tuple[int, bytes] | None,
) -> list[dict[str, Any]]:
    if _kind(projector, raw) != "Call":
        _fail("Property owner must be a Call")
    _strict_node_shape(raw, _PROPERTY_CALL_FIELDS, "NominalProperty Call")
    if raw.get("name") != "property" or raw.get("call_form") != "NominalProperty":
        _fail("Property owner requires the exact NominalProperty Call form")

    call_span = _span(projector, raw)
    name_span = _span(projector, raw, "name_span")
    _keyword(projector, name_span, b"property", "NominalProperty name")
    if call_span[0] != name_span[0] or call_span[1] < name_span[1]:
        _fail("NominalProperty span must start at its property keyword")
    children = _children(projector, raw)

    if visibility is None:
        _line_prefix(projector, name_span[0], "NominalProperty statement indentation")
    else:
        visibility_start, spelling = visibility
        _line_prefix(projector, visibility_start, "visibility wrapper indentation")
        _horizontal_gap(
            projector, visibility_start + len(spelling), name_span[0],
            "visibility modifier and Property", require_nonempty=True,
        )

    if not children:
        if call_span != name_span:
            _fail("empty NominalProperty must span only its exact property keyword")
        return children

    argument_spans = [_property_argument_span(projector, child) for child in children]
    if any(start >= end for start, end in argument_spans):
        _fail("NominalProperty arguments must have nonempty lexical source extents")
    if argument_spans[0][0] < name_span[1] or argument_spans[-1][1] > len(projector.source):
        _fail("NominalProperty argument is outside its source")
    _horizontal_gap(
        projector, name_span[1], argument_spans[0][0],
        "Property keyword and first argument", require_nonempty=True,
    )

    for index, (previous, following) in enumerate(zip(argument_spans, argument_spans[1:])):
        cursor = projector._skip_syntax_trivia(previous[1], following[0])
        if cursor is None or cursor >= following[0] or projector.source[cursor:cursor + 1] != b",":
            _fail("NominalProperty arguments must be separated by one source-owned comma")
        if projector._skip_syntax_trivia(cursor + 1, following[0]) != following[0]:
            _fail("NominalProperty comma must be followed only by admitted syntax trivia")
        if index + 1 < len(argument_spans) - 1 and following[0] < previous[1]:
            _fail("NominalProperty argument source extents overlap")

    last_node_end = _span(projector, children[-1])[1]
    if call_span[1] != last_node_end:
        _fail("NominalProperty Call must end at its final argument node")
    if projector.source[argument_spans[-1][1]:argument_spans[-1][1] + 1] == b",":
        _fail("NominalProperty trailing comma is outside the measured call form")
    return children


def _type_declaration_layout(projector: Any, raw: dict[str, Any]) -> tuple[list[dict[str, Any]], bool]:
    if _kind(projector, raw) != "TypeDeclaration":
        _fail("typed Property argument must be a TypeDeclaration")
    _strict_node_shape(raw, _TYPE_DECLARATION_FIELDS, "Property TypeDeclaration")
    children = _children(projector, raw)
    if len(children) not in {2, 3} or _kind(projector, children[0]) != "Var":
        _fail("Property TypeDeclaration requires Var, a declared type, and an optional initializer")
    if _kind(projector, children[1]) not in {"Path", "NilableType", "GenericType"}:
        _fail("Property TypeDeclaration declared type is outside the admitted type grammar")
    if len(children) == 3 and _kind(projector, children[2]) not in _PROPERTY_INITIALIZER_KINDS:
        _fail("Property initializer is outside the admitted expression kinds")

    declaration_span = _span(projector, raw)
    target_span = _identifier_span(projector, children[0])
    type_span = _span(projector, children[1])
    if declaration_span[0] != target_span[0] or target_span[1] > type_span[0]:
        _fail("Property TypeDeclaration must begin at its Var and order its declared type")
    colon = _skip_horizontal(projector.source, target_span[1])
    if projector.source[colon:colon + 1] != b":" or colon >= type_span[0]:
        _fail("Property TypeDeclaration requires a source-owned colon before its type")
    type_gap = colon + 1
    while type_gap < type_span[0] and projector.source[type_gap] in (0x20, 0x09):
        type_gap += 1
    if type_gap != type_span[0]:
        _fail("Property type colon must be followed only by horizontal whitespace")

    has_value = len(children) == 3
    if has_value:
        value_span = _span(projector, children[2])
        if value_span[0] < type_span[1] or declaration_span != (target_span[0], value_span[1]):
            _fail("Property TypeDeclaration initializer must extend its exact declared-type span")
        equals = _skip_horizontal(projector.source, type_span[1])
        if projector.source[equals:equals + 1] != b"=" or projector.source[equals:equals + 2] == b"==":
            _fail("Property TypeDeclaration initializer requires one source-owned equals token")
        value_start = equals + 1
        while value_start < value_span[0] and projector.source[value_start] in (0x20, 0x09):
            value_start += 1
        if value_start != value_span[0]:
            _fail("Property initializer equals must be followed only by horizontal whitespace")
    elif declaration_span != (target_span[0], type_span[1]):
        _fail("Property TypeDeclaration without a value must end at its declared type")
    return children, has_value


def _project_type_declaration(projector: Any, raw: dict[str, Any]):
    children, has_value = _type_declaration_layout(projector, raw)
    projector._claim_ref(raw)
    edges: list[tuple[str, Callable[[], Any]]] = [
        ("var", lambda: projector.emit(children[0], context="expression")),
        ("declared_type", lambda: projector.emit(children[1], context="owner-type")),
    ]
    if has_value:
        edges.append(("value", lambda: projector.emit(children[2], context="expression")))
    return projector._make(
        "Crystal::TypeDeclaration",
        _span(projector, raw),
        {"has_doc": False, "has_value": has_value},
        children=edges,
    )


def project_property(projector: Any, raw: dict[str, Any], context: str):
    """Project one exact direct nominal Property declaration."""
    if (
        projector.property_schema != PROPERTY_SCHEMA
        or projector.def_field_schema != DEF_SCHEMA
        or projector.ast_field_schema != AST_SCHEMA
    ):
        _fail("NominalProperty requires property-nominal-v1 with generic-types-v2 and call-block-full-ast-v1")
    if context == "nominal-owner-property":
        visibility = None
    elif context == "nominal-owner-property-visibility":
        # The VisibilityModifier branch validates its own token and passes the
        # exact modifier start through the private context slot on the projector.
        visibility = getattr(projector, "_property_visibility", None)
        if (not isinstance(visibility, tuple) or len(visibility) != 2 or
                type(visibility[0]) is not int or not isinstance(visibility[1], bytes)):
            _fail("visible Property lacks its exact direct wrapper token")
    else:
        _fail("NominalProperty is only admitted as a direct nominal member")

    children = _property_call_layout(projector, raw, visibility=visibility)
    name = raw["name"]
    if raw.get("visibility") is not None:
        _fail("NominalProperty Call cannot carry receiver or visibility metadata")
    if raw.get("value") is not None or raw.get("integer_literal") is not None or raw.get("end_span") is not None:
        _fail("NominalProperty Call carries unrelated payload")
    if raw.get("path_is_absolute") is not False or raw.get("is_struct") is not False or raw.get("is_abstract") is not False:
        _fail("NominalProperty Call carries unrelated declaration flags")

    return projector._make(
        "Crystal::Call",
        _span(projector, raw),
        {
            "name": name,
            "name_size": 8,
            "has_obj": False,
            "visibility": "Public",
            "global": False,
            "expansion": False,
            "args_in_brackets": False,
            "has_parentheses": False,
            "has_named_args": False,
            "has_block": False,
            "has_block_arg": False,
            "has_doc": False,
        },
        name_span=_span(projector, raw, "name_span"),
        children=[
            (
                f"args[{index}]",
                lambda child=child: _project_type_declaration(projector, child)
                if _kind(projector, child) == "TypeDeclaration"
                else projector.emit(child, context="expression"),
            )
            for index, child in enumerate(children)
        ],
    )


def project_visible_property(projector: Any, raw: dict[str, Any], context: str):
    """Project the exact Private/Protected wrapper around a direct Property."""
    if context != "nominal" or projector.property_schema != PROPERTY_SCHEMA:
        _fail("visible Property wrapper is outside the explicit nominal schema")
    _strict_node_shape(raw, _VISIBILITY_FIELDS, "Property VisibilityModifier")
    if _kind(projector, raw) != "VisibilityModifier":
        _fail("visible Property owner must be a VisibilityModifier")
    visibility = raw.get("visibility")
    spelling = {"Private": b"private", "Protected": b"protected"}.get(visibility)
    if spelling is None:
        _fail("Property visibility must be Private or Protected")
    children = _children(projector, raw)
    if len(children) != 1 or _kind(projector, children[0]) != "Call":
        _fail("Property visibility wrapper must own exactly one Property Call")
    wrapper_span = _span(projector, raw)
    call_span = _span(projector, children[0])
    if wrapper_span[1] != call_span[1] or wrapper_span[0] >= call_span[0]:
        _fail("Property visibility wrapper must end with its direct Call")
    _keyword(projector, (wrapper_span[0], wrapper_span[0] + len(spelling)), spelling, "Property visibility")
    _line_prefix(projector, wrapper_span[0], "Property visibility indentation")
    _horizontal_gap(
        projector,
        wrapper_span[0] + len(spelling),
        call_span[0],
        "Property visibility modifier and Call",
        require_nonempty=True,
    )
    def emit_wrapped_property():
        projector._property_visibility = (wrapper_span[0], spelling)
        try:
            return projector.emit(children[0], context="nominal-owner-property-visibility")
        finally:
            del projector._property_visibility

    return projector._make(
        "Crystal::VisibilityModifier",
        wrapper_span,
        {"modifier": visibility, "has_doc": False},
        children=[("exp", emit_wrapped_property)],
    )


def _skip_horizontal(source: bytes, start: int) -> int:
    cursor = start
    while cursor < len(source) and source[cursor] in (0x20, 0x09):
        cursor += 1
    return cursor
