"""Source-owned constructor rules for block controls and Return."""

from __future__ import annotations

import importlib.util
from pathlib import Path
import sys
from typing import Any


def _fail(api: Any, ref: Any, code: str, field: str, reason: str) -> None:
    api.unsupported(ref, code, field, reason)


class _Positions:
    def __init__(self, api: Any) -> None:
        self.api = api

    def at(self, byte_offset: int) -> dict[str, Any]:
        return self.api.location(byte_offset)


class _IfProjector:
    def __init__(self, api: Any) -> None:
        self.api = api
        self.source = api.source
        self.positions = _Positions(api)

    def _skip_syntax_trivia(self, start: int, end: int) -> int | None:
        if type(start) is not int or type(end) is not int or not 0 <= start <= end <= len(self.source):
            return None
        cursor = start
        while cursor < end and self.source[cursor] in (0x20, 0x0A):
            cursor += 1
        return cursor


_IF_HELPER: Any = None


def _if_helper() -> Any:
    global _IF_HELPER
    if _IF_HELPER is not None:
        return _IF_HELPER
    path = Path(__file__).resolve().parents[1] / "source_span_nominal_if_projection.py"
    module_name = "_adamas_source_closure_nominal_if_projection"
    existing = sys.modules.get(module_name)
    if existing is not None:
        if Path(existing.__file__).resolve() != path.resolve():
            raise RuntimeError(f"fixed If helper name {module_name!r} is bound to another file")
        _IF_HELPER = existing
        return existing
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"could not load fixed source-owned If helper {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(module_name, None)
        raise
    _IF_HELPER = module
    return module


def _raw_if_subtree(api: Any, ref: Any) -> dict[str, Any]:
    node = api.node(ref)
    start, end = api.span(ref)
    raw: dict[str, Any] = {
        "ref": {"arena_ref": ref.arena_ref, "slot": ref.slot},
        "kind": node["kind"],
        "span": [start, end],
        "path_is_absolute": node["path_is_absolute"],
        "is_struct": node["is_struct"],
        "is_abstract": node["is_abstract"],
        "children": [_raw_if_subtree(api, child) for child in api.children(ref)],
    }
    end_span = node["end_span"]
    if end_span is not None:
        raw["end_span"] = [end_span["start_byte"], end_span["end_byte"]]
    return raw


def _closed_end(api: Any, ref: Any) -> tuple[int, int]:
    value = api.node(ref)["end_span"]
    if type(value) is not dict or set(value) != {"revision_ref", "start_byte", "end_byte"}:
        _fail(api, ref, "UnownedControlEnd", "end_span", "control end_span must be a closed source range")
    start, end = value["start_byte"], value["end_byte"]
    if (
        value["revision_ref"] != "r0"
        or type(start) is not int
        or type(end) is not int
        or not 0 <= start < end <= len(api.source)
        or api.source[start:end] != b"end"
        or api.span(ref)[1] != end
    ):
        _fail(api, ref, "UnownedControlEnd", "end_span", "control end_span must own the exact closing `end` token")
    return start, end


def _keyword_boundary(source: bytes, start: int, word: bytes) -> bool:
    finish = start + len(word)
    identifier = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_?!"
    return (
        0 <= start <= finish <= len(source)
        and source[start:finish] == word
        and (start == 0 or source[start - 1] not in identifier)
        and (finish == len(source) or source[finish] not in identifier)
    )


def _space_lf(value: bytes, *, require_line_break: bool) -> bool:
    return all(byte in (0x20, 0x0A) for byte in value) and (not require_line_break or 0x0A in value)


def _map_if(api: Any, ref: Any) -> Any:
    api.neutral(ref, except_fields=("end_span",))
    raw = _raw_if_subtree(api, ref)
    try:
        _fields, marker = _if_helper().validate_explicit_else(_IfProjector(api), raw)
    except _if_helper().NominalIfProjectionError as exc:
        _fail(api, ref, "UnsupportedIfSourceForm", "span", str(exc))
    children = api.children(ref)
    if len(children) != 3:
        _fail(api, ref, "MalformedIf", "children", "ordinary If requires condition, then, and else constructor slots")
    start, end = api.span(ref)
    return api.object(ref, "If", {
        **api.base_values(ref, location_start=start, location_end=end - 1),
        "cond": api.map_node(children[0]),
        "then": api.map_node(children[1]),
        "else": api.map_node(children[2]),
        "ternary": False,
        "else_location": api.location(marker),
    })


def _map_unless_without_else(api: Any, ref: Any) -> Any:
    api.neutral(ref, except_fields=("end_span",))
    children = api.children(ref)
    if len(children) != 3 or api.node(children[2])["kind"] != "Nop":
        _fail(api, ref, "UnsupportedUnlessSourceForm", "children", "only a block Unless with a constructor-created absent-else Nop is admitted")
    start, end = api.span(ref)
    end_start, end_end = _closed_end(api, ref)
    if end_start != end - 3 or not _keyword_boundary(api.source, start, b"unless"):
        _fail(api, ref, "UnsupportedUnlessSourceForm", "span", "Unless must start at its keyword and end at its exact closing token")
    condition_start, condition_end = api.span(children[0])
    then_start, then_end = api.span(children[1])
    nop_start, nop_end = api.span(children[2])
    if (
        condition_start != start + len(b"unless ")
        or condition_end <= condition_start
        or then_end <= then_start
        or nop_start != nop_end
        or nop_start != end_start
        or end_end != end
        or not _space_lf(api.source[condition_end:then_start], require_line_break=True)
        or not _space_lf(api.source[then_end:end_start], require_line_break=True)
    ):
        _fail(api, ref, "UnsupportedUnlessSourceForm", "span", "Unless condition/body/end corridors do not match the admitted source form")
    return api.object(ref, "Unless", {
        **api.base_values(ref, location_start=start, location_end=end - 1),
        "cond": api.map_node(children[0]),
        "then": api.map_node(children[1]),
        "else": api.map_node(children[2]),
        "else_location": None,
    })


def _map_if_without_else(api: Any, ref: Any) -> Any:
    """Admit a direct block If whose absent else is constructor-created Nop."""
    api.neutral(ref, except_fields=("end_span",))
    children = api.children(ref)
    if len(children) != 3 or api.node(children[2])["kind"] != "Nop":
        _fail(api, ref, "UnsupportedIfSourceForm", "children", "only a block If with the constructor-created absent-else Nop is admitted")
    start, end = api.span(ref)
    end_start, end_end = _closed_end(api, ref)
    if (
        not _keyword_boundary(api.source, start, b"if")
        or api.source[start:start + 3] != b"if "
        or end_start != end - 3
        or end_end != end
    ):
        _fail(api, ref, "UnsupportedIfSourceForm", "span", "If must start at its exact keyword and end at its closing `end` token")
    condition_start, condition_end = api.span(children[0])
    then_start, then_end = api.span(children[1])
    nop_start, nop_end = api.span(children[2])
    if (
        condition_start != start + 3
        or condition_end <= condition_start
        or then_end <= then_start
        or nop_start != nop_end
        or nop_start != end_start
        or not _space_lf(api.source[condition_end:then_start], require_line_break=True)
        or not _space_lf(api.source[then_end:end_start], require_line_break=True)
    ):
        _fail(api, ref, "UnsupportedIfSourceForm", "span", "If condition/body/end corridors do not match an absent-else block form")
    return api.object(ref, "If", {
        **api.base_values(ref, location_start=start, location_end=end - 1),
        "cond": api.map_node(children[0]),
        "then": api.map_node(children[1]),
        "else": api.map_node(children[2]),
        "ternary": False,
        "else_location": None,
    })


def _map_binary_boolean(api: Any, ref: Any, kind: str) -> Any:
    api.neutral(ref)
    children = api.children(ref)
    if len(children) != 2:
        _fail(api, ref, "MalformedBinaryControl", "children", f"{kind} must own exactly left and right expressions")
    left_ref, right_ref = children
    start, end = api.span(ref)
    left_start, left_end = api.span(left_ref)
    right_start, right_end = api.span(right_ref)
    operator = b"&&" if kind == "And" else b"||"
    operator_start = api.source.find(operator, left_end, right_start)
    if (
        start != left_start
        or end != right_end
        or operator_start < left_end
        or not _space_lf(api.source[left_end:operator_start], require_line_break=False)
        or not _space_lf(api.source[operator_start + len(operator):right_start], require_line_break=False)
    ):
        _fail(api, ref, "UnsupportedBinaryControlSource", "span", f"{kind} operands must be separated by its exact source operator")
    mapped_left = api.map_node(left_ref)
    mapped_right = api.map_node(right_ref)
    return api.object(ref, kind, {
        **api.base_values(ref, location_start=start, end_location=mapped_right.values.get("end_location")),
        "left": mapped_left,
        "right": mapped_right,
    })


def _map_return(api: Any, ref: Any) -> Any:
    api.neutral(ref)
    children = api.children(ref)
    start, end = api.span(ref)
    source = api.source
    if not _keyword_boundary(source, start, b"return"):
        _fail(api, ref, "UnsupportedReturnSourceForm", "span", "Return span must start at an exact `return` keyword")
    if not children:
        if source[start:end] != b"return":
            _fail(api, ref, "UnsupportedReturnSourceForm", "span", "bare Return must own only the exact keyword")
        exp = None
        end_location = api.location(end - 1) if end > start else None
    elif len(children) == 1:
        child_start, child_end = api.span(children[0])
        if child_end != end or source[start + len(b"return"):child_start] != b" ":
            _fail(api, ref, "UnsupportedReturnSourceForm", "span", "only one expression after exact `return ` is admitted")
        exp = api.map_node(children[0])
        # Crystal's ControlExpression getter derives this end from its child.
        end_location = exp.values.get("end_location")
    else:
        _fail(api, ref, "UnsupportedReturnSourceForm", "children", "tuple and multiple Return arguments are not admitted")
    return api.object(ref, "Return", {
        **api.base_values(ref, location_start=start, end_location=end_location),
        "exp": exp,
    })


def map_node(ctx: Any, ref: Any, api: Any) -> Any:
    del ctx
    kind = api.node(ref)["kind"]
    if kind == "If":
        children = api.children(ref)
        if len(children) == 3 and api.node(children[2])["kind"] == "Nop":
            return _map_if_without_else(api, ref)
        return _map_if(api, ref)
    if kind == "Unless":
        return _map_unless_without_else(api, ref)
    if kind == "Return":
        return _map_return(api, ref)
    if kind in {"And", "Or"}:
        return _map_binary_boolean(api, ref, kind)
    _fail(api, ref, "ConstructorMappingNotImplemented", "kind", f"no control mapping is admitted for {kind!r}")
