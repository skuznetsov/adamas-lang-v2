"""Source-bound transport validation for the closed V5 TypeAlias node.

This follows parser admission, not the narrower selected Pin-projection
profile. In particular it accepts parser-owned horizontal trivia, complete
syntax trivia around union pipes, and Unicode constant paths. It validates
represented TypeAlias nodes; source-declaration completeness is established
later by exact candidate-to-Pin normalization, not by this helper.
"""
from __future__ import annotations

import importlib.util
from pathlib import Path
import sys
from typing import Any


class TypeAliasWireError(ValueError):
    """A transported TypeAlias violates its source, shape, or owner contract."""


_NEUTRAL: dict[str, Any] = {
    "name": None,
    "value": None,
    "call_form": None,
    "name_span": None,
    "path_is_absolute": False,
    "is_struct": False,
    "is_abstract": False,
    "visibility": None,
    "end_span": None,
    "integer_literal": None,
    "header_span": None,
    "block_parameters": [],
}


def _fail(message: str) -> None:
    raise TypeAliasWireError(message)


def _neutral(node: dict[str, Any], *, name: bool = False, except_fields: tuple[str, ...] = ()) -> None:
    for field, expected in _NEUTRAL.items():
        if (name and field == "name") or field in except_fields:
            continue
        if node.get(field) != expected:
            _fail(f"{node.get('kind')} carries unrelated {field} metadata")


def _identifier_boundary_byte(byte: int) -> bool:
    return byte >= 0x80 or byte == 0x5F or 0x30 <= byte <= 0x39 or 0x41 <= byte <= 0x5A or 0x61 <= byte <= 0x7A


def _load_constant_path_unicode_prefix():
    module_name = "_adamas_type_alias_constant_path_unicode_prefix"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    helper_path = Path(__file__).with_name("constant_path_unicode_prefix.py")
    spec = importlib.util.spec_from_file_location(module_name, helper_path)
    if spec is None or spec.loader is None:
        _fail("the pinned Crystal Unicode constant-prefix table cannot be loaded")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(module_name, None)
        raise
    if not callable(getattr(module, "valid_constant_prefix", None)):
        sys.modules.pop(module_name, None)
        _fail("the pinned Crystal Unicode constant-prefix table has no predicate")
    return module


def _constant_segment(name: str) -> bool:
    if not name or not _load_constant_path_unicode_prefix().valid_constant_prefix(ord(name[0])):
        return False
    for char in name[1:]:
        codepoint = ord(char)
        if codepoint > 0x9F:
            continue
        if char == "_" or "A" <= char <= "Z" or "a" <= char <= "z" or "0" <= char <= "9":
            continue
        return False
    return True


def _skip_horizontal(source: bytes, start: int, finish: int) -> int | None:
    if start > finish:
        return None
    cursor = start
    while cursor < finish and source[cursor] in (0x20, 0x09):
        cursor += 1
    return cursor


def _skip_complete_syntax_trivia(source: bytes, start: int, finish: int) -> int | None:
    """Mirror SyntaxSourceLayout's complete, non-semicolon trivia corridor."""
    if start > finish:
        return None
    cursor = start
    while cursor < finish:
        byte = source[cursor]
        if byte in (0x20, 0x09, 0x0A):
            cursor += 1
        elif byte == 0x0D:
            if cursor + 1 >= finish or source[cursor + 1] != 0x0A:
                return cursor
            cursor += 2
        elif byte == 0x23:
            cursor += 1
            while cursor < finish and source[cursor] != 0x0A:
                cursor += 1
            if cursor == finish:
                return None
        else:
            return cursor
    return cursor


def _source_range(spans: list[tuple[int, int]], index: int, source: bytes, label: str) -> tuple[int, int]:
    if not 0 <= index < len(spans):
        _fail(f"{label} references a node outside the arena")
    start, end = spans[index]
    if type(start) is not int or type(end) is not int or not 0 <= start <= end <= len(source):
        _fail(f"{label} has an invalid source range")
    return start, end


def _path(
    index: int,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    spans: list[tuple[int, int]],
    source: bytes,
    *,
    one_unqualified_segment: bool = False,
) -> None:
    if not 0 <= index < len(nodes) or nodes[index].get("kind") != "Path":
        _fail("TypeAlias name and admitted RHS arms must be Path nodes")
    node = nodes[index]
    _neutral(node, except_fields=("path_is_absolute",))
    if type(node.get("path_is_absolute")) is not bool:
        _fail("Path absolute flag must be an explicit boolean")
    absolute = node.get("path_is_absolute")
    segments = child_slots[index]
    if not segments or (one_unqualified_segment and (absolute is not False or len(segments) != 1)):
        _fail("TypeAlias name must be one unqualified Path segment" if one_unqualified_segment else "Path must own at least one segment")
    start, end = _source_range(spans, index, source, "Path")
    cursor = start
    if absolute:
        if source[cursor:cursor + 2] != b"::":
            _fail("absolute Path must own its leading `::` token")
        cursor += 2
        next_start = _source_range(spans, segments[0], source, "Path segment")[0]
        after_prefix = _skip_horizontal(source, cursor, next_start)
        if after_prefix != next_start:
            _fail("absolute Path prefix may be followed only by horizontal trivia")
        cursor = next_start

    previous_end: int | None = None
    for position, segment_index in enumerate(segments):
        if not 0 <= segment_index < len(nodes):
            _fail("Path child references a node outside the arena")
        segment = nodes[segment_index]
        if segment.get("kind") != "PathSegment" or child_slots[segment_index]:
            _fail("Path children must be leaf PathSegment nodes")
        _neutral(segment, name=True)
        if segment.get("path_is_absolute") is not False:
            _fail("PathSegment carries an absolute-path flag")
        name = segment.get("name")
        if type(name) is not str or not _constant_segment(name):
            _fail("PathSegment name is outside parser constant-segment admission")
        try:
            spelling = name.encode("utf-8", "strict")
        except UnicodeEncodeError:
            _fail("PathSegment name contains an invalid Unicode scalar")
        seg_start, seg_end = _source_range(spans, segment_index, source, "PathSegment")
        if seg_end - seg_start != len(spelling) or source[seg_start:seg_end] != spelling:
            _fail("PathSegment span must own its exact UTF-8 source spelling")
        if position == 0:
            if seg_start != cursor:
                _fail("Path must begin at its first ordered PathSegment")
        else:
            assert previous_end is not None
            if source[previous_end:previous_end + 2] != b"::":
                _fail("Path segments must be separated by exact `::` bytes")
            separator_end = previous_end + 2
            after_separator = _skip_horizontal(source, separator_end, seg_start)
            if after_separator != seg_start:
                _fail("Path separator may be followed only by horizontal trivia")
        previous_end = seg_end
    if previous_end != end:
        _fail("Path span must end at its final ordered PathSegment")


def _validate_alias(
    index: int,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    parents: list[int | None],
    spans: list[tuple[int, int]],
    source: bytes,
) -> None:
    alias = nodes[index]
    _neutral(alias)
    children = child_slots[index]
    if len(children) != 2:
        _fail("TypeAlias must own exactly ordered [name Path, value Path|UnionType] children")
    name_index, value_index = children
    _path(name_index, nodes, child_slots, spans, source, one_unqualified_segment=True)

    body_index = parents[index]
    if body_index is None or nodes[body_index].get("kind") != "NominalBody":
        _fail("TypeAlias must be a direct child of NominalBody")
    module_index = parents[body_index]
    if module_index is None or nodes[module_index].get("kind") != "ModuleDef":
        _fail("TypeAlias NominalBody must belong directly to ModuleDef")
    if not child_slots[module_index] or child_slots[module_index][-1] != body_index:
        _fail("TypeAlias NominalBody must be the final direct ModuleDef child")

    start, end = _source_range(spans, index, source, "TypeAlias")
    name_start, name_end = _source_range(spans, name_index, source, "TypeAlias name")
    value_start, value_end = _source_range(spans, value_index, source, "TypeAlias value")
    keyword_end = start + len(b"alias")
    if source[start:keyword_end] != b"alias" or (start and (_identifier_boundary_byte(source[start - 1]) or source[start - 1] in (0x21, 0x3F))):
        _fail("TypeAlias span must begin at the exact `alias` keyword")
    name_gap = _skip_horizontal(source, keyword_end, name_start)
    if name_gap != name_start or name_start <= keyword_end:
        _fail("TypeAlias keyword/name corridor admits horizontal trivia only")
    equals = _skip_horizontal(source, name_end, value_start)
    if equals is None or equals >= value_start or source[equals:equals + 1] != b"=":
        _fail("TypeAlias assignment corridor must contain one exact `=` token")
    if source[equals + 1:equals + 2] in (b"=", b">", b"~"):
        _fail("TypeAlias assignment token cannot be `==`, `=>`, or `=~`")
    value_gap = _skip_horizontal(source, equals + 1, value_start)
    if value_gap != value_start or end != value_end:
        _fail("TypeAlias span/corridors must own `alias Name = RHS`")

    value_kind = nodes[value_index].get("kind")
    if value_kind == "Path":
        _path(value_index, nodes, child_slots, spans, source)
        return
    if value_kind != "UnionType":
        _fail("TypeAlias RHS admits only Path or flat Path-arm UnionType")
    union = nodes[value_index]
    _neutral(union)
    arms = child_slots[value_index]
    if len(arms) < 2:
        _fail("TypeAlias UnionType requires at least two ordered Path arms")
    for arm_index in arms:
        _path(arm_index, nodes, child_slots, spans, source)
    if (value_start, value_end) != (_source_range(spans, arms[0], source, "first union arm")[0],
                                     _source_range(spans, arms[-1], source, "last union arm")[1]):
        _fail("flat UnionType span must cover exactly its first through last Path arm")
    for left, right in zip(arms, arms[1:]):
        _, left_end = _source_range(spans, left, source, "union arm")
        right_start, _ = _source_range(spans, right, source, "union arm")
        pipe = _skip_complete_syntax_trivia(source, left_end, right_start)
        if pipe is None or pipe >= right_start or source[pipe:pipe + 1] != b"|":
            _fail("flat TypeAlias union requires one pipe separated by complete syntax trivia")
        if source[pipe + 1:pipe + 2] == b"|":
            _fail("TypeAlias union delimiter cannot be `||`")
        if _skip_complete_syntax_trivia(source, pipe + 1, right_start) != right_start:
            _fail("TypeAlias union pipe may be surrounded only by complete syntax trivia")


def validate_type_alias_wire(
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    spans: list[tuple[int, int]],
    source_bytes: bytes,
) -> None:
    """Validate every represented TypeAlias after generic wire topology checks."""
    if type(source_bytes) is not bytes or not (len(nodes) == len(child_slots) == len(spans)):
        _fail("TypeAlias validation inputs have inconsistent types or counts")
    parents: list[int | None] = [None] * len(nodes)
    for parent_index, children in enumerate(child_slots):
        for child_index in children:
            if type(child_index) is not int or not 0 <= child_index < len(nodes) or parents[child_index] is not None:
                _fail("TypeAlias validation received invalid parent topology")
            parents[child_index] = parent_index
    for index, node in enumerate(nodes):
        if node.get("kind") == "TypeAlias":
            _validate_alias(index, nodes, child_slots, parents, spans, source_bytes)
