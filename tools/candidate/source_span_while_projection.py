"""Narrow method-statement projection for the pinned Crystal While node."""

from __future__ import annotations

from typing import Any


class WhileProjectionError(ValueError):
    pass


_WHILE_KEYS = {
    "ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children",
}
_ALWAYS_FORBIDDEN_LOOP_BODY_KINDS = {"Rescue"}
_HORIZONTAL_AND_LINE_SPACE = {0x20, 0x09, 0x0A, 0x0D}
_TOKEN_BYTES = b"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_?!"


def _source_span(raw: dict[str, Any], label: str) -> tuple[int, int]:
    value = raw.get("span")
    if not isinstance(value, list) or len(value) != 2 or any(type(part) is not int for part in value):
        raise WhileProjectionError(f"While {label} span is malformed")
    return value[0], value[1]


def _reject_loop_transfers(
    node: dict[str, Any],
    transfer_plan: Any | None,
    return_while_plan: Any | None,
) -> None:
    pending = [node]
    while pending:
        current = pending.pop()
        if not isinstance(current, dict):
            raise WhileProjectionError("While body contains a malformed candidate node")
        kind = current.get("kind")
        if kind in _ALWAYS_FORBIDDEN_LOOP_BODY_KINDS:
            raise WhileProjectionError(
                f"{kind} inside a method While body is outside this projection"
            )
        if kind == "Return" and (
            return_while_plan is None or not return_while_plan.allows(current)
        ):
            raise WhileProjectionError(
                "Return inside a method While body lacks its exact source-authenticated method owner"
            )
        if kind in {"Break", "Next"} and (
            transfer_plan is None or not transfer_plan.allows(current)
        ):
            raise WhileProjectionError(
                f"{kind} inside a method While body lacks its source-authenticated transfer grant"
            )
        children = current.get("children")
        if not isinstance(children, list) or any(not isinstance(child, dict) for child in children):
            raise WhileProjectionError("While body children must be an ordered list")
        pending.extend(children)


def validate_while(
    source: bytes,
    raw: dict[str, Any],
    children: list[dict[str, Any]],
    span: tuple[int, int],
    *,
    context: str,
    while_statement_scope: bool,
    break_next_projection_plan: Any | None = None,
    return_while_projection_plan: Any | None = None,
) -> tuple[dict[str, Any], dict[str, Any]]:
    """Validate one source-owned method While and return [condition, body]."""
    if not while_statement_scope or context not in {"method-statement", "expression"}:
        raise WhileProjectionError("While requires its narrow method-statement grant")
    if (
        set(raw) != _WHILE_KEYS
        or raw.get("kind") != "While"
        or raw.get("path_is_absolute") is not False
        or raw.get("is_struct") is not False
        or raw.get("is_abstract") is not False
        or len(children) != 2
        or span != _source_span(raw, "node")
    ):
        raise WhileProjectionError("While requires the exact two-child candidate shape")

    condition, body = children
    condition_span = _source_span(condition, "condition")
    body_span = _source_span(body, "body")
    start, end = span
    condition_start, condition_end = condition_span
    body_start, body_end = body_span
    end_start = end - 3
    if (
        start < 0
        or end > len(source)
        or start >= end
        or source[start:start + 5] != b"while"
        or start + 5 >= condition_start
        or condition_start >= condition_end
        or body_start >= body_end
        or not (start + 5 <= condition_start < condition_end <= body_start < body_end <= end_start)
        or source[end_start:end] != b"end"
    ):
        raise WhileProjectionError("While children do not own ordered nonempty condition/body spans")

    after_while = source[start + 5:start + 6]
    if after_while and (after_while[0] in _TOKEN_BYTES or after_while[0] >= 0x80):
        raise WhileProjectionError("While keyword has no right token boundary")
    header_gap = source[start + 5:condition_start]
    if not header_gap or any(byte not in _HORIZONTAL_AND_LINE_SPACE for byte in header_gap):
        raise WhileProjectionError("While condition must follow the keyword through plain whitespace")

    condition_body_gap = source[condition_end:body_start]
    if (
        not condition_body_gap
        or any(byte not in _HORIZONTAL_AND_LINE_SPACE | {0x3B} for byte in condition_body_gap)
        or not any(byte in {0x0A, 0x0D, 0x3B} for byte in condition_body_gap)
    ):
        raise WhileProjectionError(
            "While condition/body separator must be a newline or semicolon, without then/do headers"
        )
    body_end_gap = source[body_end:end_start]
    if any(byte not in _HORIZONTAL_AND_LINE_SPACE | {0x3B} for byte in body_end_gap):
        raise WhileProjectionError("While body must end before its exact closing end token")
    if end_start > 0 and source[end_start - 1] not in _HORIZONTAL_AND_LINE_SPACE | {0x3B}:
        raise WhileProjectionError("While closing end token has no left boundary")
    if end < len(source) and (source[end] in _TOKEN_BYTES or source[end] >= 0x80):
        raise WhileProjectionError("While closing end token has no right boundary")

    _reject_loop_transfers(body, break_next_projection_plan, return_while_projection_plan)
    return condition, body


def project_while(
    projector: Any,
    raw: dict[str, Any],
    children: list[dict[str, Any]],
    span: tuple[int, int],
    *,
    context: str,
    while_statement_scope: bool,
    break_next_projection_plan: Any | None = None,
    return_while_projection_plan: Any | None = None,
) -> Any:
    if return_while_projection_plan is not None:
        active_root = projector._active_projection_root
        try:
            if not return_while_projection_plan.matches(projector.source, active_root):
                raise WhileProjectionError(
                    "ReturnWhile While grant is not bound to the active complete source root"
                )
        except (TypeError, ValueError, AttributeError) as error:
            raise WhileProjectionError(
                "ReturnWhile While grant cannot authenticate the active complete source root"
            ) from error
    condition, body = validate_while(
        projector.source,
        raw,
        children,
        span,
        context=context,
        while_statement_scope=while_statement_scope,
        break_next_projection_plan=break_next_projection_plan,
        return_while_projection_plan=return_while_projection_plan,
    )
    return projector._make(
        "Crystal::While",
        span,
        {},
        children=[
            ("cond", lambda: projector.emit(condition, context="expression")),
            (
                "body",
                lambda: projector.emit(
                    body,
                    context="expression",
                    while_statement_scope=True,
                ),
            ),
        ],
    )
