"""Narrow full-AST projection for direct nominal constant assignments.

The caller selects only Assign nodes from a final ClassDef/ModuleDef
NominalBody. This module validates the source-owned Path/equals/RHS corridor
and the bounded visibility wrappers used by nominal constants.
"""

from __future__ import annotations

from typing import Any


class ProjectionError(ValueError):
    """A candidate constant member is outside the explicit projection schema."""


NOMINAL_CONSTANT_SCHEMA = "nominal-constant-v1"
PROPERTY_SCHEMA = "property-nominal-v1"
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"

_NODE_FIELDS = frozenset({
    "ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children",
})
_PATH_SEGMENT_FIELDS = _NODE_FIELDS | {"name"}
_ASSIGN_FIELDS = _NODE_FIELDS
_VISIBILITY_FIELDS = _NODE_FIELDS | {"visibility"}
_CALL_FIELDS = _NODE_FIELDS | {"name", "name_span", "call_form"}
_LITERAL_FIELDS = _NODE_FIELDS | {"value"}
_NUMBER_FIELDS = _NODE_FIELDS | {"value", "integer_literal"}
_ALLOWED_RHS = frozenset({"StringLiteral", "NumberLiteral", "BoolLiteral", "Path", "Call"})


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


def _strict_node(
    raw: dict[str, Any],
    fields: frozenset[str],
    label: str,
    *,
    allow_absolute_path: bool = False,
) -> None:
    if set(raw) != fields:
        _fail(f"{label} carries unrelated or missing candidate fields")
    path_absolute = raw.get("path_is_absolute")
    if (
        type(path_absolute) is not bool or
        (path_absolute and not allow_absolute_path) or
        any(raw.get(flag) is not False for flag in ("is_struct", "is_abstract"))
    ):
        _fail(f"{label} carries unrelated declaration flags")


def _source_matches(source: bytes, span: tuple[int, int], spelling: str, label: str) -> None:
    start, end = span
    try:
        encoded = spelling.encode("utf-8")
    except UnicodeEncodeError:
        _fail(f"{label} spelling is not valid UTF-8")
    if end - start != len(encoded) or source[start:end] != encoded:
        _fail(f"{label} span does not own its exact source spelling")


def _identifier_byte(byte: int) -> bool:
    return (
        byte >= 0x80 or byte == 0x5F or byte in (0x21, 0x3F) or
        0x30 <= byte <= 0x39 or 0x41 <= byte <= 0x5A or 0x61 <= byte <= 0x7A
    )


def _keyword(source: bytes, span: tuple[int, int], word: bytes, label: str) -> None:
    start, end = span
    if (
        end - start != len(word) or source[start:end] != word or
        (start > 0 and _identifier_byte(source[start - 1])) or
        (end < len(source) and _identifier_byte(source[end]))
    ):
        _fail(f"{label} must own its exact source token")


def _skip_horizontal(source: bytes, start: int) -> int:
    cursor = start
    while cursor < len(source) and source[cursor] in (0x20, 0x09):
        cursor += 1
    return cursor


def _horizontal_gap(source: bytes, start: int, end: int, label: str, *, nonempty: bool = False) -> None:
    if start > end or (nonempty and start == end):
        _fail(f"{label} has invalid source boundaries")
    if any(byte not in (0x20, 0x09) for byte in source[start:end]):
        _fail(f"{label} must contain only horizontal whitespace")


def _line_prefix(source: bytes, start: int, label: str) -> None:
    line_start = source.rfind(b"\n", 0, start) + 1
    _horizontal_gap(source, line_start, start, label)


def _constant_segment_name(name: Any) -> bool:
    if not isinstance(name, str) or not name:
        return False
    first = name[0]
    if not (first.isupper() or first.istitle()):
        return False
    return all(
        character == "_" or character.isalpha() or ord(character) > 0x9F or character.isdigit()
        for character in name[1:]
    )


def _path_layout(projector: Any, raw: dict[str, Any], label: str) -> None:
    _strict_node(raw, _NODE_FIELDS, label, allow_absolute_path=True)
    if _kind(projector, raw) != "Path" or type(raw.get("path_is_absolute")) is not bool:
        _fail(f"{label} must be a Path with an explicit absolute flag")
    source = projector.source
    path_start, path_end = _span(projector, raw)
    segments = _children(projector, raw)
    if path_start >= path_end or not segments:
        _fail(f"{label} must contain at least one nonempty PathSegment")

    absolute = raw["path_is_absolute"]
    cursor = path_start
    if absolute:
        if source[cursor:cursor + 2] != b"::":
            _fail(f"{label} absolute marker must begin at the Path span")
        cursor += 2
        cursor = _skip_horizontal(source, cursor)

    for index, segment in enumerate(segments):
        if _kind(projector, segment) != "PathSegment":
            _fail(f"{label} must contain only ordered PathSegment children")
        _strict_node(segment, _PATH_SEGMENT_FIELDS, f"{label} PathSegment")
        if _children(projector, segment):
            _fail(f"{label} PathSegment cannot contain children")
        name = segment.get("name")
        if not _constant_segment_name(name):
            _fail(f"{label} has an invalid constant segment name")
        segment_start, segment_end = _span(projector, segment)
        if segment_start != cursor or segment_start >= segment_end:
            _fail(f"{label} PathSegment is not adjacent to its source separator")
        _source_matches(source, (segment_start, segment_end), name, f"{label} PathSegment")
        cursor = segment_end
        if index + 1 < len(segments):
            if source[cursor:cursor + 2] != b"::":
                _fail(f"{label} internal :: must begin exactly at the previous segment end")
            cursor = _skip_horizontal(source, cursor + 2)
    if cursor != path_end:
        _fail(f"{label} Path span must end at its final constant segment")


def _rhs_layout(projector: Any, raw: dict[str, Any]) -> None:
    kind = _kind(projector, raw)
    if kind == "TupleLiteral":
        if projector.tuple_literal_schema != "tuple-full-ast-v1":
            _fail("nominal constant TupleLiteral RHS requires tuple-full-ast-v1")
        try:
            tuple_module, source_index = projector._ensure_tuple_source_index()
        except ValueError as error:
            _fail(str(error))
        children = _children(projector, raw)
        if not children:
            _fail("nominal constant TupleLiteral RHS requires at least one element")
        child_kinds = [_kind(projector, child) for child in children]
        if any(child_kind not in _ALLOWED_RHS | {"TupleLiteral"} for child_kind in child_kinds):
            _fail("nominal constant TupleLiteral elements must use the existing RHS allowlist")
        try:
            tuple_module.validate_candidate_tuple(
                source_index,
                raw,
                children,
                [_span(projector, child) for child in children],
            )
        except tuple_module.TupleLiteralProjectionError as error:
            _fail(str(error))
        for child in children:
            _rhs_layout(projector, child)
        return
    if kind not in _ALLOWED_RHS:
        _fail(f"nominal constant RHS kind {kind} is outside the allowlist")
    source = projector.source
    span = _span(projector, raw)
    if span[0] >= span[1]:
        _fail("nominal constant RHS must have a nonempty source span")
    children = _children(projector, raw)
    if kind == "Path":
        _path_layout(projector, raw, "nominal constant RHS Path")
    elif kind == "Call":
        _strict_node(raw, _CALL_FIELDS, "nominal constant RHS Call")
        if raw.get("call_form") != "Implicit" or children:
            _fail("nominal constant Call RHS must be a bare zero-child Implicit Call")
        name = raw.get("name")
        if not isinstance(name, str) or not name:
            _fail("nominal constant Call RHS must retain its name")
        name_span = _span(projector, raw, "name_span")
        if span != name_span:
            _fail("nominal constant Call RHS span must equal its exact name span")
        _source_matches(source, name_span, name, "nominal constant Call RHS")
        _keyword(source, name_span, name.encode("utf-8"), "nominal constant Call RHS")
    elif kind == "StringLiteral":
        _strict_node(raw, _LITERAL_FIELDS, "nominal constant StringLiteral RHS")
        if children or not isinstance(raw.get("value"), str):
            _fail("nominal constant StringLiteral RHS requires a decoded value and no children")
        if source[span[0]:span[0] + 1] != b'"' or source[span[1] - 1:span[1]] != b'"':
            _fail("nominal constant StringLiteral RHS must own its opening and closing quotes")
    elif kind == "BoolLiteral":
        _strict_node(raw, _LITERAL_FIELDS, "nominal constant BoolLiteral RHS")
        value = raw.get("value")
        if children or value not in {"true", "false"} or type(value) is not str:
            _fail("nominal constant BoolLiteral RHS requires one exact true/false token")
        _source_matches(source, span, value, "nominal constant BoolLiteral RHS")
    elif kind == "NumberLiteral":
        _strict_node(raw, _NUMBER_FIELDS, "nominal constant NumberLiteral RHS")
        payload = raw.get("integer_literal")
        if (
            children or not isinstance(raw.get("value"), str) or not isinstance(payload, dict) or
            set(payload) != {"kind", "raw_spelling", "value"} or
            not isinstance(payload.get("kind"), str) or not isinstance(payload.get("raw_spelling"), str) or
            type(payload.get("value")) is not int
        ):
            _fail("nominal constant NumberLiteral RHS requires its exact typed integer payload")


def _validate_assignment(projector: Any, raw: dict[str, Any], context: str) -> tuple[dict[str, Any], dict[str, Any]]:
    if context not in {"nominal-owner-constant", "nominal-owner-constant-visibility"}:
        _fail("Path-target Assign is only admitted as a direct nominal constant member")
    if (
        projector.nominal_constant_schema != NOMINAL_CONSTANT_SCHEMA or
        projector.property_schema != PROPERTY_SCHEMA or
        projector.def_field_schema != DEF_SCHEMA or projector.ast_field_schema != AST_SCHEMA
    ):
        _fail("nominal constant Assign requires the explicit nominal-constant-v1 selector tuple")
    _strict_node(raw, _ASSIGN_FIELDS, "nominal constant Assign")
    children = _children(projector, raw)
    if len(children) != 2 or _kind(projector, children[0]) != "Path":
        _fail("nominal constant Assign requires exactly Path target then one value")
    target, value = children
    _path_layout(projector, target, "nominal constant target Path")
    _rhs_layout(projector, value)

    assign_span = _span(projector, raw)
    target_span = _span(projector, target)
    value_span = _span(projector, value)
    if assign_span != (target_span[0], value_span[1]) or target_span[0] >= target_span[1] or value_span[0] >= value_span[1]:
        _fail("nominal constant Assign span must cover its ordered target and value")
    if target_span[1] >= value_span[0]:
        _fail("nominal constant Assign requires a source-owned equals corridor")
    equals = _skip_horizontal(projector.source, target_span[1])
    if (
        equals >= value_span[0] or projector.source[equals:equals + 1] != b"=" or
        projector.source[equals + 1:equals + 2] == b"="
    ):
        _fail("nominal constant Assign requires one source-owned equals token")
    _horizontal_gap(projector.source, target_span[1], equals, "nominal constant target and equals")
    _horizontal_gap(projector.source, equals + 1, value_span[0], "nominal constant equals and value")
    return target, value


def project_constant_assignment(projector: Any, raw: dict[str, Any], context: str):
    """Project an exact direct nominal Assign(Path, admitted_rhs)."""
    target, value = _validate_assignment(projector, raw, context)
    span = _span(projector, raw)
    return projector._make(
        "Crystal::Assign",
        span,
        {"has_doc": False},
        children=[
            ("target", lambda: projector.emit(target, context="expression")),
            ("value", lambda: projector.emit(value, context="expression")),
        ],
    )


def project_visible_constant_assignment(projector: Any, raw: dict[str, Any], context: str):
    """Project the single measured visibility wrapper around a direct Assign."""
    if context != "nominal" or projector.nominal_constant_schema != NOMINAL_CONSTANT_SCHEMA:
        _fail("visible nominal constant is outside the explicit nominal constant schema")
    _strict_node(raw, _VISIBILITY_FIELDS, "nominal constant VisibilityModifier")
    if _kind(projector, raw) != "VisibilityModifier":
        _fail("visible nominal constant owner must be a VisibilityModifier")
    visibility = raw.get("visibility")
    spelling = {"Private": b"private", "Protected": b"protected"}.get(visibility)
    if spelling is None:
        _fail("nominal constant visibility must be Private or Protected")
    children = _children(projector, raw)
    if len(children) != 1 or _kind(projector, children[0]) != "Assign":
        _fail("nominal constant visibility wrapper must own exactly one Assign")

    wrapper_span = _span(projector, raw)
    assignment_span = _span(projector, children[0])
    if wrapper_span[1] != assignment_span[1] or wrapper_span[0] >= assignment_span[0]:
        _fail("nominal constant visibility wrapper must end with its direct Assign")
    keyword_span = (wrapper_span[0], wrapper_span[0] + len(spelling))
    _keyword(projector.source, keyword_span, spelling, "nominal constant visibility")
    _line_prefix(projector.source, wrapper_span[0], "nominal constant visibility indentation")
    _horizontal_gap(
        projector.source,
        keyword_span[1],
        assignment_span[0],
        "nominal constant visibility and Assign",
        nonempty=True,
    )

    return projector._make(
        "Crystal::VisibilityModifier",
        wrapper_span,
        {"modifier": visibility, "has_doc": False},
        children=[
            (
                "exp",
                lambda: projector.emit(
                    children[0],
                    context="nominal-owner-constant-visibility",
                ),
            ),
        ],
    )


def project_tuple_constant_module_visibility(projector: Any, raw: dict[str, Any], context: str):
    """Project the measured private-module wrapper around tuple constants.

    Crystal represents ``private module X`` as a VisibilityModifier wrapping a
    ModuleDef. This exact wrapper is admitted only on the tuple-selected
    nominal-constant route and only when the module directly owns a tuple
    constant. The module and its body are then projected by the existing
    nominal path.
    """
    if (
        context != "nominal-root" or
        projector.tuple_literal_schema != "tuple-full-ast-v1" or
        projector.nominal_constant_schema != NOMINAL_CONSTANT_SCHEMA or
        projector.property_schema != PROPERTY_SCHEMA or
        projector.def_field_schema != DEF_SCHEMA or
        projector.ast_field_schema != AST_SCHEMA
    ):
        _fail("tuple constant ModuleDef visibility requires the exact tuple-selected nominal route")
    _strict_node(raw, _VISIBILITY_FIELDS, "tuple constant ModuleDef VisibilityModifier")
    if _kind(projector, raw) != "VisibilityModifier":
        _fail("tuple constant ModuleDef owner must be a VisibilityModifier")
    visibility = raw.get("visibility")
    if visibility != "Private":
        _fail("tuple constant ModuleDef visibility must be Private")
    spelling = b"private"
    wrapped = _children(projector, raw)
    if len(wrapped) != 1 or _kind(projector, wrapped[0]) != "ModuleDef":
        _fail("tuple constant ModuleDef visibility must own exactly one ModuleDef")
    module = wrapped[0]
    module_children = _children(projector, module)
    if (
        len(module_children) != 2 or
        _kind(projector, module_children[0]) != "Path" or
        _kind(projector, module_children[1]) != "NominalBody"
    ):
        _fail("tuple constant visibility requires the existing exact ModuleDef shape")
    declarations = _children(projector, module_children[1])
    tuple_assignments = [
        declaration
        for declaration in declarations
        if _kind(projector, declaration) == "Assign"
        and len(_children(projector, declaration)) == 2
        and _kind(projector, _children(projector, declaration)[0]) == "Path"
        and _kind(projector, _children(projector, declaration)[1]) == "TupleLiteral"
    ]
    if not tuple_assignments:
        _fail("tuple-selected ModuleDef visibility requires a direct tuple constant")
    for assignment in tuple_assignments:
        _validate_assignment(projector, assignment, "nominal-owner-constant")

    wrapper_span = _span(projector, raw)
    module_span = _span(projector, module)
    if wrapper_span[1] != module_span[1] or wrapper_span[0] >= module_span[0]:
        _fail("tuple constant ModuleDef visibility must end with its owned ModuleDef")
    keyword_span = (wrapper_span[0], wrapper_span[0] + len(spelling))
    _keyword(projector.source, keyword_span, spelling, "tuple constant ModuleDef visibility")
    _line_prefix(projector.source, wrapper_span[0], "tuple constant ModuleDef visibility indentation")
    _horizontal_gap(
        projector.source,
        keyword_span[1],
        module_span[0],
        "tuple constant visibility and ModuleDef",
        nonempty=True,
    )
    _keyword(
        projector.source,
        (module_span[0], module_span[0] + len(b"module")),
        b"module",
        "tuple constant ModuleDef keyword",
    )

    return projector._make(
        "Crystal::VisibilityModifier",
        wrapper_span,
        {"modifier": visibility, "has_doc": False},
        children=[("exp", lambda: projector.emit(module, context="nominal"))],
    )
