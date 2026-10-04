"""Source-owned audit helpers for the opt-in Case-control AST profile.

This module validates only the parser-produced block If/Unless corridor used
to admit Case statements.  It does not authorize a tree by itself; the caller
must first establish the private receiver-free nominal-method capability.
"""

from __future__ import annotations

from typing import Any


CASE_CONTROL_SCHEMA = "case-when-control-full-ast-v1"
CASE_SCHEMA = "case-when-full-ast-v1"
FULL_FIELDS = "call-block-full-ast-v1"

_COMMON_FIELDS = {
    "ref",
    "kind",
    "span",
    "path_is_absolute",
    "is_struct",
    "is_abstract",
    "children",
}


class ProjectionError(ValueError):
    """Raised when the candidate does not preserve source-owned control form."""


def _fail(message: str) -> None:
    raise ProjectionError(message)


def _span(projector: Any, raw: Any, where: str) -> tuple[int, int]:
    if not isinstance(raw, dict):
        _fail(f"{where} is not a candidate node")
    value = raw.get("span")
    if (
        not isinstance(value, list)
        or len(value) != 2
        or not all(type(item) is int for item in value)
        or value[0] < 0
        or value[1] < value[0]
        or value[1] > len(projector.source)
    ):
        _fail(f"{where} has an invalid source span")
    return value[0], value[1]


def _children(raw: Any, where: str) -> list[dict[str, Any]]:
    if not isinstance(raw, dict) or not isinstance(raw.get("children"), list):
        _fail(f"{where} has no child list")
    children = raw["children"]
    if not all(isinstance(child, dict) for child in children):
        _fail(f"{where} has a malformed child")
    return children


def _kind(raw: Any) -> str | None:
    return raw.get("kind") if isinstance(raw, dict) else None


def _simple_shape(raw: Any, *, end_span: bool, where: str) -> None:
    expected = _COMMON_FIELDS | ({"end_span"} if end_span else set())
    if not isinstance(raw, dict) or set(raw) != expected:
        _fail(f"{where} has unexpected candidate fields")
    if any(raw.get(flag) is not False for flag in ("path_is_absolute", "is_struct", "is_abstract")):
        _fail(f"{where} has unexpected candidate flags")


def _identifier_byte(byte: int) -> bool:
    return (
        byte >= 0x80 or byte == 0x5F or byte == 0x21 or byte == 0x3F or
        0x30 <= byte <= 0x39 or 0x41 <= byte <= 0x5A or 0x61 <= byte <= 0x7A
    )


def _keyword(projector: Any, span: tuple[int, int], word: bytes, where: str) -> None:
    start, end = span
    source = projector.source
    if (
        not 0 <= start < end <= len(source)
        or end - start != len(word)
        or source[start:end] != word
        or (start > 0 and _identifier_byte(source[start - 1]))
        or (end < len(source) and _identifier_byte(source[end]))
    ):
        _fail(f"{where} must own its exact source keyword token")


def _horizontal_gap(projector: Any, start: int, end: int, where: str) -> None:
    if start > end or b"\n" in projector.source[start:end] or b"\r" in projector.source[start:end]:
        _fail(f"{where} is not a horizontal source gap")
    if projector._skip_syntax_trivia(start, end) != end:
        _fail(f"{where} contains nontrivia source")


def _line_gap(projector: Any, start: int, end: int, where: str) -> None:
    if start > end or b"\n" not in projector.source[start:end]:
        _fail(f"{where} lacks its required line break")
    if projector._skip_syntax_trivia(start, end) != end:
        _fail(f"{where} contains nontrivia source")


def _validate_statement_sequence(projector: Any, expressions: Any) -> list[dict[str, Any]]:
    _simple_shape(expressions, end_span=False, where="then Expressions")
    statements = _children(expressions, "then Expressions")
    if not statements:
        _fail("then Expressions is empty")
    owner_start, owner_end = _span(projector, expressions, "then Expressions")
    spans = [_span(projector, statement, "then statement") for statement in statements]
    if (owner_start, owner_end) != (spans[0][0], spans[-1][1]):
        _fail("then Expressions does not span its first and last statement")
    for index, (start, end) in enumerate(spans):
        if start == end:
            _fail("then statement has an empty source span")
        if index and end <= spans[index - 1][1]:
            _fail("then statements are not in source order")
        if index:
            _line_gap(projector, spans[index - 1][1], start, "then sibling boundary")
    return statements


def has_case_on_then_path(raw: Any) -> bool:
    """Whether this statement tree reaches Case only through admitted then edges."""
    kind = _kind(raw)
    if kind == "Case":
        return True
    if kind == "Expressions":
        children = _children(raw, "then Expressions")
        return any(has_case_on_then_path(child) for child in children)
    if kind in {"If", "Unless"}:
        children = _children(raw, f"{kind} control")
        return len(children) >= 2 and has_case_on_then_path(children[1])
    return False


def validate_block_control(
    projector: Any,
    raw: Any,
    kind: str,
    *,
    require_case_gaps: bool,
) -> tuple[dict[str, Any], dict[str, Any]]:
    """Audit If/Unless fields; apply new separator laws only on a Case path."""

    if kind not in {"If", "Unless"}:
        _fail("case-control scope reached a non-If/Unless node")
    _simple_shape(raw, end_span=True, where=f"{kind} control")
    children = _children(raw, f"{kind} control")
    if len(children) != 3 or _kind(children[2]) != "Nop":
        _fail(f"{kind} control is not a block form with implicit no-else")

    control_start, control_end = _span(projector, raw, f"{kind} control")
    end_value = raw.get("end_span")
    if (
        not isinstance(end_value, list)
        or len(end_value) != 2
        or not all(type(item) is int for item in end_value)
    ):
        _fail(f"{kind} control has no valid end_span")
    end_span = (end_value[0], end_value[1])
    if end_span[1] <= end_span[0] or end_span[1] != control_end:
        _fail(f"{kind} end_span does not own the control endpoint")
    _keyword(projector, (control_start, control_start + len(kind.lower())), kind.lower().encode(), f"{kind} keyword")
    _keyword(projector, end_span, b"end", f"{kind} end keyword")

    condition = children[0]
    then_node = children[1]
    condition_span = _span(projector, condition, f"{kind} condition")
    then_span = _span(projector, then_node, f"{kind} then body")
    nop_span = _span(projector, children[2], f"{kind} implicit else")
    if condition_span[0] == condition_span[1] or then_span[0] == then_span[1]:
        _fail(f"{kind} condition and then body must be nonempty")
    if not (control_start < condition_span[0] < condition_span[1] <= then_span[0] < then_span[1] <= end_span[0]):
        _fail(f"{kind} child spans are outside source order")
    if nop_span != (end_span[0], end_span[0]):
        _fail(f"{kind} implicit else is not anchored at end")

    keyword_end = control_start + len(kind.lower())
    if require_case_gaps:
        _horizontal_gap(projector, keyword_end, condition_span[0], f"{kind} keyword/condition boundary")
        _line_gap(projector, condition_span[1], then_span[0], f"{kind} condition/then boundary")
        _line_gap(projector, then_span[1], end_span[0], f"{kind} then/end boundary")
        if _kind(then_node) == "Expressions":
            _validate_statement_sequence(projector, then_node)

    fields: dict[str, Any] = {
        "has_else": False,
        "else_location": None,
        "end_keyword_at_end_location": True,
    }
    if kind == "If":
        fields["ternary"] = False
    return fields, then_node


def case_body_statement_refs(raw: Any) -> set[int]:
    """Return direct WhenBody/ElseArm statement refs for a validated Case.

    The established Case projector performs the full topology and source-span
    validation before it emits these children.  The caller uses this temporary
    ref set only during that synchronous projection, so a statement context
    string by itself never grants Case-control permission.
    """

    children = _children(raw, "Case")
    refs: set[int] = set()
    for child in children[1:]:
        kind = _kind(child)
        if kind == "WhenArm":
            arm_children = _children(child, "WhenArm")
            if len(arm_children) != 2 or _kind(arm_children[0]) != "WhenHeader" or _kind(arm_children[1]) != "WhenBody":
                _fail("WhenArm is not [WhenHeader, WhenBody]")
            body_children = _children(arm_children[1], "WhenBody")
        elif kind == "ElseArm":
            body_children = _children(child, "ElseArm")
        else:
            continue
        for statement in body_children:
            ref = statement.get("ref")
            if type(ref) is not int:
                _fail("Case body statement has an invalid ref")
            refs.add(ref)
    return refs
