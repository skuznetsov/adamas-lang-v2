#!/usr/bin/env python3
"""Project the measured top-level Path receiver-call wire profile.

This adapter is deliberately isolated from the historical SourceSpan selectors.
It projects only the five-row Pin fixture's top-level nominal declarations and
final expression shapes; it does not change the language accepted by the base
normalizer or reinterpret existing ParenthesizedDirect calls.
"""

from __future__ import annotations

import hashlib
import importlib.util
from pathlib import Path
import re
import sys
from typing import Any


PROFILE = "top-level-path-receiver-call-v1"
FIXTURE_PROFILE = "top-level-path-receiver-call-pin-ast-fixture-v1"
# Reviewed dependency refresh: the original projection used c10197eb… before
# the arithmetic source-span work; this frozen Pin fixture and adapter are now
# qualified against the reviewed current normalizer bytes below.
BASE_NORMALIZER_SHA256 = "667289c96eda0f052c5f3c42f6c1cde51c039a6bc123f1b465abe1aba0471efd"
DEF_FIELD_SCHEMA = "call-block-full-ast-v1"
AST_FIELD_SCHEMA = "generic-types-v2"

_IDENTIFIER = re.compile(rb"[A-Za-z_][A-Za-z0-9_]*\Z")
_CONSTANT = re.compile(rb"[A-Z][A-Za-z0-9_]*\Z")
_DEDICATED_SUFFIX_NAMES = frozenset({"as", "as?", "is_a?", "responds_to?", "nil?"})
_COMMON_NODE_FLAGS = ("path_is_absolute", "is_struct", "is_abstract")


class ProjectionError(ValueError):
    """A source, wire, selector, or exact-AST projection violation."""


def _load_base_normalizer():
    path = Path(__file__).with_name("source_span_pin_normalizer.py")
    try:
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
    except OSError as error:
        raise ProjectionError("cannot read the shared SourceSpan normalizer") from error
    if digest != BASE_NORMALIZER_SHA256:
        raise ProjectionError(
            "shared SourceSpan normalizer identity changed; this isolated adapter must be reviewed"
        )

    module_name = "_adamas_top_level_path_receiver_base_normalizer"
    module = sys.modules.get(module_name)
    if module is None:
        spec = importlib.util.spec_from_file_location(module_name, path)
        if spec is None or spec.loader is None:
            raise ProjectionError("cannot load the frozen shared SourceSpan normalizer")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except Exception:
            sys.modules.pop(module_name, None)
            raise
    return module


def _span(raw: dict[str, Any], field: str = "span") -> tuple[int, int]:
    value = raw.get(field)
    if (
        not isinstance(value, list)
        or len(value) != 2
        or any(type(part) is not int for part in value)
    ):
        raise ProjectionError(f"{raw.get('kind')} has no valid {field}")
    return value[0], value[1]


def _bounded_span(raw: dict[str, Any], source_size: int, field: str = "span") -> tuple[int, int]:
    start, end = _span(raw, field)
    if start < 0 or end < start or end > source_size:
        raise ProjectionError(f"{raw.get('kind')} {field} is outside the source byte bounds")
    return start, end


def _children(raw: dict[str, Any]) -> list[dict[str, Any]]:
    children = raw.get("children")
    if not isinstance(children, list) or any(not isinstance(item, dict) for item in children):
        raise ProjectionError(f"{raw.get('kind')} children must be an ordered list")
    return children


def _validate_wire_census(root: dict[str, Any], source_size: int) -> None:
    """Validate fields the shared projector otherwise drops with NominalBody."""
    nominal_body_fields = {
        "ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children"
    }

    def visit(node: dict[str, Any], owner_span: tuple[int, int] | None = None) -> None:
        kind = _kind(node)
        for field in _COMMON_NODE_FLAGS:
            if field not in node or node[field] is not False:
                raise ProjectionError(f"{kind}.{field} must be explicitly false in this profile")
        span = _bounded_span(node, source_size)
        if owner_span is not None and not owner_span[0] <= span[0] <= span[1] <= owner_span[1]:
            raise ProjectionError(f"{kind} span escapes its source-owned parent span")
        if kind == "NominalBody":
            _exact_fields(node, nominal_body_fields)
        for child in _children(node):
            visit(child, span)

    visit(root)


def _kind(raw: dict[str, Any]) -> str:
    kind = raw.get("kind")
    if not isinstance(kind, str):
        raise ProjectionError("candidate node is missing its syntax kind")
    return kind


def _exact_fields(
    raw: dict[str, Any], required: set[str], optional: set[str] = frozenset()
) -> None:
    keys = set(raw)
    if not required <= keys or keys - required - optional:
        raise ProjectionError(f"{raw.get('kind')} carries unsupported or missing wire fields")


def _syntax_trivia_only(source: bytes, start: int, end: int) -> bool:
    """Accept only the trivia bytes admitted by the base syntax layout."""
    if not 0 <= start <= end <= len(source):
        return False
    cursor = start
    while cursor < end:
        byte = source[cursor]
        if byte in (0x20, 0x09, 0x0A):
            cursor += 1
        elif byte == 0x0D and cursor + 1 < end and source[cursor + 1] == 0x0A:
            cursor += 2
        elif byte == 0x23:
            cursor += 1
            while cursor < end and source[cursor] != 0x0A:
                cursor += 1
            if cursor == end and end < len(source):
                return False
        else:
            return False
    return True


def _simple_path_name(source: bytes, path: dict[str, Any], *, constant: bool) -> str:
    expected = {"ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children"}
    _exact_fields(path, expected)
    if (
        _kind(path) != "Path"
        or path.get("path_is_absolute") is not False
        or path.get("is_struct") is not False
        or path.get("is_abstract") is not False
    ):
        raise ProjectionError("receiver/name Path must be relative and carry no declaration flags")
    segments = _children(path)
    if len(segments) != 1:
        raise ProjectionError("top-level receiver and nominal names must use one unqualified Path segment")
    segment = segments[0]
    segment_fields = {
        "ref", "kind", "span", "name", "path_is_absolute", "is_struct", "is_abstract", "children"
    }
    _exact_fields(segment, segment_fields)
    name = segment.get("name")
    if (
        _kind(segment) != "PathSegment"
        or not isinstance(name, str)
        or segment.get("path_is_absolute") is not False
        or segment.get("is_struct") is not False
        or segment.get("is_abstract") is not False
        or _children(segment)
    ):
        raise ProjectionError("PathSegment is outside the measured simple-name shape")
    path_span = _bounded_span(path, len(source))
    segment_span = _bounded_span(segment, len(source))
    try:
        spelling = name.encode("ascii", errors="strict")
    except UnicodeEncodeError as error:
        raise ProjectionError("this measured profile admits ASCII Path names only") from error
    pattern = _CONSTANT if constant else _IDENTIFIER
    if (
        pattern.fullmatch(spelling) is None
        or path_span != segment_span
        or source[path_span[0] : path_span[1]] != spelling
    ):
        raise ProjectionError("Path name does not match its exact source-owned identifier span")
    return name


def _validate_class_source(source: bytes, raw: dict[str, Any]) -> None:
    required = {
        "ref", "kind", "span", "end_span", "path_is_absolute", "is_struct", "is_abstract", "children"
    }
    _exact_fields(raw, required)
    if (
        _kind(raw) != "ClassDef"
        or raw.get("path_is_absolute") is not False
        or raw.get("is_struct") is not False
        or raw.get("is_abstract") is not False
    ):
        raise ProjectionError("top-level declaration must be an ordinary relative ClassDef")
    children = _children(raw)
    if len(children) != 2 or _kind(children[0]) != "Path" or _kind(children[1]) != "NominalBody":
        raise ProjectionError("measured ClassDef must contain exactly a name Path and NominalBody")
    name_path = children[0]
    _simple_path_name(source, name_path, constant=True)
    class_start, class_end = _bounded_span(raw, len(source))
    name_start, name_end = _bounded_span(name_path, len(source))
    body_start, body_end = _bounded_span(children[1], len(source))
    class_end_start, class_end_end = _bounded_span(raw, len(source), "end_span")
    if (
        not 0 <= class_start < name_start < name_end <= body_start <= body_end
        <= class_end_start < class_end_end <= class_end <= len(source)
        or re.fullmatch(rb"class[ \t]+", source[class_start:name_start]) is None
        or source[class_end_start:class_end_end] != b"end"
        or not _syntax_trivia_only(source, name_end, body_start)
    ):
        raise ProjectionError("ClassDef header/name/body do not follow the measured source-owned layout")


def _validate_receiver_parenthesized_call(source: bytes, raw: dict[str, Any]) -> None:
    required = {
        "ref", "kind", "span", "name", "call_form", "name_span", "path_is_absolute",
        "is_struct", "is_abstract", "children",
    }
    _exact_fields(raw, required, {"visibility"})
    children = _children(raw)
    name = raw.get("name")
    name_span = _bounded_span(raw, len(source), "name_span")
    call_start, call_end = _bounded_span(raw, len(source))
    if (
        _kind(raw) != "Call"
        or raw.get("call_form") != "ReceiverParenthesized"
        or raw.get("path_is_absolute") is not False
        or raw.get("is_struct") is not False
        or raw.get("is_abstract") is not False
        or raw.get("visibility", "Public") != "Public"
        or not isinstance(name, str)
        or not children
    ):
        raise ProjectionError("top-level receiver call is outside the measured Parenthesized receiver form")
    try:
        member_bytes = name.encode("ascii", errors="strict") if isinstance(name, str) else b""
    except UnicodeEncodeError as error:
        raise ProjectionError("this measured profile admits ASCII member names only") from error
    if name in _DEDICATED_SUFFIX_NAMES or _IDENTIFIER.fullmatch(member_bytes) is None:
        raise ProjectionError("top-level receiver call name is not an ordinary identifier member")
    receiver = children[0]
    if _kind(receiver) != "Path":
        raise ProjectionError("top-level receiver must be one unqualified Path")
    _simple_path_name(source, receiver, constant=True)
    receiver_start, receiver_end = _span(receiver)
    name_start, name_end = name_span
    if (
        not call_start <= receiver_start < receiver_end <= name_start < name_end < call_end
        or call_start != receiver_start
        or source[receiver_end:name_start] != b"."
        or source[name_start:name_end] != member_bytes
        or source[name_end : name_end + 1] != b"("
        or source[call_end - 1 : call_end] != b")"
    ):
        raise ProjectionError("receiver call must own its exact Path, dot, member, and parentheses bytes")

    arguments = children[1:]
    if len(arguments) == 0:
        if source[name_end + 1 : call_end - 1] != b"":
            raise ProjectionError("zero-argument receiver call must own an empty adjacent '()' pair")
    elif len(arguments) == 1:
        argument_start, argument_end = _bounded_span(arguments[0], len(source))
        if (
            _kind(arguments[0]) != "NumberLiteral"
            or (argument_start, argument_end) != (name_end + 1, call_end - 1)
        ):
            raise ProjectionError("only the measured single positional NumberLiteral arity control is admitted")
    else:
        raise ProjectionError("receiver call admits zero args plus the single measured arity-control shape")


def _validate_final_expression(source: bytes, raw: dict[str, Any], *, scalar_control: bool) -> None:
    kind = _kind(raw)
    if kind == "Call" and raw.get("call_form") == "ReceiverParenthesized":
        _validate_receiver_parenthesized_call(source, raw)
        if scalar_control:
            raise ProjectionError("scalar parser control cannot contain a Path receiver call")
        return
    if kind == "Call" and raw.get("call_form") == "Operator":
        required = {
            "ref", "kind", "span", "name", "call_form", "path_is_absolute", "is_struct",
            "is_abstract", "children",
        }
        _exact_fields(raw, required, {"name_span", "visibility"})
        children = _children(raw)
        if (
            raw.get("name") != "+"
            or raw.get("path_is_absolute") is not False
            or raw.get("is_struct") is not False
            or raw.get("is_abstract") is not False
            or raw.get("visibility", "Public") != "Public"
            or len(children) != 2
        ):
            raise ProjectionError("only the measured binary '+' final expression shape is admitted")
        if scalar_control:
            if any(_kind(child) != "NumberLiteral" for child in children):
                raise ProjectionError("scalar control admits only the measured NumberLiteral '+' operands")
        elif any(
            _kind(child) != "Call" or child.get("call_form") != "ReceiverParenthesized"
            for child in children
        ):
            raise ProjectionError("nominal '+' admits exactly two measured parenthesized receiver-call operands")
        for child in children:
            _validate_final_expression(source, child, scalar_control=scalar_control)
        return
    if scalar_control and kind == "NumberLiteral":
        return
    raise ProjectionError("final expression is outside the measured receiver-call/scalar-control corridor")


def _check_root(source: bytes, root: dict[str, Any]) -> tuple[str, list[dict[str, Any]]]:
    root_kind = _kind(root)
    if root_kind == "Call":
        # Preserve a narrow parser control only. This selector is not a global
        # restriction on existing ParenthesizedDirect calls or other profiles.
        _validate_final_expression(source, root, scalar_control=True)
        start, end = _bounded_span(root, len(source))
        if not _syntax_trivia_only(source, 0, start) or not _syntax_trivia_only(source, end, len(source)):
            raise ProjectionError("scalar control source outside its root must be syntax trivia")
        return "scalar-control", []

    required = {"ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children"}
    _exact_fields(root, required)
    if (
        root_kind != "Expressions"
        or root.get("path_is_absolute") is not False
        or root.get("is_struct") is not False
        or root.get("is_abstract") is not False
    ):
        raise ProjectionError("top-level mixed root must be an ordinary Expressions node")
    children = _children(root)
    if len(children) < 2 or any(_kind(child) != "ClassDef" for child in children[:-1]):
        raise ProjectionError("top-level mixed root must be one or more ClassDefs followed by one final Call")
    if _kind(children[-1]) != "Call":
        raise ProjectionError("top-level mixed root must end in exactly one Call expression")
    for declaration in children[:-1]:
        _validate_class_source(source, declaration)
    _validate_final_expression(source, children[-1], scalar_control=False)

    root_start, root_end = _bounded_span(root, len(source))
    first_start, first_end = _bounded_span(children[0], len(source))
    last_start, last_end = _bounded_span(children[-1], len(source))
    if (
        root_start != first_start
        or root_end != last_end
        or not _syntax_trivia_only(source, 0, first_start)
        or not _syntax_trivia_only(source, last_end, len(source))
    ):
        raise ProjectionError("Expressions span must cover the first ClassDef through the final Call")
    previous_end = first_end
    for child in children[1:]:
        child_start, child_end = _bounded_span(child, len(source))
        if child_start >= child_end or child_start < previous_end:
            raise ProjectionError("top-level ClassDef/Call children must be ordered and nonoverlapping")
        if not _syntax_trivia_only(source, previous_end, child_start):
            raise ProjectionError("top-level ClassDef/Call children may be separated only by syntax trivia")
        previous_end = child_end
    return "nominal-final-call", children


def project_candidate_tree(
    source: bytes,
    root: dict[str, Any],
    *,
    profile: str | None = None,
) -> dict[str, Any]:
    """Project one candidate tree under the explicit five-row isolated profile."""
    if profile != PROFILE:
        raise ProjectionError(f"explicit profile {PROFILE!r} is required")
    if not isinstance(source, bytes):
        raise ProjectionError("source must be the exact UTF-8 revision bytes")
    if not isinstance(root, dict):
        raise ProjectionError("candidate root must be an object")

    _validate_wire_census(root, len(source))
    mode, children = _check_root(source, root)
    normalizer = _load_base_normalizer()
    projector = normalizer.SourceSpanProjector(
        source,
        def_field_schema=DEF_FIELD_SCHEMA,
        ast_field_schema=AST_FIELD_SCHEMA,
    )
    try:
        if mode == "scalar-control":
            projected = projector.emit(root, context="expression")
        else:
            projector._claim_ref(root)
            projected = projector._expressions(
                [
                    (lambda child=child: projector.emit(
                        child,
                        context="nominal" if _kind(child) == "ClassDef" else "expression",
                    ))
                    for child in children
                ]
            )
            if (projected.start_byte, projected.end_byte) != _span(root):
                raise ProjectionError("projected mixed Expressions span disagrees with its wire root")
    except normalizer.ProjectionError as error:
        raise ProjectionError(str(error)) from error

    candidate_refs = sorted(projector.seen_refs)
    if candidate_refs != list(range(len(candidate_refs))):
        raise ProjectionError("candidate references must be unique and dense from zero")
    return {
        "ast": projected.node,
        "projected_node_count": projector.next_id,
        "derived": projector.derived,
        "candidate_refs_seen": len(candidate_refs),
        "candidate_ref_ids": candidate_refs,
    }
