#!/usr/bin/env python3
"""Project the measured private/protected abstract nominal declaration slice.

This is a narrow adapter over the shared SourceSpan projector. It authenticates
the declaration syntax that the shared emitter intentionally does not model;
it does not widen the shared projector or claim general Crystal compatibility.
"""

from __future__ import annotations

import importlib.util
from pathlib import Path
import re
import sys
from typing import Any


PROFILE = "private-abstract-nominal-projection-v1"
NORMALIZER_PATH = Path(__file__).with_name("source_span_pin_normalizer.py")


def _load_normalizer() -> Any:
    name = "_adamas_private_abstract_shared_normalizer"
    module = sys.modules.get(name)
    if module is not None:
        return module
    spec = importlib.util.spec_from_file_location(name, NORMALIZER_PATH)
    if spec is None or spec.loader is None:
        raise RuntimeError("cannot load the shared SourceSpan projector")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(name, None)
        raise
    return module


_normalizer = _load_normalizer()
ProjectionError = _normalizer.ProjectionError


def _walk_refs(root: dict[str, Any]) -> list[int]:
    refs: list[int] = []
    pending = [root]
    while pending:
        node = pending.pop()
        if not isinstance(node, dict):
            raise ProjectionError("candidate declaration child must be an object")
        ref = node.get("ref")
        if type(ref) is not int or ref < 0:
            raise ProjectionError("candidate declaration node requires a non-negative ref")
        refs.append(ref)
        children = node.get("children")
        if not isinstance(children, list) or any(not isinstance(child, dict) for child in children):
            raise ProjectionError(f"{node.get('kind')} children must be an ordered list")
        pending.extend(reversed(children))
    if len(refs) != len(set(refs)):
        raise ProjectionError("candidate declaration refs must be unique")
    if sorted(refs) != list(range(len(refs))):
        raise ProjectionError("candidate declaration refs must be dense from zero")
    return refs


class PrivateAbstractProjector(_normalizer.SourceSpanProjector):
    """Shared projector with one source-authenticated abstract-ClassDef branch."""

    _CLASS_FIELDS = {
        "ref", "kind", "span", "end_span", "path_is_absolute", "is_struct", "is_abstract", "children",
    }
    _WRAPPER_FIELDS = {
        "ref", "kind", "span", "visibility", "path_is_absolute", "is_struct", "is_abstract", "children",
    }
    _PATH_FIELDS = {"ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children"}
    _SEGMENT_FIELDS = _PATH_FIELDS | {"name"}
    _TYPE_LIST_FIELDS = _PATH_FIELDS
    _TYPE_PARAM_FIELDS = _PATH_FIELDS | {"name"}

    def __init__(self, *args: Any, **kwargs: Any) -> None:
        super().__init__(*args, **kwargs)
        # A visibility wrapper is the only measured reason an abstract keyword
        # may begin after non-indentation bytes on its line.
        self._visibility_owned_abstract_refs: set[int] = set()

    def emit(
        self,
        raw: dict[str, Any],
        *,
        context: str = "expression",
        case_control_scope: bool = False,
    ) -> Any:
        if not isinstance(raw, dict):
            return super().emit(raw, context=context, case_control_scope=case_control_scope)
        kind = raw.get("kind")
        if kind == "ClassDef":
            if raw.get("is_abstract") is True:
                return self._emit_measured_abstract_class(raw, context=context)
            start, _end = self._span(raw)
            if self._keyword_at(start, b"abstract"):
                raise ProjectionError("ClassDef abstract flag disagrees with its source-owned keyword")
        elif kind == "VisibilityModifier":
            children = self._children(raw)
            if len(children) == 1 and children[0].get("kind") == "ClassDef" and children[0].get("is_abstract") is True:
                self._validate_visibility_abstract(raw, children[0])
        return super().emit(raw, context=context, case_control_scope=case_control_scope)

    def _keyword_at(self, offset: int, keyword: bytes) -> bool:
        end = offset + len(keyword)
        if offset < 0 or end > len(self.source) or self.source[offset:end] != keyword:
            return False
        if offset > 0 and self._identifier_byte(self.source[offset - 1]):
            return False
        if end < len(self.source) and self._identifier_byte(self.source[end]):
            return False
        return True

    @staticmethod
    def _identifier_byte(byte: int) -> bool:
        return (
            byte >= 0x80 or byte == 0x5F or byte in (0x21, 0x3F) or
            0x30 <= byte <= 0x39 or 0x41 <= byte <= 0x5A or 0x61 <= byte <= 0x7A
        )

    def _line_prefix_is_indent(self, offset: int) -> bool:
        line_start = max(self.source.rfind(b"\n", 0, offset), self.source.rfind(b"\r", 0, offset)) + 1
        return all(byte in (0x20, 0x09) for byte in self.source[line_start:offset])

    def _keyword_end(self, offset: int, keyword: bytes, label: str) -> int:
        if not self._keyword_at(offset, keyword):
            raise ProjectionError(f"abstract ClassDef {label} is not an exact source keyword")
        return offset + len(keyword)

    @staticmethod
    def _only_horizontal(data: bytes) -> bool:
        return bool(data) and all(byte in (0x20, 0x09) for byte in data)

    def _after_abstract_before_class(self, start: int, end: int) -> int:
        """Return the first token after measured trivia, excluding separators."""
        cursor = start
        while cursor < end:
            byte = self.source[cursor]
            if byte in (0x20, 0x09, 0x0A):
                cursor += 1
            elif byte == 0x0D and cursor + 1 < end and self.source[cursor + 1] == 0x0A:
                cursor += 2
            elif byte == 0x23:
                newline = self.source.find(b"\n", cursor + 1, end)
                if newline < 0:
                    return -1
                cursor = newline + 1
            else:
                return cursor
        return cursor

    def _empty_body_gap(self, start: int, end: int) -> bool:
        """Only measured blank body lines may precede the owned `end` token."""
        if not 0 <= start <= end <= len(self.source):
            return False
        cursor = start
        while cursor < end:
            byte = self.source[cursor]
            if byte in (0x20, 0x09, 0x0A):
                cursor += 1
            elif byte == 0x0D and cursor + 1 < end and self.source[cursor + 1] == 0x0A:
                cursor += 2
            else:
                return False
        return True

    def _validate_visibility_abstract(self, wrapper: dict[str, Any], class_node: dict[str, Any]) -> None:
        if set(wrapper) != self._WRAPPER_FIELDS:
            raise ProjectionError("abstract visibility wrapper has unrelated metadata")
        if (wrapper.get("path_is_absolute") is not False or wrapper.get("is_struct") is not False or
                wrapper.get("is_abstract") is not False):
            raise ProjectionError("abstract visibility wrapper flags are not source-authentic")
        visibility = wrapper.get("visibility")
        keyword = {"Private": b"private", "Protected": b"protected"}.get(visibility)
        if keyword is None:
            raise ProjectionError("abstract visibility wrapper must be private or protected")
        wrapper_start, wrapper_end = self._span(wrapper)
        class_start, class_end = self._span(class_node)
        if not self._line_prefix_is_indent(wrapper_start) or not self._keyword_at(wrapper_start, keyword):
            raise ProjectionError("visibility wrapper must own its exact line-initial keyword")
        modifier_end = wrapper_start + len(keyword)
        if not self._only_horizontal(self.source[modifier_end:class_start]):
            raise ProjectionError("visibility-to-abstract boundary must be horizontal whitespace")
        abstract_end = self._keyword_end(class_start, b"abstract", "abstract")
        class_keyword = self._after_abstract_before_class(abstract_end, len(self.source))
        if class_keyword < 0 or not self._keyword_at(class_keyword, b"class"):
            raise ProjectionError("visibility-wrapped abstract declaration requires its exact class keyword")
        if wrapper_end != class_end:
            raise ProjectionError("visibility wrapper must end with its abstract ClassDef")
        ref = class_node.get("ref")
        if type(ref) is not int or ref < 0:
            raise ProjectionError("visibility-wrapped abstract ClassDef requires a source-owned ref")
        self._visibility_owned_abstract_refs.add(ref)

    def _path_name(self, raw: dict[str, Any], *, label: str) -> tuple[str, tuple[int, int]]:
        if set(raw) != self._PATH_FIELDS or raw.get("kind") != "Path":
            raise ProjectionError(f"abstract ClassDef {label} must be a plain source-owned Path")
        if (raw.get("path_is_absolute") is not False or raw.get("is_struct") is not False or
                raw.get("is_abstract") is not False):
            raise ProjectionError(f"abstract ClassDef {label} Path has unrelated flags")
        path_span = self._span(raw)
        segments = self._children(raw)
        if len(segments) != 1 or set(segments[0]) != self._SEGMENT_FIELDS:
            raise ProjectionError(f"abstract ClassDef {label} must use one simple PathSegment")
        segment = segments[0]
        if (segment.get("kind") != "PathSegment" or segment.get("path_is_absolute") is not False or
                segment.get("is_struct") is not False or segment.get("is_abstract") is not False or
                self._children(segment)):
            raise ProjectionError(f"abstract ClassDef {label} PathSegment has unrelated structure")
        segment_span = self._span(segment)
        name = segment.get("name")
        if not isinstance(name, str) or re.fullmatch(r"[A-Z][A-Za-z0-9_]*", name) is None:
            raise ProjectionError(f"abstract ClassDef {label} name is outside the measured constant-name slice")
        encoded = name.encode("ascii")
        if path_span != segment_span or self.source[segment_span[0]:segment_span[1]] != encoded:
            raise ProjectionError(f"abstract ClassDef {label} name does not match its source-owned span")
        return name, segment_span

    def _claim_single_type_parameter(self, raw: dict[str, Any], name_span: tuple[int, int]) -> str:
        if set(raw) != self._TYPE_LIST_FIELDS or raw.get("kind") != "TypeParameterList":
            raise ProjectionError("abstract ClassDef generic parameters require one exact TypeParameterList")
        if (raw.get("path_is_absolute") is not False or raw.get("is_struct") is not False or
                raw.get("is_abstract") is not False):
            raise ProjectionError("abstract ClassDef TypeParameterList flags are not source-authentic")
        list_span = self._span(raw)
        params = self._children(raw)
        if len(params) != 1 or set(params[0]) != self._TYPE_PARAM_FIELDS:
            raise ProjectionError("abstract ClassDef admits exactly one unsplatted type parameter")
        parameter = params[0]
        parameter_span = self._span(parameter)
        if (parameter.get("kind") != "TypeParameter" or parameter.get("name") != "T" or
                parameter.get("path_is_absolute") is not False or parameter.get("is_struct") is not False or
                parameter.get("is_abstract") is not False or self._children(parameter)):
            raise ProjectionError("abstract ClassDef type parameter is outside the measured T-only form")
        if (list_span[0] != name_span[1] or list_span[1] - list_span[0] != 3 or
                self.source[list_span[0]:list_span[1]] != b"(T)" or
                parameter_span != (list_span[0] + 1, list_span[1] - 1) or
                self.source[parameter_span[0]:parameter_span[1]] != b"T"):
            raise ProjectionError("abstract ClassDef TypeParameterList is not adjacent source-owned `(T)`")
        self._claim_ref(raw)
        self._claim_ref(parameter)
        return "T"

    def _emit_measured_abstract_class(self, raw: dict[str, Any], *, context: str) -> Any:
        if context not in {"nominal", "nominal-root"}:
            raise ProjectionError("abstract ClassDef is only admitted in a nominal declaration slot")
        if set(raw) != self._CLASS_FIELDS or raw.get("path_is_absolute") is not False:
            raise ProjectionError("abstract ClassDef carries unrelated metadata or an absolute path")
        if raw.get("is_struct") is not False or raw.get("is_abstract") is not True:
            raise ProjectionError("abstract ClassDef flags do not match the source-owned abstract declaration")

        span = self._span(raw)
        children = self._children(raw)
        if len(children) not in {2, 3} or children[0].get("kind") != "Path" or children[-1].get("kind") != "NominalBody":
            raise ProjectionError("abstract ClassDef has an unsupported measured child layout")
        class_start, class_end = span
        ref = raw.get("ref")
        if type(ref) is not int or ref < 0:
            raise ProjectionError("abstract ClassDef requires a non-negative arena ref")
        wrapper_authorized = ref in self._visibility_owned_abstract_refs
        if (raw.get("ref") not in self._visibility_owned_abstract_refs and
                not self._line_prefix_is_indent(class_start)):
            raise ProjectionError("abstract keyword must begin a declaration line after indentation")
        abstract_end = self._keyword_end(class_start, b"abstract", "abstract")
        class_start_kw = self._after_abstract_before_class(abstract_end, self._span(children[0])[0])
        if (class_start_kw < 0 or class_start_kw == abstract_end or
                class_start_kw >= self._span(children[0])[0]):
            raise ProjectionError("abstract ClassDef requires measured whitespace/comment before class")
        class_end_kw = self._keyword_end(class_start_kw, b"class", "class")
        name, name_span = self._path_name(children[0], label="class")
        if not self._only_horizontal(self.source[class_end_kw:name_span[0]]):
            raise ProjectionError("class keyword must be followed by horizontal whitespace and its name")

        type_vars: list[str] | None = None
        superclass: dict[str, Any] | None = None
        if len(children) == 3 and children[1].get("kind") == "TypeParameterList":
            type_vars = [self._claim_single_type_parameter(children[1], name_span)]
            header_end = self._span(children[1])[1]
        elif len(children) == 3 and children[1].get("kind") == "Path":
            superclass = children[1]
            _super_name, super_span = self._path_name(superclass, label="superclass")
            between = self.source[name_span[1]:super_span[0]]
            if re.fullmatch(rb"[ \t]+<[ \t]+", between) is None:
                raise ProjectionError("abstract ClassDef superclass must follow the measured `Name < Parent` header")
            header_end = super_span[1]
        elif len(children) == 2:
            header_end = name_span[1]
        else:
            raise ProjectionError("abstract ClassDef generic/superclass order is outside the measured layouts")

        body = children[-1]
        body_span = self._span(body)
        if set(body) != self._PATH_FIELDS or body.get("kind") != "NominalBody" or self._children(body):
            raise ProjectionError("abstract ClassDef body must be the measured empty NominalBody")
        if (body.get("path_is_absolute") is not False or body.get("is_struct") is not False or
                body.get("is_abstract") is not False):
            raise ProjectionError("abstract ClassDef NominalBody flags are not source-authentic")
        end_span = self._span(raw, "end_span")
        if body_span != (end_span[0], end_span[0]):
            raise ProjectionError("abstract ClassDef body point must anchor the owned closing end")
        if not self._empty_body_gap(header_end, end_span[0]):
            raise ProjectionError("abstract ClassDef body contains unmeasured content before end")
        self._call_block_declaration_end(raw, span)
        if class_end != end_span[1]:
            raise ProjectionError("abstract ClassDef span must end at its exact source-owned end token")

        self._claim_ref(raw)
        fields = {
            "type_vars": type_vars,
            "splat_index": None,
            "abstract": True,
            "struct": False,
            "visibility": "Public",
            "has_doc": False,
        }
        edges = [("name", lambda: self.emit(children[0], context="type"))]
        if superclass is not None:
            edges.append(("superclass", lambda: self.emit(superclass, context="type")))
        edges.append(("body", lambda: self._nominal_body(body)))
        projected = self._make("Crystal::ClassDef", span, fields, name_span=name_span, children=edges)
        if wrapper_authorized:
            # The wrapper authorization applies only to this exact direct child
            # emission. It cannot authorize another node that reuses the ref.
            self._visibility_owned_abstract_refs.remove(ref)
        return projected

    def project(self, root: dict[str, Any]) -> dict[str, Any]:
        refs = _walk_refs(root)
        result = super().project(root)
        if self._visibility_owned_abstract_refs:
            raise ProjectionError("visibility-to-abstract authorization was not consumed by its exact child")
        if result["candidate_ref_ids"] != sorted(refs) or result["candidate_refs_seen"] != len(refs):
            raise ProjectionError("abstract nominal projection did not consume every dense source node ref")
        return result


def project_candidate_tree(
    source: bytes,
    root: dict[str, Any],
    *,
    private_abstract_nominal_schema: str | None = None,
    def_field_schema: str = "call-block-full-ast-v1",
    ast_field_schema: str = "generic-types-v2",
) -> dict[str, Any]:
    """Project one tree under the exact private-abstract nominal selector."""
    if private_abstract_nominal_schema != PROFILE:
        raise ProjectionError(f"unknown private abstract nominal projection schema: {private_abstract_nominal_schema}")
    if def_field_schema != "call-block-full-ast-v1" or ast_field_schema != "generic-types-v2":
        raise ProjectionError("private abstract nominal projection requires call-block-full-ast-v1/generic-types-v2")
    return PrivateAbstractProjector(
        source,
        def_field_schema=def_field_schema,
        ast_field_schema=ast_field_schema,
    ).project(root)
