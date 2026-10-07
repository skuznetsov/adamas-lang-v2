"""Source-authenticated owner proofs for visibility-wrapped receiver-free Defs.

This module does not project parameters or method bodies.  It proves only the
nominal owner corridor used by the opt-in multiline-signature profile; the
ordinary Def projector remains responsible for the admitted parameter slots.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any


SCHEMA = "visibility-multiline-signature-v1"
PROFILE = "visibility-multiline-signature-full-ast-v1"
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"
UNION_SCHEMA = "union-type-v1"
IVAR_GENERIC_PARAMETER_SCHEMA = "method-ivar-generic-parameter-v1"

_NODE_FIELDS = frozenset({
    "ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children",
})
_DECLARATION_FIELDS = _NODE_FIELDS | {"end_span"}
_VISIBILITY_FIELDS = _NODE_FIELDS | {"visibility"}
_METHOD_FIELDS = _NODE_FIELDS | {"name", "name_span", "end_span"}
_OTHER_OWNER_SELECTORS = (
    "case_schema", "case_control_schema", "property_schema", "nominal_constant_schema",
    "method_ivar_assignment_schema", "index_read_schema", "visibility_receiver_method_schema",
    "visibility_receiver_class_variable_schema", "shorthand_block_schema", "block_parameter_schema",
    "block_ast_schema", "index_write_schema", "source_root_require_prefix_schema",
    "nominal_if_else_schema", "unary_not_schema",
)


class VisibilityMultilineSignatureProjectionError(ValueError):
    """The candidate tree is outside the exact visibility-owner corridor."""


def _fail(message: str) -> None:
    raise VisibilityMultilineSignatureProjectionError(message)


def _kind(node: Any) -> str | None:
    return node.get("kind") if isinstance(node, dict) else None


def _source(projector: Any) -> bytes:
    source = getattr(projector, "source", None)
    if type(source) is not bytes:
        _fail("visibility multiline signature requires an immutable byte source")
    return source


def _span(source: bytes, node: dict[str, Any], field: str = "span") -> tuple[int, int]:
    value = node.get(field)
    if (
        not isinstance(value, list) or len(value) != 2 or
        any(type(part) is not int for part in value)
    ):
        _fail(f"{node.get('kind')} requires an exact half-open {field}")
    start, end = value
    if start < 0 or end < start or end > len(source):
        _fail(f"{node.get('kind')} has an out-of-source {field}")
    return start, end


def _children(node: dict[str, Any]) -> list[dict[str, Any]]:
    children = node.get("children")
    if not isinstance(children, list) or any(not isinstance(child, dict) for child in children):
        _fail(f"{node.get('kind')} children must be an ordered node list")
    return children


def _identifier_byte(value: int) -> bool:
    return (
        value >= 0x80 or value in (0x21, 0x3F, 0x5F) or
        0x30 <= value <= 0x39 or 0x41 <= value <= 0x5A or 0x61 <= value <= 0x7A
    )


def _keyword(source: bytes, start: int, spelling: bytes, label: str) -> int:
    end = start + len(spelling)
    if (
        start < 0 or end > len(source) or source[start:end] != spelling or
        (start > 0 and _identifier_byte(source[start - 1])) or
        (end < len(source) and _identifier_byte(source[end]))
    ):
        _fail(f"{label} must own its exact source token")
    return end


def _horizontal_gap(source: bytes, start: int, end: int, label: str, *, nonempty: bool = False) -> None:
    if start < 0 or end < start or end > len(source):
        _fail(f"{label} has invalid source boundaries")
    gap = source[start:end]
    if nonempty and not gap:
        _fail(f"{label} requires nonempty horizontal separation")
    if any(byte not in (0x20, 0x09) for byte in gap):
        _fail(f"{label} must contain horizontal whitespace only")


def _strict_false_node(node: dict[str, Any], fields: frozenset[str], label: str) -> None:
    if set(node) != fields:
        _fail(f"{label} carries unrelated or missing candidate fields")
    if any(node.get(flag) is not False for flag in ("path_is_absolute", "is_struct", "is_abstract")):
        _fail(f"{label} carries unrelated declaration flags")


def _validate_selector(projector: Any, *, selector: str, profile: str) -> bytes:
    if selector != SCHEMA or profile != PROFILE:
        _fail("visibility-wrapped multiline signature requires its exact selector and profile")
    source = _source(projector)
    if (
        getattr(projector, "visibility_multiline_signature_schema", None) != SCHEMA or
        getattr(projector, "def_field_schema", None) != DEF_SCHEMA or
        getattr(projector, "ast_field_schema", None) != AST_SCHEMA
    ):
        _fail("visibility multiline signature requires call-block-full-ast-v1/generic-types-v2")
    if getattr(projector, "union_type_schema", None) not in {None, UNION_SCHEMA}:
        _fail("visibility multiline signature has an unsupported union type selector")
    if getattr(projector, "method_ivar_generic_parameter_schema", None) not in {
        None, IVAR_GENERIC_PARAMETER_SCHEMA,
    }:
        _fail("visibility multiline signature has an unsupported instance-variable parameter selector")
    for name in _OTHER_OWNER_SELECTORS:
        if getattr(projector, name, None) is not None:
            _fail(f"visibility multiline signature cannot compose with {name}")
    return source


def _validate_declaration(source: bytes, declaration: dict[str, Any]) -> tuple[dict[str, Any], dict[str, Any]]:
    kind = _kind(declaration)
    if kind not in {"ClassDef", "ModuleDef"}:
        _fail("visibility method owner must be a ClassDef or ModuleDef")
    if set(declaration) != _DECLARATION_FIELDS:
        _fail(f"{kind} carries unrelated or missing candidate fields")
    if declaration.get("path_is_absolute") is not False:
        _fail(f"{kind} path flag is outside the call-block full-AST profile")
    children = _children(declaration)
    if len(children) != 2 or [_kind(child) for child in children] != ["Path", "NominalBody"]:
        _fail(f"{kind} must own exactly [Path, NominalBody]")
    path, body = children
    if set(path) != _NODE_FIELDS:
        _fail("nominal owner Path carries unrelated or missing candidate fields")
    # Path is the only declaration child whose path flag may be true.
    if type(path.get("path_is_absolute")) is not bool or path.get("is_struct") is not False or path.get("is_abstract") is not False:
        _fail("nominal owner Path carries invalid path/declaration flags")
    _strict_false_node(body, _NODE_FIELDS, "NominalBody")
    start, end = _span(source, declaration)
    end_start, end_end = _span(source, declaration, "end_span")
    if end_start >= end_end or end_end != end or source[end_start:end_end] != b"end":
        _fail(f"{kind} must end at its exact source-owned end keyword")
    _keyword(source, end_start, b"end", f"{kind} end")
    if not start < end_start:
        _fail(f"{kind} has an empty source extent")
    if kind == "ModuleDef":
        if declaration.get("is_struct") is not False or declaration.get("is_abstract") is not False:
            _fail("ModuleDef cannot carry struct or abstract flags")
        opening_end = _keyword(source, start, b"module", "ModuleDef declaration")
    else:
        is_struct = declaration.get("is_struct")
        is_abstract = declaration.get("is_abstract")
        if type(is_struct) is not bool or type(is_abstract) is not bool or (is_struct and is_abstract):
            _fail("ClassDef flags are outside generic-types-v2")
        if is_struct:
            opening_end = _keyword(source, start, b"struct", "struct ClassDef declaration")
        elif is_abstract:
            abstract_end = _keyword(source, start, b"abstract", "abstract ClassDef declaration")
            # Match the parser's complete-syntax-trivia rule between abstract
            # and class. This scan is local to the declaration prefix; it does
            # not lex or infer any later syntax.
            class_start = _skip_complete_trivia(source, abstract_end, end_start)
            opening_end = _keyword(source, class_start, b"class", "abstract ClassDef declaration")
        else:
            opening_end = _keyword(source, start, b"class", "ClassDef declaration")

    path_start, path_end = _span(source, path)
    body_start, body_end = _span(source, body)
    if not (start <= opening_end <= path_start <= path_end <= body_start <= body_end <= end_start < end):
        _fail(f"{kind} path and NominalBody must be ordered inside the authored declaration")
    if _skip_horizontal_and_comments(source, opening_end, path_start) != path_start:
        _fail(f"{kind} opening token must be followed by horizontal/comment trivia before its path")
    if _skip_declaration_separators(source, path_end, body_start) != body_start:
        _fail(f"{kind} path must be followed by valid declaration separators before its NominalBody")
    _validate_declaration_path(source, path)
    _validate_nominal_body_members(source, body)
    return path, body


def _skip_complete_trivia(source: bytes, start: int, limit: int) -> int:
    """Skip complete SyntaxSourceLayout trivia (no semicolon or bare CR)."""
    cursor = start
    while cursor < limit:
        byte = source[cursor]
        if byte in (0x20, 0x09, 0x0A):
            cursor += 1
            continue
        if byte == 0x0D:
            if cursor + 1 >= limit or source[cursor + 1] != 0x0A:
                _fail("abstract/class separation must use CRLF, not a bare carriage return")
            cursor += 2
            continue
        if byte == ord("#"):
            newline = source.find(b"\n", cursor + 1, limit)
            if newline < 0:
                _fail("abstract/class separation requires a terminated comment")
            cursor = newline + 1
            continue
        break
    return cursor


def _skip_horizontal_and_comments(source: bytes, start: int, limit: int) -> int:
    """Mirror TokenCursor#skip_horizontal_and_comments without consuming LF."""
    cursor = start
    while cursor < limit:
        byte = source[cursor]
        if byte in (0x20, 0x09):
            cursor += 1
        elif byte == ord("#"):
            newline = source.find(b"\n", cursor + 1, limit)
            if newline < 0:
                _fail("declaration keyword comment must terminate before its Path")
            cursor = newline
        else:
            break
    return cursor


def _skip_declaration_separators(source: bytes, start: int, limit: int) -> int:
    """Mirror NominalDeclarationParser#consume_declaration_separators."""
    cursor = start
    while cursor < limit:
        byte = source[cursor]
        if byte in (0x20, 0x09, ord(";"), 0x0A):
            cursor += 1
        elif byte == 0x0D:
            if cursor + 1 >= limit or source[cursor + 1] != 0x0A:
                _fail("declaration separators require CRLF, not a bare carriage return")
            cursor += 2
        elif byte == ord("#"):
            newline = source.find(b"\n", cursor + 1, limit)
            if newline < 0:
                _fail("declaration separator comment must be followed by a complete line break")
            cursor = newline + 1
        else:
            break
    return cursor


def _validate_declaration_path(source: bytes, path: dict[str, Any]) -> None:
    segments = _children(path)
    if not segments or any(_kind(segment) != "PathSegment" for segment in segments):
        _fail("nominal declaration Path must contain ordered PathSegments")
    path_start, path_end = _span(source, path)
    segment_spans: list[tuple[int, int]] = []
    for segment in segments:
        if set(segment) != (_NODE_FIELDS | {"name"}) or _children(segment):
            _fail("nominal PathSegment carries unrelated fields or children")
        if any(segment.get(flag) is not False for flag in ("path_is_absolute", "is_struct", "is_abstract")):
            _fail("nominal PathSegment cannot carry path or declaration flags")
        start, end = _span(source, segment)
        name = segment.get("name")
        if not isinstance(name, str) or not name or source[start:end] != name.encode("utf-8"):
            _fail("nominal PathSegment span must own its exact authored name")
        segment_spans.append((start, end))
    if segment_spans[0][0] < path_start or segment_spans[-1][1] != path_end:
        _fail("nominal Path span must contain its first segment and end at its last segment")
    if path.get("path_is_absolute") is False and segment_spans[0][0] != path_start:
        _fail("relative nominal Path must begin at its first segment")
    for previous, current in zip(segment_spans, segment_spans[1:]):
        if previous[1] > current[0]:
            _fail("nominal PathSegments must be source ordered and nonoverlapping")
        gap = source[previous[1]:current[0]]
        if not gap.startswith(b"::") or any(byte not in (0x20, 0x09) for byte in gap[2:]):
            _fail("nominal PathSegments must be separated by the authored :: token")
    if path.get("path_is_absolute") is True:
        if path_start + 2 > segment_spans[0][0] or source[path_start:segment_spans[0][0]] != b"::":
            _fail("absolute nominal Path must own its leading :: token")


def _validate_nominal_body_members(source: bytes, body: dict[str, Any]) -> None:
    body_start, body_end = _span(source, body)
    previous_end = body_start
    for member in _children(body):
        member_start, member_end = _span(source, member)
        if not body_start <= member_start < member_end <= body_end:
            _fail("NominalBody span must contain each complete direct member")
        if member_start < previous_end:
            _fail("NominalBody direct members must remain in source order")
        previous_end = member_end


def _validate_receiver_free_method_source(source: bytes, method: dict[str, Any]) -> tuple[int, int]:
    _strict_false_node(method, _METHOD_FIELDS, "receiver-free MethodDef")
    method_children = _children(method)
    if len(method_children) != 2 or [_kind(child) for child in method_children] != ["MethodSignature", "MethodBody"]:
        _fail("receiver-free Def requires [MethodSignature, MethodBody]")
    method_start, method_end = _span(source, method)
    name_span = _span(source, method, "name_span")
    end_span = _span(source, method, "end_span")
    if method_start + 3 >= name_span[0] or name_span[0] >= name_span[1]:
        _fail("receiver-free Def requires a source-separated method name")
    if source[method_start:method_start + 3] != b"def":
        _fail("receiver-free MethodDef must begin with its exact def token")
    _keyword(source, method_start, b"def", "receiver-free MethodDef")
    _horizontal_gap(source, method_start + 3, name_span[0], "def and method name", nonempty=True)
    name = method.get("name")
    if not isinstance(name, str):
        _fail("MethodDef name_span must own its exact authored name")
    try:
        encoded_name = name.encode("utf-8")
    except UnicodeEncodeError:
        _fail("MethodDef name must be valid UTF-8 text")
    if source[name_span[0]:name_span[1]] != encoded_name:
        _fail("MethodDef name_span must own its exact authored name")
    if end_span[1] != method_end or source[end_span[0]:end_span[1]] != b"end":
        _fail("receiver-free MethodDef must end at its exact end token")
    _keyword(source, end_span[0], b"end", "receiver-free MethodDef end")

    signature_start, signature_end = _span(source, method_children[0])
    body_start, body_end = _span(source, method_children[1])
    if not method_start < name_span[1] <= signature_start <= signature_end <= body_start <= body_end <= end_span[0]:
        _fail("MethodSignature and MethodBody must remain ordered inside their receiver-free Def")
    return method_start, method_end


def _validate_receiver_free_method(source: bytes, wrapper: dict[str, Any], method: dict[str, Any]) -> tuple[str, tuple[int, int]]:
    _strict_false_node(wrapper, _VISIBILITY_FIELDS, "VisibilityModifier")
    if wrapper.get("visibility") not in {"Private", "Protected"}:
        _fail("visibility wrapper must be Private or Protected")
    _validate_receiver_free_method_source(source, method)
    method_start, method_end = _span(source, method)
    wrapper_start, wrapper_end = _span(source, wrapper)
    visibility = wrapper["visibility"]
    modifier_end = _keyword(source, wrapper_start, visibility.lower().encode("ascii"), "visibility modifier")
    _horizontal_gap(source, modifier_end, method_start, "visibility-to-def gap", nonempty=True)
    if wrapper_end != method_end:
        _fail("VisibilityModifier span must end with its directly wrapped MethodDef")
    return visibility, (wrapper_start, wrapper_end)


@dataclass(frozen=True, slots=True)
class VisibilityMultilineSignatureOwner:
    """One immutable identity-bound direct nominal owner route."""

    root: dict[str, Any]
    declaration: dict[str, Any]
    body: dict[str, Any]
    wrapper: dict[str, Any]
    method: dict[str, Any]
    declaration_ref: int
    body_ref: int
    wrapper_ref: int
    method_ref: int
    visibility: str
    wrapper_span: tuple[int, int]
    method_span: tuple[int, int]


@dataclass(frozen=True, slots=True)
class VisibilityMultilineSignatureDirectOwner:
    """One exact receiver-free MethodDef directly owned by a nominal body."""

    declaration: dict[str, Any]
    body: dict[str, Any]
    method: dict[str, Any]
    declaration_ref: int
    body_ref: int
    method_ref: int
    method_span: tuple[int, int]


@dataclass(frozen=True, slots=True)
class VisibilityMultilineSignaturePlan:
    """Complete-tree proof, bound to one projector, source revision, and root."""

    source: bytes
    root: dict[str, Any]
    bound_projector: Any
    candidate_refs: frozenset[int]
    node_identities: tuple[tuple[int, int], ...]
    owners: tuple[VisibilityMultilineSignatureOwner, ...]
    direct_methods: tuple[VisibilityMultilineSignatureDirectOwner, ...]

    def authenticate(
        self,
        projector: Any,
        raw: dict[str, Any],
        context: str,
        *,
        profile: str = PROFILE,
        selector: str = SCHEMA,
    ) -> VisibilityMultilineSignatureOwner:
        source = _validate_selector(projector, selector=selector, profile=profile)
        active_root = getattr(projector, "_active_projection_root", None)
        if (
            projector is not self.bound_projector or source != self.source or
            active_root is not self.root or context != "nominal"
        ):
            _fail("visibility method owner proof is foreign, stale, or outside direct nominal context")
        refs, identities, parents, _ = _inspect_tree(source, self.root)
        if refs != self.candidate_refs or identities != self.node_identities:
            _fail("visibility method owner proof no longer matches the complete candidate tree")
        matches = [owner for owner in self.owners if owner.wrapper is raw]
        if len(matches) != 1:
            _fail("VisibilityModifier is not the exact wrapper in this source-root owner plan")
        owner = matches[0]
        if parents.get(id(owner.wrapper), (None, None))[0] is not owner.body:
            _fail("VisibilityModifier was reparented outside its certified NominalBody")
        if parents.get(id(owner.body), (None, None))[0] is not owner.declaration:
            _fail("NominalBody was reparented outside its certified ClassDef/ModuleDef")
        path, current_body = _validate_declaration(source, owner.declaration)
        del path
        if current_body is not owner.body:
            _fail("visibility owner no longer belongs to its certified nominal declaration")
        wrapper_children = _children(owner.wrapper)
        if len(wrapper_children) != 1 or wrapper_children[0] is not owner.method:
            _fail("visibility wrapper no longer owns its exact receiver-free MethodDef")
        visibility, wrapper_span = _validate_receiver_free_method(source, owner.wrapper, owner.method)
        if (
            visibility != owner.visibility or wrapper_span != owner.wrapper_span or
            _span(source, owner.method) != owner.method_span or
            owner.wrapper.get("ref") != owner.wrapper_ref or owner.method.get("ref") != owner.method_ref
        ):
            _fail("visibility owner source facts changed after plan construction")
        return owner

    def validate_complete(self, seen_refs: set[int] | frozenset[int]) -> None:
        if frozenset(seen_refs) != self.candidate_refs:
            _fail("projected candidate refs do not account for the complete authenticated tree")

    def authenticate_empty_method_body(
        self,
        projector: Any,
        raw: dict[str, Any],
        context: str,
        *,
        profile: str = PROFILE,
        selector: str = SCHEMA,
    ) -> bool:
        """Authorize an empty-body point only for this exact active owner route."""
        source = _validate_selector(projector, selector=selector, profile=profile)
        active_root = getattr(projector, "_active_projection_root", None)
        if (
            projector is not self.bound_projector or source != self.source or
            active_root is not self.root
        ):
            _fail("empty MethodBody point proof is foreign or stale")
        refs, identities, parents, _ = _inspect_tree(source, self.root)
        if refs != self.candidate_refs or identities != self.node_identities:
            _fail("empty MethodBody point proof no longer matches the complete candidate tree")

        if context == "visibility-multiline-method":
            matches = [owner for owner in self.owners if owner.method is raw]
            if len(matches) != 1:
                _fail("empty visibility MethodBody is outside its exact wrapper owner route")
            owner = matches[0]
            self.authenticate(projector, owner.wrapper, "nominal", profile=profile, selector=selector)
            body = _children(raw)[1]
        elif context == "nominal":
            matches = [owner for owner in self.direct_methods if owner.method is raw]
            if len(matches) != 1:
                _fail("empty direct MethodBody is outside its exact nominal owner route")
            owner = matches[0]
            if (
                parents.get(id(raw), (None, None))[0] is not owner.body or
                parents.get(id(owner.body), (None, None)) != (owner.declaration, 1)
            ):
                _fail("empty direct MethodDef was reparented outside its certified NominalBody")
            _, current_body = _validate_declaration(source, owner.declaration)
            if current_body is not owner.body:
                _fail("empty direct MethodDef no longer belongs to its certified declaration")
            if (
                owner.declaration.get("ref") != owner.declaration_ref or
                owner.body.get("ref") != owner.body_ref or raw.get("ref") != owner.method_ref or
                _validate_receiver_free_method_source(source, raw) != owner.method_span
            ):
                _fail("empty direct MethodDef source or identity changed after plan construction")
            body = _children(raw)[1]
        else:
            _fail("empty MethodBody point is outside direct nominal or authenticated visibility context")

        body_children = _children(body)
        if len(body_children) > 1 or (body_children and _kind(body_children[0]) != "Nop"):
            _fail("visibility empty MethodBody point requires an empty body or one Nop sentinel")
        body_start, body_end = _span(source, body)
        closing_start, closing_end = _span(source, raw, "end_span")
        if body_start != body_end or body_start != closing_start:
            _fail("visibility empty MethodBody point must coincide with the exact closing end token")
        if body_children and _span(source, body_children[0]) != (body_start, body_end):
            _fail("visibility empty MethodBody Nop sentinel must own the exact closing point")
        return True


def _inspect_tree(
    source: bytes,
    root: dict[str, Any],
) -> tuple[
    frozenset[int],
    tuple[tuple[int, int], ...],
    dict[int, tuple[dict[str, Any], int]],
    dict[int, dict[str, Any]],
]:
    if _kind(root) not in {"ClassDef", "ModuleDef"}:
        _fail("visibility multiline signature plan requires a ClassDef or ModuleDef root")
    refs: set[int] = set()
    identities: list[tuple[int, int]] = []
    parents: dict[int, tuple[dict[str, Any], int]] = {}
    nodes: dict[int, dict[str, Any]] = {}
    seen_objects: set[int] = set()
    active: set[int] = set()

    def visit(node: dict[str, Any]) -> None:
        identity = id(node)
        if identity in active or identity in seen_objects:
            _fail("candidate AST must be a tree without cycles or shared node objects")
        active.add(identity)
        seen_objects.add(identity)
        nodes[identity] = node
        ref = node.get("ref")
        if type(ref) is not int or ref < 0 or ref in refs:
            _fail("candidate AST refs must be unique nonnegative integers")
        refs.add(ref)
        identities.append((ref, identity))
        _span(source, node)
        if "end_span" in node:
            _span(source, node, "end_span")
        children = _children(node)
        for index, child in enumerate(children):
            parents[id(child)] = (node, index)
            visit(child)
        active.remove(identity)

    visit(root)
    if refs != set(range(len(refs))):
        _fail("complete candidate AST refs must be dense from zero")
    return frozenset(refs), tuple(identities), parents, nodes


def build_visibility_multiline_signature_plan(
    projector: Any,
    root: dict[str, Any],
    *,
    profile: str = PROFILE,
    selector: str = SCHEMA,
) -> VisibilityMultilineSignaturePlan:
    """Build exact owner routes from a complete ClassDef/ModuleDef raw tree."""
    source = _validate_selector(projector, selector=selector, profile=profile)
    if _source(projector) != source:
        _fail("projector source changed while constructing visibility owner proof")
    refs, identities, parents, nodes = _inspect_tree(source, root)
    owners: list[VisibilityMultilineSignatureOwner] = []
    direct_methods: list[VisibilityMultilineSignatureDirectOwner] = []

    for _, identity in identities:
        node = nodes.get(identity)
        if node is None:
            continue
        if _kind(node) == "MethodDef":
            parent = parents.get(id(node))
            if parent is None or _kind(parent[0]) != "NominalBody":
                continue
            body = parent[0]
            owner_parent = parents.get(id(body))
            if owner_parent is None or owner_parent[1] != 1 or _kind(owner_parent[0]) not in {"ClassDef", "ModuleDef"}:
                continue
            declaration = owner_parent[0]
            _, checked_body = _validate_declaration(source, declaration)
            if checked_body is not body:
                _fail("direct MethodDef is not owned by its declaration's NominalBody")
            method_children = _children(node)
            if len(method_children) != 2 or [_kind(child) for child in method_children] != ["MethodSignature", "MethodBody"]:
                continue
            method_span = _validate_receiver_free_method_source(source, node)
            declaration_ref = declaration.get("ref")
            body_ref = body.get("ref")
            method_ref = node.get("ref")
            if any(type(value) is not int for value in (declaration_ref, body_ref, method_ref)):
                _fail("direct nominal MethodDef route requires authenticated candidate refs")
            direct_methods.append(VisibilityMultilineSignatureDirectOwner(
                declaration=declaration,
                body=body,
                method=node,
                declaration_ref=declaration_ref,
                body_ref=body_ref,
                method_ref=method_ref,
                method_span=method_span,
            ))
            continue
        if _kind(node) != "VisibilityModifier":
            continue
        wrapper = node
        wrapper_children = _children(wrapper)
        if len(wrapper_children) != 1 or _kind(wrapper_children[0]) != "MethodDef":
            continue
        method = wrapper_children[0]
        method_children = _children(method)
        # Receiver methods remain under their separate existing selector.
        if len(method_children) != 2 or [_kind(child) for child in method_children] != ["MethodSignature", "MethodBody"]:
            continue
        parent = parents.get(id(wrapper))
        if parent is None or _kind(parent[0]) != "NominalBody":
            continue
        body = parent[0]
        owner_parent = parents.get(id(body))
        if owner_parent is None or owner_parent[1] != 1 or _kind(owner_parent[0]) not in {"ClassDef", "ModuleDef"}:
            continue
        declaration = owner_parent[0]
        path, checked_body = _validate_declaration(source, declaration)
        del path
        if checked_body is not body:
            _fail("VisibilityModifier is not a direct child of its owner's NominalBody")
        visibility, wrapper_span = _validate_receiver_free_method(source, wrapper, method)
        declaration_ref = declaration.get("ref")
        body_ref = body.get("ref")
        wrapper_ref = wrapper.get("ref")
        method_ref = method.get("ref")
        if any(type(value) is not int for value in (declaration_ref, body_ref, wrapper_ref, method_ref)):
            _fail("visibility owner route requires authenticated candidate refs")
        owners.append(VisibilityMultilineSignatureOwner(
            root=root,
            declaration=declaration,
            body=body,
            wrapper=wrapper,
            method=method,
            declaration_ref=declaration_ref,
            body_ref=body_ref,
            wrapper_ref=wrapper_ref,
            method_ref=method_ref,
            visibility=visibility,
            wrapper_span=wrapper_span,
            method_span=_span(source, method),
        ))

    return VisibilityMultilineSignaturePlan(
        source=source,
        root=root,
        bound_projector=projector,
        candidate_refs=refs,
        node_identities=identities,
        owners=tuple(owners),
        direct_methods=tuple(direct_methods),
    )


def validate_visibility_multiline_signature_owner(
    projector: Any,
    raw: dict[str, Any],
    context: str,
    plan: VisibilityMultilineSignaturePlan,
    *,
    profile: str = PROFILE,
    selector: str = SCHEMA,
) -> VisibilityMultilineSignatureOwner:
    """Authenticate one wrapper through a plan built from its complete root."""
    if not isinstance(plan, VisibilityMultilineSignaturePlan):
        _fail("visibility multiline signature requires its complete-root owner plan")
    return plan.authenticate(projector, raw, context, profile=profile, selector=selector)
