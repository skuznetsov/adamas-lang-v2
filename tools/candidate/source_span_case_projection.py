"""Narrow full-AST projection for source-owned Case/When syntax."""

from __future__ import annotations

from typing import Any, Callable


class ProjectionError(ValueError):
    """A candidate Case tree is outside the measured Case/When topology."""


_COMMON_FIELDS = frozenset({
    "ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children",
})
_CASE_FIELDS = _COMMON_FIELDS | {"end_span"}
_ELSE_FIELDS = _COMMON_FIELDS | {"name_span"}
_FALSE_FLAGS = ("path_is_absolute", "is_struct", "is_abstract")


def _fail(message: str) -> None:
    raise ProjectionError(message)


def _kind(projector: Any, raw: dict[str, Any]) -> str:
    return projector._child_kind(raw)


def _span(projector: Any, raw: dict[str, Any], field: str = "span") -> tuple[int, int]:
    return projector._span(raw, field)


def _children(projector: Any, raw: dict[str, Any]) -> list[dict[str, Any]]:
    return projector._children(raw)


def _valid_shape(raw: dict[str, Any], expected: frozenset[str]) -> bool:
    return set(raw) == expected and all(raw.get(flag) is False for flag in _FALSE_FLAGS)


def _identifier_byte(byte: int) -> bool:
    return (
        byte >= 0x80 or byte == 0x5F or byte == 0x21 or byte == 0x3F or
        0x30 <= byte <= 0x39 or 0x41 <= byte <= 0x5A or 0x61 <= byte <= 0x7A
    )


def _keyword(projector: Any, span: tuple[int, int], spelling: bytes, label: str) -> None:
    source = projector.source
    start, end = span
    if (not 0 <= start < end <= len(source) or end - start != len(spelling) or source[start:end] != spelling or
            (start > 0 and _identifier_byte(source[start - 1])) or
            (end < len(source) and _identifier_byte(source[end]))):
        _fail(f"{label} must own its exact source keyword token")


def _trivia(projector: Any, start: int, end: int, label: str) -> None:
    if start > end or projector._skip_syntax_trivia(start, end) != end:
        _fail(f"{label} must be separated only by admitted syntax trivia")


def _horizontal_gap(projector: Any, start: int, end: int, label: str) -> None:
    _trivia(projector, start, end, label)
    if any(byte in (0x0A, 0x0D) for byte in projector.source[start:end]):
        _fail(f"{label} must not contain a line break")


def _exact_horizontal_gap(projector: Any, start: int, end: int, label: str) -> None:
    if (start > end or
            any(byte not in (0x20, 0x09) for byte in projector.source[start:end])):
        _fail(f"{label} must contain only horizontal spaces and tabs")


def _line_break_gap(projector: Any, start: int, end: int, label: str) -> None:
    _trivia(projector, start, end, label)
    gap = projector.source[start:end]
    if not gap or not any(byte == 0x0A for byte in gap):
        _fail(f"{label} requires a source-owned line break")


def _skip_horizontal(source: bytes, start: int) -> int:
    cursor = start
    while cursor < len(source) and source[cursor] in (0x20, 0x09):
        cursor += 1
    return cursor


def _ordered_nonempty_spans(projector: Any, children: list[dict[str, Any]], label: str) -> list[tuple[int, int]]:
    spans = [_span(projector, child) for child in children]
    if any(start >= end for start, end in spans):
        _fail(f"{label} children must have nonempty source spans")
    if any(spans[index - 1][1] > spans[index][0] for index in range(1, len(spans))):
        _fail(f"{label} children must be ordered and nonoverlapping")
    return spans


def _body_layout(
    projector: Any,
    owner: dict[str, Any],
    *,
    owner_kind: str,
    start_after: int,
    require_exact_owner_span: bool = True,
    inline_body: bool = False,
) -> tuple[list[dict[str, Any]], tuple[int, int]]:
    children = _children(projector, owner)
    if not children:
        _fail(f"{owner_kind} must own a nonempty body")
    if inline_body and len(children) != 1:
        _fail(f"{owner_kind} inline body must own exactly one direct statement")
    spans = _ordered_nonempty_spans(projector, children, owner_kind)
    owner_span = _span(projector, owner)
    body_span = (spans[0][0], spans[-1][1])
    if require_exact_owner_span and owner_span != (spans[0][0], spans[-1][1]):
        _fail(f"{owner_kind} span must exactly cover its direct body statements")
    if owner_span[0] > body_span[0] or owner_span[1] < body_span[1]:
        _fail(f"{owner_kind} must contain its direct body statements")
    if inline_body:
        _exact_horizontal_gap(
            projector, start_after, spans[0][0],
            f"{owner_kind} inline header and body statement",
        )
    else:
        _line_break_gap(projector, start_after, spans[0][0], f"{owner_kind} header and first body statement")
    for previous, following in zip(spans, spans[1:]):
        _line_break_gap(projector, previous[1], following[0], f"{owner_kind} body statements")
    projector._claim_ref(owner)
    return children, body_span


def _body_expression(projector: Any, children: list[dict[str, Any]]):
    return projector._expressions([
        lambda child=child: projector.emit(child, context="method-statement")
        for child in children
    ])


def _same_line_then_end(projector: Any, header_end: int, body_start: int) -> int | None:
    """Return the exact same-line `then` end when it owns this body boundary."""
    source = projector.source
    token_start = _skip_horizontal(source, header_end)
    token_end = token_start + 4
    if token_end > body_start or source[token_start:token_end] != b"then":
        return None
    _keyword(projector, (token_start, token_end), b"then", "WhenBody then")
    _exact_horizontal_gap(projector, token_end, body_start, "WhenBody then and first body statement")
    return token_end


def _when_layout(projector: Any, arm: dict[str, Any]) -> dict[str, Any]:
    if not _valid_shape(arm, _COMMON_FIELDS):
        _fail("WhenArm carries unrelated metadata or flags")
    arm_children = _children(projector, arm)
    if len(arm_children) != 2 or [_kind(projector, child) for child in arm_children] != ["WhenHeader", "WhenBody"]:
        _fail("WhenArm must own exactly one WhenHeader followed by one WhenBody")
    header, body = arm_children
    if not _valid_shape(header, _COMMON_FIELDS):
        _fail("WhenHeader carries unrelated metadata or flags")
    conditions = _children(projector, header)
    if not conditions:
        _fail("WhenHeader must own at least one condition")
    header_span = _span(projector, header)
    condition_spans = _ordered_nonempty_spans(projector, conditions, "WhenHeader")
    _keyword(projector, (header_span[0], header_span[0] + 4), b"when", "WhenHeader")
    if header_span != (header_span[0], condition_spans[-1][1]):
        _fail("WhenHeader span must end at its final condition")
    if condition_spans[0][0] < header_span[0] + 4:
        _fail("WhenHeader conditions must follow the exact when keyword")
    _horizontal_gap(projector, header_span[0] + 4, condition_spans[0][0], "WhenHeader keyword and first condition")
    for previous, following in zip(condition_spans, condition_spans[1:]):
        comma = _skip_horizontal(projector.source, previous[1])
        if (comma >= following[0] or projector.source[comma:comma + 1] != b"," or
                projector._skip_syntax_trivia(comma + 1, following[0]) != following[0]):
            _fail("WhenHeader conditions require horizontal trivia before one comma and syntax trivia after it")
    projector._claim_ref(header)

    if not _valid_shape(body, _COMMON_FIELDS):
        _fail("WhenBody carries unrelated metadata or flags")
    body_children = _children(projector, body)
    inline_then_end = (
        _same_line_then_end(projector, header_span[1], _span(projector, body_children[0])[0])
        if body_children else None
    )
    body_children, body_span = _body_layout(
        projector,
        body,
        owner_kind="WhenBody",
        start_after=header_span[1] if inline_then_end is None else inline_then_end,
        inline_body=inline_then_end is not None,
    )
    arm_span = _span(projector, arm)
    if arm_span != (header_span[0], body_span[1]):
        _fail("WhenArm must cover its header and complete nonempty body")
    projector._claim_ref(arm)
    return {
        "arm_span": arm_span,
        "header_span": header_span,
        "conditions": conditions,
        "body": body_children,
    }


def _else_layout(projector: Any, arm: dict[str, Any]) -> dict[str, Any]:
    if not _valid_shape(arm, _ELSE_FIELDS):
        _fail("ElseArm carries unrelated metadata or flags")
    arm_span = _span(projector, arm)
    name_span = _span(projector, arm, "name_span")
    _keyword(projector, name_span, b"else", "ElseArm")
    if name_span[0] != arm_span[0]:
        _fail("ElseArm must start at its exact else keyword")
    children = _children(projector, arm)
    inline_else = bool(children) and not any(
        byte in (0x0A, 0x0D) for byte in projector.source[name_span[1]:_span(projector, children[0])[0]]
    )
    children, body_span = _body_layout(
        projector, arm, owner_kind="ElseArm", start_after=name_span[1],
        require_exact_owner_span=False,
        inline_body=inline_else,
    )
    if arm_span != (name_span[0], body_span[1]):
        _fail("ElseArm must cover its exact else keyword and complete nonempty body")
    return {"span": arm_span, "body": children}


def project_case(projector: Any, raw: dict[str, Any], context: str):
    """Project the one admitted Case shape into Crystal Case/When nodes."""
    if (projector.case_schema != "case-when-full-ast-v1" or
            projector.def_field_schema != "call-block-full-ast-v1" or
            projector.ast_field_schema != "call-block-full-ast-v1"):
        _fail("Case requires the explicit case-when-full-ast-v1 and call-block-full-ast-v1 schemas")
    if context != "method-statement":
        _fail("Case is only admitted as a direct method or Case-arm statement")
    if _kind(projector, raw) != "Case" or not _valid_shape(raw, _CASE_FIELDS):
        _fail("Case carries unrelated metadata or flags")

    case_span = _span(projector, raw)
    end_span = _span(projector, raw, "end_span")
    if case_span[0] >= case_span[1]:
        _fail("Case span must be nonempty")
    _keyword(projector, (case_span[0], case_span[0] + 4), b"case", "Case")
    _keyword(projector, end_span, b"end", "Case end")
    if end_span[0] < case_span[0] + 4 or end_span[1] != case_span[1]:
        _fail("Case must end at its exact closing end token")

    children = _children(projector, raw)
    if len(children) < 2:
        _fail("Case requires a subject and at least one WhenArm")
    subject = children[0]
    subject_span = _span(projector, subject)
    if subject_span[0] >= subject_span[1] or subject_span[0] < case_span[0] + 4:
        _fail("Case subject must have a nonempty source span after the case keyword")
    _horizontal_gap(projector, case_span[0] + 4, subject_span[0], "Case keyword and subject")
    child_spans = _ordered_nonempty_spans(projector, children, "Case")
    if any(start < case_span[0] + 4 or end > end_span[0] for start, end in child_spans):
        _fail("Case children must be fully contained between the case and closing end tokens")

    when_layouts: list[dict[str, Any]] = []
    else_layout: dict[str, Any] | None = None
    previous_end = subject_span[1]
    saw_else = False
    for index, child in enumerate(children[1:]):
        kind = _kind(projector, child)
        child_span = _span(projector, child)
        if kind == "WhenArm":
            if saw_else:
                _fail("WhenArm cannot follow the final ElseArm")
            _line_break_gap(projector, previous_end, child_span[0], "Case subject/arm boundary")
            layout = _when_layout(projector, child)
            if layout["arm_span"] != child_span:
                _fail("WhenArm child layout disagrees with its span")
            when_layouts.append(layout)
            previous_end = child_span[1]
        elif kind == "ElseArm":
            if saw_else or index != len(children[1:]) - 1:
                _fail("Case may own one final ElseArm only")
            if not when_layouts:
                _fail("ElseArm requires a preceding WhenArm")
            _line_break_gap(projector, previous_end, child_span[0], "Case WhenArm and ElseArm boundary")
            else_layout = _else_layout(projector, child)
            if else_layout["span"] != child_span:
                _fail("ElseArm child layout disagrees with its span")
            previous_end = child_span[1]
            saw_else = True
        else:
            _fail("Case children must be a subject, ordered WhenArms, and optional final ElseArm")
    if not when_layouts:
        _fail("Case requires at least one WhenArm")
    _line_break_gap(projector, previous_end, end_span[0], "Case final arm and closing end")
    projected_children: list[tuple[str, Callable[[], Any]]] = [
        ("cond", lambda: projector.emit(subject, context="expression")),
    ]
    for when_index, layout in enumerate(when_layouts):
        when_children = [
            (f"conds[{condition_index}]", lambda condition=condition: projector.emit(condition, context="expression"))
            for condition_index, condition in enumerate(layout["conditions"])
        ]
        when_children.append(("body", lambda body=layout["body"]: _body_expression(projector, body)))
        projected_children.append((
            f"whens[{when_index}]",
            lambda layout=layout, when_children=when_children: projector._make(
                "Crystal::When",
                layout["header_span"],
                {"condition_count": len(layout["conditions"]), "exhaustive": False},
                children=when_children,
            ),
        ))
    if else_layout is not None:
        projected_children.append(("else", lambda body=else_layout["body"]: _body_expression(projector, body)))
    return projector._make(
        "Crystal::Case",
        case_span,
        {
            "has_subject": True,
            "when_count": len(when_layouts),
            "has_else": else_layout is not None,
            "exhaustive": False,
        },
        children=projected_children,
    )
