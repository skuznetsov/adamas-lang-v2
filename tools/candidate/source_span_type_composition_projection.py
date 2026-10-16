"""Strict SourceSpan projection for measured UnionType and GroupedType nodes.

This helper owns the new composition nodes' source layout and Crystal Union
grouping rules. Caller ownership remains in ``source_span_pin_normalizer``.
"""

from __future__ import annotations

from typing import Any


class ProjectionError(ValueError):
    pass


_COMMON_FIELDS = {
    "ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children",
}

_ROOT_UNION_CONTEXTS = {
    "union-function-parameter",
    "union-ivar-parameter",
    "union-method-generic-argument",
}

_GROUP_CONTEXTS = {
    "union-function-parameter-group": "union-function-parameter",
    "union-ivar-parameter-group": "union-ivar-parameter",
    "union-method-generic-argument-group": "union-method-generic-argument",
}

_ARM_CONTEXTS = {
    "union-function-parameter": "union-function-parameter-arm",
    "union-ivar-parameter": "union-ivar-parameter-arm",
    "union-method-generic-argument": "union-method-generic-argument-arm",
    "union-function-parameter-group": "union-function-parameter-arm",
    "union-ivar-parameter-group": "union-ivar-parameter-arm",
    "union-method-generic-argument-group": "union-method-generic-argument-arm",
}

_GROUP_CHILD_CONTEXTS = {
    "union-function-parameter": "union-function-parameter-group",
    "union-ivar-parameter": "union-ivar-parameter-group",
    "union-method-generic-argument": "union-method-generic-argument-group",
    "union-function-parameter-arm": "union-function-parameter-group",
    "union-ivar-parameter-arm": "union-ivar-parameter-group",
    "union-method-generic-argument-arm": "union-method-generic-argument-group",
    **{context: context for context in _GROUP_CONTEXTS},
}


def _kind(projector: Any, raw: dict[str, Any]) -> str:
    return projector._child_kind(raw)


def _span(projector: Any, raw: dict[str, Any]) -> tuple[int, int]:
    return projector._span(raw)


def _children(projector: Any, raw: dict[str, Any]) -> list[dict[str, Any]]:
    return projector._children(raw)


def _validate_node(projector: Any, raw: dict[str, Any], expected_kind: str) -> tuple[tuple[int, int], list[dict[str, Any]]]:
    if (not isinstance(raw, dict) or _kind(projector, raw) != expected_kind or set(raw) != _COMMON_FIELDS or
            raw.get("path_is_absolute") is not False or raw.get("is_struct") is not False or
            raw.get("is_abstract") is not False):
        raise ProjectionError(f"{expected_kind} carries unrelated metadata or declaration flags")
    span = _span(projector, raw)
    children = _children(projector, raw)
    if not 0 <= span[0] < span[1] <= len(projector.source):
        raise ProjectionError(f"{expected_kind} has an empty or out-of-revision span")
    return span, children


def _union_arm_context(context: str) -> str:
    try:
        return _ARM_CONTEXTS[context]
    except KeyError as error:
        raise ProjectionError("UnionType is outside an admitted type-composition owner slot") from error


def _group_child_context(context: str) -> str:
    try:
        return _GROUP_CHILD_CONTEXTS[context]
    except KeyError as error:
        raise ProjectionError("GroupedType is outside an admitted type-composition owner slot") from error


def _contains_union(projector: Any, raw: dict[str, Any]) -> bool:
    if _kind(projector, raw) == "UnionType":
        return True
    return any(_contains_union(projector, child) for child in _children(projector, raw))


def _contains_group(projector: Any, raw: dict[str, Any]) -> bool:
    if _kind(projector, raw) == "GroupedType":
        return True
    return any(_contains_group(projector, child) for child in _children(projector, raw))


def _valid_union_layout(
    projector: Any,
    raw: dict[str, Any],
    span: tuple[int, int],
    children: list[dict[str, Any]],
) -> None:
    if len(children) < 2:
        raise ProjectionError("UnionType requires at least two ordered arms")
    child_spans = [_span(projector, child) for child in children]
    if span != (child_spans[0][0], child_spans[-1][1]):
        raise ProjectionError("UnionType span must match its first and final arm")
    for index, (child, child_span) in enumerate(zip(children, child_spans, strict=True)):
        if child_span[0] >= child_span[1] or not span[0] <= child_span[0] < child_span[1] <= span[1]:
            raise ProjectionError("UnionType arm is empty or outside its owner span")
        arm_kind = _kind(projector, child)
        if index < len(children) - 1:
            next_start = child_spans[index + 1][0]
            if child_span[1] > next_start:
                raise ProjectionError("UnionType arms overlap or are out of source order")
            pipe = projector._skip_syntax_trivia(child_span[1], next_start)
            if (pipe is None or pipe >= next_start or projector.source[pipe : pipe + 1] != b"|" or
                    projector._skip_syntax_trivia(pipe + 1, next_start) != next_start):
                raise ProjectionError("UnionType arms require one exact source-owned single-pipe separator")
            if pipe + 1 < next_start and projector.source[pipe + 1 : pipe + 2] == b"|":
                raise ProjectionError("UnionType separator cannot be the Legacy || operator")
        if arm_kind not in {"Path", "NilableType", "GroupedType"}:
            raise ProjectionError("UnionType arms admit only measured Path, NilableType, or GroupedType forms")


def _valid_group_layout(
    projector: Any,
    span: tuple[int, int],
    child_span: tuple[int, int],
) -> None:
    if (not span[0] < child_span[0] < child_span[1] < span[1] or
            projector.source[span[0] : span[0] + 1] != b"(" or
            projector.source[span[1] - 1 : span[1]] != b")" or
            projector._skip_syntax_trivia(span[0] + 1, child_span[0]) != child_span[0] or
            projector._skip_syntax_trivia(child_span[1], span[1] - 1) != span[1] - 1):
        raise ProjectionError("GroupedType must own one exact pair of source parentheses")


def _relocate_union_to_group(projector: Any, child: Any, span: tuple[int, int]) -> Any:
    if child.node.get("kind") != "Crystal::Union":
        raise ProjectionError("GroupedType child did not project to the pinned Crystal::Union representation")
    fields = child.node.get("fields")
    if not isinstance(fields, dict) or fields.get("parens") is not False:
        raise ProjectionError("GroupedType expected an unparenthesized projected Crystal::Union")
    fields["parens"] = True
    child.node["location"] = projector.positions.at(span[0])
    child.node["end_location"] = projector.positions.end_at(*span)
    return child.__class__(child.node, span[0], span[1])


def project_type_composition(projector: Any, raw: dict[str, Any], context: str) -> Any:
    """Project one strictly owned UnionType or GroupedType composition."""
    kind = _kind(projector, raw)
    span, children = _validate_node(projector, raw, kind)

    if kind == "UnionType":
        if context == "is-a-type":
            # This is a separately measured predicate target corridor. The
            # normalizer installs this route only after validating the exact
            # IsA profile tuple; do not let a caller-selected context alone
            # authorize Union projection.
            if getattr(projector, "_is_a_predicate_route", None) != "is-a":
                raise ProjectionError("IsA UnionType requires an active exact predicate-profile route")
            allowed_child_kinds = {"Path"}
            arm_context = "is-a-union-path-arm"
        elif context == "union-getter-root":
            allowed_child_kinds = {"Path"}
            arm_context = "union-getter-path-arm"
        elif context == "union-getter-generic-argument":
            # Existing Generic ownership permits this measured direct recursive
            # argument edge, but getter composition remains flat Path arms only.
            # A Nilable or Grouped wrapper between the Generic root and this
            # Union is not part of the admitted getter corridor.
            allowed_child_kinds = {"Path"}
            arm_context = "union-getter-path-arm"
        elif context == "union-method-result":
            # Method results use a separate direct nominal owner route. Do not
            # inherit the broader parameter/generic composition policy here:
            # only ordered Path arms are measured for this result slot.
            if any(byte in projector.source[span[0] : span[1]] for byte in (b"\r", b"\n")):
                raise ProjectionError("method-result UnionType cannot contain CR or LF")
            allowed_child_kinds = {"Path"}
            arm_context = "union-method-result-path-arm"
        else:
            if context not in _ROOT_UNION_CONTEXTS and context not in _GROUP_CONTEXTS:
                raise ProjectionError("UnionType is outside an admitted type-composition owner slot")
            allowed_child_kinds = {"Path", "NilableType", "GroupedType"}
            arm_context = _union_arm_context(context)
        _valid_union_layout(projector, raw, span, children)
        if any(_kind(projector, child) not in allowed_child_kinds for child in children):
            raise ProjectionError("UnionType arm shape is outside the exact caller-specific composition policy")
        return projector._make(
            "Crystal::Union", span, {"parens": False, "singleton": False},
            children=[
                (f"types[{index}]", lambda child=child: projector.emit(child, context=arm_context))
                for index, child in enumerate(children)
            ],
        )

    if kind != "GroupedType":
        raise ProjectionError(f"unsupported type composition node {kind}")
    if context == "union-getter-root" or context not in _GROUP_CHILD_CONTEXTS:
        raise ProjectionError("GroupedType is outside an admitted type-composition owner slot")
    if len(children) != 1:
        raise ProjectionError("GroupedType requires exactly one child")
    child = children[0]
    child_kind = _kind(projector, child)
    child_span = _span(projector, child)
    _valid_group_layout(projector, span, child_span)
    if child_kind not in {"Path", "NilableType", "UnionType", "GroupedType"}:
        raise ProjectionError("GroupedType child is outside the measured Path/Nilable/Union/Group forms")
    if _contains_group(projector, child) and not _contains_union(projector, child):
        raise ProjectionError("nested singleton grouping without a measured Union is outside this projection")
    child_context = _group_child_context(context)

    if child_kind == "Path":
        return projector._make(
            "Crystal::Union", span, {"parens": True, "singleton": True},
            children=[("types[0]", lambda: projector.emit(child, context=child_context))],
        )

    if child_kind == "GroupedType":
        # A child GroupedType projects to an already-parenthesized Union, so
        # this source group is a distinct singleton Union wrapper. Allocate
        # the wrapper first to preserve Crystal's preorder node IDs.
        projected_child: Any = None

        def emit_inner_group() -> Any:
            nonlocal projected_child
            projected_child = projector.emit(child, context=child_context)
            if (projected_child.node.get("kind") != "Crystal::Union" or
                    projected_child.node.get("fields", {}).get("parens") is not True):
                raise ProjectionError("nested GroupedType did not preserve its inner parenthesized Union")
            return projected_child

        return projector._make(
            "Crystal::Union", span, {"parens": True, "singleton": True},
            children=[("types[0]", emit_inner_group)],
        )

    projected_child = projector.emit(child, context=child_context)
    return _relocate_union_to_group(projector, projected_child, span)
