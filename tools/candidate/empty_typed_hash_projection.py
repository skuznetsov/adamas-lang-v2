"""Source-authenticated owner proofs for the empty typed-hash projection.

The selector is a comparison capability, not parser authority. This module
authenticates the complete candidate root and only the measured Assign.value
edge that owns its empty typed HashLiteral. Ordinary node projection remains
the normalizer's responsibility.
"""

from __future__ import annotations

from dataclasses import dataclass
from functools import wraps
import hashlib
import importlib.util
import json
from pathlib import Path
import sys
from typing import Any, Mapping


SCHEMA = "empty-typed-hash-v1"
PROFILE = "empty-typed-hash-full-ast-v1"
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"
RAW_CAPTURE_FIELDS = frozenset({"schema", "profile", "source_sha256", "source", "pin"})
DERIVED_CAPTURE_FIELDS = RAW_CAPTURE_FIELDS | frozenset({"projection_profile", "parent_raw_sha256"})

VISIBILITY_SCHEMA = "visibility-multiline-signature-v1"
IVAR_GENERIC_SCHEMA = "method-ivar-generic-parameter-v1"
UNION_SCHEMA = "union-type-v1"
IVAR_ASSIGNMENT_SCHEMA = "method-ivar-assignment-v1"

_BASE_FIELDS = frozenset({
    "ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children",
})
_KNOWN_SELECTORS = frozenset({
    "visibility_multiline_signature_schema",
    "method_ivar_generic_parameter_schema",
    "union_type_schema",
    "method_ivar_assignment_schema",
})
_OTHER_OWNER_SELECTORS = (
    "case_schema", "case_control_schema", "property_schema", "nominal_constant_schema",
    "index_read_schema", "visibility_receiver_method_schema",
    "visibility_receiver_class_variable_schema", "shorthand_block_schema",
    "block_parameter_schema", "block_ast_schema", "index_write_schema",
    "source_root_require_prefix_schema", "nominal_if_else_schema", "unary_not_schema",
)


class EmptyTypedHashProjectionError(ValueError):
    """The selector tuple or candidate HashLiteral is outside this slice."""


def load_derived_fixture(
    path: str | Path,
    *,
    expected_profile: str = PROFILE,
) -> tuple[dict[str, Any], dict[str, Any]]:
    """Load a comparison-only sibling while authenticating its raw Pin parent.

    The derived envelope may add exactly ``projection_profile`` and
    ``parent_raw_sha256`` to the five-field raw source-span capture. All raw
    fields must remain byte-semantically identical to the authenticated sibling.
    """
    derived_path = Path(path)
    if not derived_path.name.endswith("_hash_projection.json"):
        _fail("empty typed-hash comparison fixture must use the reviewed sibling filename")
    try:
        derived_bytes = derived_path.read_bytes()
        derived = json.loads(derived_bytes)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as error:
        _fail(f"cannot load the derived empty typed-hash fixture: {error}")
    if not isinstance(derived, dict) or set(derived) != DERIVED_CAPTURE_FIELDS:
        _fail("derived empty typed-hash fixture must add exactly two comparison fields")
    if type(derived.get("schema")) is not int or derived.get("schema") != 1:
        _fail("derived empty typed-hash fixture requires exact integer schema 1")
    if derived.get("profile") != "source-span":
        _fail("derived empty typed-hash fixture must retain raw source-span profile")
    if expected_profile != PROFILE or derived.get("projection_profile") != expected_profile:
        _fail("derived empty typed-hash fixture has the wrong explicit projection profile")
    parent_digest = derived.get("parent_raw_sha256")
    if (
        not isinstance(parent_digest, str) or len(parent_digest) != 64 or
        any(char not in "0123456789abcdef" for char in parent_digest)
    ):
        _fail("derived empty typed-hash fixture requires a lowercase SHA-256 parent digest")

    suffix = "_hash_projection.json"
    parent_path = derived_path.with_name(derived_path.name[:-len(suffix)] + ".json")
    try:
        parent_bytes = parent_path.read_bytes()
        parent = json.loads(parent_bytes)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as error:
        _fail(f"derived empty typed-hash fixture has no valid raw sibling: {error}")
    if hashlib.sha256(parent_bytes).hexdigest() != parent_digest:
        _fail("derived empty typed-hash fixture raw-parent digest mismatch")
    if (
        not isinstance(parent, dict) or set(parent) != RAW_CAPTURE_FIELDS or
        type(parent.get("schema")) is not int or parent.get("schema") != 1 or
        parent.get("profile") != "source-span"
    ):
        _fail("derived empty typed-hash parent is not an exact raw source-span capture")
    if {key: derived[key] for key in RAW_CAPTURE_FIELDS} != parent:
        _fail("derived empty typed-hash fixture changed fields from its raw Pin parent")
    return derived, parent


@dataclass(frozen=True, slots=True)
class EmptyTypedHashShape:
    """Authenticated source spans for one empty typed HashLiteral."""

    start: int
    end: int
    key: dict[str, Any]
    value: dict[str, Any]


def _fail(message: str) -> None:
    raise EmptyTypedHashProjectionError(message)


def _translate_visibility_errors(function: Any) -> Any:
    """Keep the public hash-projection API's refusal type stable."""
    @wraps(function)
    def checked(*args: Any, **kwargs: Any) -> Any:
        geometry = _load_visibility_helpers()
        try:
            return function(*args, **kwargs)
        except geometry.VisibilityMultilineSignatureProjectionError as error:
            _fail(str(error))
    return checked


def _validate_inventory_method_wrapper(
    geometry: Any,
    source: bytes,
    wrapper: dict[str, Any],
    method: dict[str, Any],
) -> None:
    """Translate the shared visibility geometry's refusal into this API."""
    try:
        geometry._validate_receiver_free_method(source, wrapper, method)
    except geometry.VisibilityMultilineSignatureProjectionError as error:
        _fail(str(error))


def validate_profile_tuple(
    *,
    profile: str,
    empty_typed_hash_schema: str | None,
    def_field_schema: str,
    ast_field_schema: str,
    selectors: Mapping[str, Any] | None = None,
) -> str:
    """Validate one of the two reviewed tuples; return its owner-route tag.

    ``snapshot`` is the base tuple. ``inventory`` requires all four existing
    selectors together. Every unrelated owner selector must remain absent.
    """
    if profile != PROFILE or empty_typed_hash_schema != SCHEMA:
        _fail("empty typed hash requires its exact comparison profile and selector")
    if def_field_schema != DEF_SCHEMA or ast_field_schema != AST_SCHEMA:
        _fail("empty typed hash requires call-block-full-ast-v1/generic-types-v2")

    provided = dict(selectors or {})
    unknown = set(provided) - _KNOWN_SELECTORS
    if unknown:
        _fail("empty typed hash received an unreviewed owner selector")
    if any(value is not None for key, value in provided.items() if key not in _KNOWN_SELECTORS):
        _fail("empty typed hash cannot compose with another owner selector")
    values = {name: provided.get(name) for name in _KNOWN_SELECTORS}
    base = {name: None for name in _KNOWN_SELECTORS}
    inventory = {
        "visibility_multiline_signature_schema": VISIBILITY_SCHEMA,
        "method_ivar_generic_parameter_schema": IVAR_GENERIC_SCHEMA,
        "union_type_schema": UNION_SCHEMA,
        "method_ivar_assignment_schema": IVAR_ASSIGNMENT_SCHEMA,
    }
    if values == base:
        return "snapshot"
    if values == inventory:
        return "inventory"
    _fail("empty typed hash selectors must be absent or the exact four-selector inventory tuple")


def _span(source: bytes, node: dict[str, Any]) -> tuple[int, int]:
    value = node.get("span")
    if (
        not isinstance(value, list) or len(value) != 2 or
        any(type(part) is not int for part in value)
    ):
        _fail(f"{node.get('kind')} requires an exact half-open span")
    start, end = value
    if start < 0 or end < start or end > len(source):
        _fail(f"{node.get('kind')} has an out-of-source span")
    return start, end


def _children(node: dict[str, Any], kind: str) -> list[dict[str, Any]]:
    children = node.get("children")
    if not isinstance(children, list) or any(not isinstance(item, dict) for item in children):
        _fail(f"{kind} requires an ordered node-list children field")
    return children


def _horizontal(source: bytes, start: int, end: int, *, nonempty: bool = False) -> bool:
    if start < 0 or end < start or end > len(source):
        return False
    gap = source[start:end]
    return (not nonempty or bool(gap)) and all(byte in (0x20, 0x09) for byte in gap)


def _skip_horizontal(source: bytes, start: int, end: int) -> int:
    cursor = start
    while cursor < end and source[cursor] in (0x20, 0x09):
        cursor += 1
    return cursor


def _codepoint_width(source: bytes, offset: int) -> int:
    first = source[offset]
    if first < 0x80:
        return 1
    if first < 0xE0:
        return 2
    if first < 0xF0:
        return 3
    return 4


def _identifier_boundary_byte(byte: int) -> bool:
    # Match SyntaxSourceLayout.keyword_matches_at?: any UTF-8 byte is an
    # identifier boundary byte, in addition to ASCII identifier characters.
    return (
        byte >= 0x80 or byte == 0x5F or
        0x41 <= byte <= 0x5A or 0x61 <= byte <= 0x7A or
        0x30 <= byte <= 0x39
    )


def _keyword_span_matches(source: bytes, start: int, spelling: str) -> bool:
    encoded = spelling.encode("utf-8")
    end = start + len(encoded)
    if start < 0 or end > len(source) or source[start:end] != encoded:
        return False
    before_is_identifier = start > 0 and _identifier_boundary_byte(source[start - 1])
    after_is_identifier = end < len(source) and (
        _identifier_boundary_byte(source[end]) or source[end] in (ord("?"), ord("!"))
    )
    return not before_is_identifier and not after_is_identifier


def _skip_plain_string(source: bytes, start: int) -> int | None:
    """Mirror the admitted plain-string corridor; ambiguity stops indexing."""
    cursor = start + 1
    while cursor < len(source):
        byte = source[cursor]
        if byte == ord('"'):
            return cursor + 1
        if byte in (0x00, 0x0A, 0x0D, ord("\\")):
            return None
        if byte == ord("#") and cursor + 1 < len(source) and source[cursor + 1] in b"{@$":
            return None
        cursor += _codepoint_width(source, cursor)
    return None


def _authored_open_brace(source: bytes, target: int) -> bool:
    """Mirror the frontend's lazy source-origin index for ordinary braces."""
    if target < 0 or target >= len(source) or source[target] != ord("{"):
        return False
    try:
        source.decode("utf-8")
    except UnicodeDecodeError:
        return False
    if target + 1 < len(source) and source[target + 1] == ord("{"):
        return False

    cursor = 0
    while cursor <= target:
        byte = source[cursor]
        if byte == ord("#"):
            if source.startswith(b"#<loc:", cursor):
                return False
            # Comments are skipped only to LF/CRLF. NUL, bare CR, and EOF
            # stop the frontend index; bytes after them cannot authenticate a
            # brace in this source revision.
            line_cursor = cursor + 1
            while line_cursor < len(source):
                line_byte = source[line_cursor]
                if line_byte == 0x0A:
                    break
                if line_byte == 0x0D:
                    if line_cursor + 1 >= len(source) or source[line_cursor + 1] != 0x0A:
                        return False
                    break
                if line_byte == 0x00:
                    return False
                line_cursor += _codepoint_width(source, line_cursor)
            if line_cursor >= len(source) or target < line_cursor:
                return False
            if source[line_cursor] == 0x0D:
                cursor = line_cursor + 2
            else:
                cursor = line_cursor + 1
            continue
        if byte == ord('"'):
            string_end = _skip_plain_string(source, cursor)
            if string_end is None or target < string_end:
                return False
            cursor = string_end
            continue
        if byte in (ord("'"), ord("%"), ord("/"), ord("\\"), ord("`")):
            return False
        if byte == ord("<") and cursor + 1 < len(source) and source[cursor + 1] == ord("<"):
            return False
        if byte == ord("{"):
            if cursor + 1 < len(source) and source[cursor + 1] == ord("{"):
                return False
            if cursor == target:
                return True
        if byte == 0x0D:
            if cursor + 1 >= len(source) or source[cursor + 1] != 0x0A:
                return False
            cursor += 2
            continue
        if byte == 0x00:
            return False
        cursor += _codepoint_width(source, cursor)
    return False


def _valid_constant_segment(name: str) -> bool:
    if not name:
        return False
    first = name[0]
    if not (first.isupper() or first.istitle()):
        return False
    return all(
        char == "_" or char.isascii() and char.isalnum() or ord(char) > 0x9F
        for char in name[1:]
    )


def _path_segment(source: bytes, path: dict[str, Any], label: str) -> tuple[int, int]:
    if set(path) != _BASE_FIELDS or path.get("kind") != "Path":
        _fail(f"HashLiteral {label} must be an unadorned relative Path")
    if any(path.get(flag) is not False for flag in ("path_is_absolute", "is_struct", "is_abstract")):
        _fail(f"HashLiteral {label} must be a relative Path")
    segments = _children(path, f"{label} Path")
    if len(segments) != 1:
        _fail(f"HashLiteral {label} must be a one-segment Path")
    segment = segments[0]
    if set(segment) != (_BASE_FIELDS | {"name"}) or segment.get("kind") != "PathSegment":
        _fail(f"HashLiteral {label} PathSegment carries unrelated or missing fields")
    if _children(segment, "PathSegment"):
        _fail(f"HashLiteral {label} PathSegment must be a leaf")
    if any(segment.get(flag) is not False for flag in ("path_is_absolute", "is_struct", "is_abstract")):
        _fail(f"HashLiteral {label} PathSegment carries unrelated flags")
    name = segment.get("name")
    if not isinstance(name, str) or not _valid_constant_segment(name):
        _fail(f"HashLiteral {label} PathSegment requires an authored name")
    try:
        encoded = name.encode("utf-8")
    except UnicodeEncodeError:
        _fail(f"HashLiteral {label} name must be valid UTF-8")
    segment_start, segment_end = _span(source, segment)
    path_start, path_end = _span(source, path)
    if (
        path_start != segment_start or path_end != segment_end or
        source[segment_start:segment_end] != encoded or
        not _keyword_span_matches(source, segment_start, name)
    ):
        _fail(f"HashLiteral {label} Path must own its exact authored segment")
    return path_start, path_end


def validate_hash_literal(source: bytes, raw: dict[str, Any]) -> EmptyTypedHashShape:
    """Authenticate the exact `{}` ``of KeyPath => ValuePath`` wire shape."""
    if type(source) is not bytes or not isinstance(raw, dict):
        _fail("HashLiteral validation requires immutable bytes and a raw node")
    if set(raw) != _BASE_FIELDS or raw.get("kind") != "HashLiteral":
        _fail("HashLiteral carries unrelated or missing candidate fields")
    if any(raw.get(flag) is not False for flag in ("path_is_absolute", "is_struct", "is_abstract")):
        _fail("HashLiteral carries unrelated path or declaration flags")
    start, end = _span(source, raw)
    children = _children(raw, "HashLiteral")
    if len(children) != 2:
        _fail("HashLiteral requires exactly ordered key and value Path children")
    key, value = children
    key_start, key_end = _path_segment(source, key, "key")
    value_start, value_end = _path_segment(source, value, "value")
    if not (start < key_start <= key_end <= value_start < value_end == end):
        _fail("HashLiteral key/value children must be ordered inside the exact literal span")
    if not _authored_open_brace(source, start):
        _fail("HashLiteral opening brace must be authored outside comments and literals")

    close = _skip_horizontal(source, start + 1, end)
    if close >= end or source[close:close + 1] != b"}":
        _fail("HashLiteral requires an empty authored brace pair")
    after_close = close + 1
    of_start = _skip_horizontal(source, after_close, key_start)
    if (
        source[of_start:of_start + 2] != b"of" or of_start + 2 > key_start or
        not _keyword_span_matches(source, of_start, "of")
    ):
        _fail("HashLiteral requires its exact of keyword before the key Path")
    of_end = of_start + 2
    if of_start > after_close and not _horizontal(source, after_close, of_start):
        _fail("HashLiteral closing brace and of keyword must be horizontally adjacent")
    if not _horizontal(source, of_end, key_start, nonempty=True):
        _fail("HashLiteral of keyword requires horizontal separation from the key Path")
    if not _horizontal(source, start + 1, close):
        _fail("HashLiteral empty braces cannot contain entries or trivia")

    arrow = _skip_horizontal(source, key_end, value_start)
    if source[arrow:arrow + 2] != b"=>" or not _horizontal(source, key_end, arrow):
        _fail("HashLiteral key and value Paths require the exact => token")
    if not _horizontal(source, arrow + 2, value_start):
        _fail("HashLiteral arrow-to-value gap must be horizontal")
    return EmptyTypedHashShape(start=start, end=end, key=key, value=value)


def validate_projector_hash(projector: Any, raw: dict[str, Any]) -> EmptyTypedHashShape:
    """Validate selector identity and one raw HashLiteral on a projector."""
    validate_profile_tuple(
        profile=getattr(projector, "profile", None),
        empty_typed_hash_schema=getattr(projector, "empty_typed_hash_schema", None),
        def_field_schema=getattr(projector, "def_field_schema", None),
        ast_field_schema=getattr(projector, "ast_field_schema", None),
        selectors={name: getattr(projector, name, None) for name in _KNOWN_SELECTORS},
    )
    _reject_other_selectors(projector)
    return validate_hash_literal(getattr(projector, "source", None), raw)


def _reject_other_selectors(projector: Any) -> None:
    for name in _OTHER_OWNER_SELECTORS:
        if getattr(projector, name, None) is not None:
            _fail(f"empty typed hash cannot compose with {name}")


@dataclass(frozen=True, slots=True)
class EmptyTypedHashAssignmentOwner:
    """One source-owned assignment/value edge in the selected full root."""

    route: str
    declaration: dict[str, Any]
    nominal_body: dict[str, Any]
    method: dict[str, Any]
    method_wrapper: dict[str, Any] | None
    class_wrapper: dict[str, Any] | None
    method_body: dict[str, Any]
    assignment: dict[str, Any]
    target: dict[str, Any]
    value: dict[str, Any]
    assignment_ref: int
    method_ref: int
    target_ref: int
    value_ref: int


def _load_visibility_helpers() -> Any:
    """Load selector-free geometry helpers without depending on sys.path."""
    module_name = "_adamas_empty_hash_visibility_geometry"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    path = Path(__file__).with_name("visibility_multiline_signature_projection.py")
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        _fail("cannot load the reviewed nominal source-geometry helpers")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(module_name, None)
        raise
    return module


def _kind(node: Any) -> str | None:
    return node.get("kind") if isinstance(node, dict) else None


def _ref(node: dict[str, Any], label: str) -> int:
    value = node.get("ref")
    if type(value) is not int or value < 0:
        _fail(f"{label} requires a nonnegative candidate ref")
    return value


def _validate_visibility_class_wrapper(
    source: bytes,
    wrapper: dict[str, Any],
    declaration: dict[str, Any],
    geometry: Any,
) -> None:
    if set(wrapper) != geometry._VISIBILITY_FIELDS or wrapper.get("kind") != "VisibilityModifier":
        _fail("inventory ClassDef visibility wrapper has unrelated or missing fields")
    if any(wrapper.get(flag) is not False for flag in ("path_is_absolute", "is_struct", "is_abstract")):
        _fail("inventory ClassDef visibility wrapper has unrelated flags")
    if wrapper.get("visibility") != "Private" or geometry._children(wrapper) != [declaration]:
        _fail("inventory ClassDef requires its exact private wrapper")
    wrapper_start, wrapper_end = geometry._span(source, wrapper)
    declaration_start, declaration_end = geometry._span(source, declaration)
    visibility_end = geometry._keyword(source, wrapper_start, b"private", "ClassDef visibility")
    geometry._horizontal_gap(source, visibility_end, declaration_start, "private-to-class gap", nonempty=True)
    if (wrapper_start != geometry._span(source, wrapper)[0] or
            wrapper_end != declaration_end or declaration_start < visibility_end):
        _fail("ClassDef visibility wrapper must contain the exact authored declaration")


def _validate_receiver_method(
    source: bytes,
    method: dict[str, Any],
    geometry: Any,
) -> None:
    children = geometry._children(method)
    if len(children) != 3 or [_kind(child) for child in children] != [
        "MethodSelfReceiver", "MethodSignature", "MethodBody",
    ]:
        _fail("snapshot owner requires a receiver-bearing MethodDef with signature and body")
    receiver = children[0]
    start, end = geometry._span(source, receiver)
    if (
        set(receiver) != geometry._NODE_FIELDS | {"value"} or
        receiver.get("value") != "self" or geometry._children(receiver) or
        source[start:end] != b"self"
    ):
        _fail("snapshot method receiver must be the exact authored self leaf")


def _validate_assignment_source(
    source: bytes,
    assignment: dict[str, Any],
    target: dict[str, Any],
    value: dict[str, Any],
) -> None:
    if (
        set(assignment) != _BASE_FIELDS or _kind(assignment) != "Assign" or
        _kind(target) not in {"Var", "InstanceVariable"}
    ):
        _fail("empty typed hash must be the value of an ordinary or instance-variable Assign")
    assignment_children = assignment.get("children")
    if not isinstance(assignment_children, list) or len(assignment_children) != 2 or assignment_children != [target, value]:
        _fail("empty typed hash assignment must have ordered target and value children")
    if set(target) != (_BASE_FIELDS | {"name"}):
        _fail("empty typed hash assignment target carries unrelated or missing fields")
    target_start, target_end = _span(source, target)
    value_start, value_end = _span(source, value)
    assignment_start, assignment_end = _span(source, assignment)
    name = target.get("name")
    if (
        not isinstance(name, str) or not name or _children(target, _kind(target) or "target") or
        source[target_start:target_end] != name.encode("utf-8")
    ):
        _fail("Assign target must own its exact authored variable token")
    if _kind(target) == "InstanceVariable" and (not name.startswith("@") or len(name) < 2):
        _fail("inventory assignment target must be an authored instance variable")
    if _kind(target) == "Var" and name.startswith("@"):
        _fail("snapshot assignment target must be an ordinary local variable")
    cursor = _skip_horizontal(source, target_end, value_start)
    if cursor >= value_start or source[cursor:cursor + 1] != b"=":
        _fail("Assign must own its exact source equals token")
    if cursor + 1 < value_start and source[cursor + 1] in b"=~>":
        _fail("Assign cannot borrow a comparison, match, or hash-arrow operator")
    if not _horizontal(source, target_end, cursor) or not _horizontal(source, cursor + 1, value_start):
        _fail("Assign operator and HashLiteral must use horizontal source gaps")
    if assignment_start != target_start or assignment_end != value_end:
        _fail("Assign span must contain the complete authored target and HashLiteral")


@dataclass(frozen=True, slots=True)
class EmptyTypedHashProjectionPlan:
    """Complete-tree proof bound to one projector, source revision, and root."""

    source: bytes
    root: dict[str, Any]
    bound_projector: Any
    route: str
    candidate_refs: frozenset[int]
    node_identities: tuple[tuple[int, int], ...]
    owner: EmptyTypedHashAssignmentOwner

    def _active(self, projector: Any) -> tuple[Any, dict[int, tuple[dict[str, Any], int]], dict[int, dict[str, Any]]]:
        geometry = _load_visibility_helpers()
        source = getattr(projector, "source", None)
        if (
            projector is not self.bound_projector or source != self.source or
            getattr(projector, "_active_projection_root", None) is not self.root
        ):
            _fail("empty typed hash owner proof is foreign, stale, or outside its complete root")
        route = validate_profile_tuple(
            profile=getattr(projector, "profile", None),
            empty_typed_hash_schema=getattr(projector, "empty_typed_hash_schema", None),
            def_field_schema=getattr(projector, "def_field_schema", None),
            ast_field_schema=getattr(projector, "ast_field_schema", None),
            selectors={name: getattr(projector, name, None) for name in _KNOWN_SELECTORS},
        )
        _reject_other_selectors(projector)
        if route != self.route:
            _fail("empty typed hash owner proof no longer matches its reviewed selector tuple")
        refs, identities, parents, nodes = geometry._inspect_tree(source, self.root)
        if refs != self.candidate_refs or identities != self.node_identities:
            _fail("empty typed hash owner proof no longer matches the complete candidate tree")
        return geometry, parents, nodes

    @_translate_visibility_errors
    def authenticates_assignment(self, projector: Any, raw: dict[str, Any]) -> bool:
        geometry, parents, nodes = self._active(projector)
        del nodes
        owner = self.owner
        if raw is not owner.assignment:
            return False
        self._revalidate_owner(geometry, parents)
        return True

    @_translate_visibility_errors
    def authenticates_method(self, projector: Any, raw: dict[str, Any]) -> bool:
        geometry, parents, nodes = self._active(projector)
        owner = self.owner
        if raw is not owner.method or nodes.get(id(raw)) is not raw:
            return False
        self._revalidate_owner(geometry, parents)
        expected_parent = owner.method_wrapper if self.route == "inventory" else owner.nominal_body
        if expected_parent is None or parents.get(id(raw), (None, None))[0] is not expected_parent:
            _fail("empty typed hash MethodDef lost its authenticated owner edge")
        return True

    @_translate_visibility_errors
    def authenticates_visibility_wrapper(
        self,
        projector: Any,
        raw: dict[str, Any],
        child: dict[str, Any],
    ) -> bool:
        geometry, parents, nodes = self._active(projector)
        if self.route != "inventory":
            return False
        owner = self.owner
        if raw is owner.class_wrapper and child is owner.declaration:
            pass
        elif raw is owner.method_wrapper and child is owner.method:
            pass
        else:
            return False
        if nodes.get(id(raw)) is not raw or geometry._children(raw) != [child]:
            _fail("empty typed hash visibility wrapper changed its exact child")
        self._revalidate_owner(geometry, parents)
        if parents.get(id(child)) != (raw, 0):
            _fail("empty typed hash visibility wrapper lost its authenticated child edge")
        return True

    @_translate_visibility_errors
    def authenticates_hash_value(
        self,
        projector: Any,
        assignment: dict[str, Any],
        raw: dict[str, Any],
    ) -> bool:
        geometry, parents, nodes = self._active(projector)
        owner = self.owner
        if assignment is not owner.assignment or raw is not owner.value or nodes.get(id(raw)) is not raw:
            return False
        self._revalidate_owner(geometry, parents)
        if parents.get(id(raw)) != (assignment, 1):
            _fail("HashLiteral was detached from its exact Assign.value edge")
        validate_hash_literal(self.source, raw)
        return True

    @_translate_visibility_errors
    def authorizes_instance_variable_assignment(self, projector: Any, raw: dict[str, Any]) -> bool:
        if self.route != "inventory" or self.owner.target.get("kind") != "InstanceVariable":
            return False
        return self.authenticates_assignment(projector, raw)

    def validate_complete(self, seen_refs: set[int] | frozenset[int]) -> None:
        if frozenset(seen_refs) != self.candidate_refs:
            _fail("projected candidate refs do not account for the complete authenticated hash root")

    def _revalidate_owner(
        self,
        geometry: Any,
        parents: dict[int, tuple[dict[str, Any], int]],
    ) -> None:
        owner = self.owner
        if (
            owner.assignment.get("ref") != owner.assignment_ref or
            owner.method.get("ref") != owner.method_ref or
            owner.target.get("ref") != owner.target_ref or
            owner.value.get("ref") != owner.value_ref or
            parents.get(id(owner.assignment)) is None or
            parents.get(id(owner.method_body)) is None or
            parents.get(id(owner.nominal_body)) is None
        ):
            _fail("empty typed hash owner identities changed after plan construction")
        self._validate_owner_route(geometry, parents)

    def _validate_owner_route(
        self,
        geometry: Any,
        parents: dict[int, tuple[dict[str, Any], int]],
    ) -> None:
        owner = self.owner
        source = self.source
        if self.route == "snapshot":
            _, module_body = geometry._validate_declaration(source, self.root)
            class_wrapper, class_node = _direct_nominal_member_for(source, module_body, owner.declaration, geometry)
            if class_wrapper is not None or class_node is not owner.declaration:
                _fail("snapshot ClassDef must be a direct ModuleDef NominalBody member")
            _, class_body = geometry._validate_declaration(source, class_node)
            method_parent = parents.get(id(owner.method))
            if method_parent is None or method_parent[0] is not class_body:
                _fail("snapshot MethodDef no longer belongs directly to its ClassDef NominalBody")
            if owner.method_wrapper is not None or owner.class_wrapper is not None:
                _fail("snapshot owner unexpectedly acquired visibility wrappers")
            _validate_receiver_method(source, owner.method, geometry)
        else:
            _, module_body = geometry._validate_declaration(source, self.root)
            class_wrapper, class_node = _direct_nominal_member_for(source, module_body, owner.declaration, geometry)
            if class_wrapper is None or class_wrapper is not owner.class_wrapper or class_node is not owner.declaration:
                _fail("inventory ClassDef lost its private wrapper")
            _validate_visibility_class_wrapper(source, class_wrapper, class_node, geometry)
            _, class_body = geometry._validate_declaration(source, class_node)
            if owner.method_wrapper is None or parents.get(id(owner.method)) != (owner.method_wrapper, 0):
                _fail("inventory receiver-free MethodDef lost its exact visibility wrapper")
            wrapper_parent = parents.get(id(owner.method_wrapper))
            if wrapper_parent is None or wrapper_parent[0] is not class_body:
                _fail("inventory MethodDef wrapper was reparented outside its ClassDef")
            _validate_inventory_method_wrapper(geometry, source, owner.method_wrapper, owner.method)

        if parents.get(id(owner.nominal_body), (None, None))[0] is not owner.declaration:
            _fail("empty typed hash method owner was reparented outside its declaration")
        if parents.get(id(owner.method_body), (None, None))[0] is not owner.method:
            _fail("empty typed hash MethodBody was reparented outside its MethodDef")
        if parents.get(id(owner.assignment)) is None:
            _fail("empty typed hash Assign was removed from the complete tree")
        assign_parent, assign_index = parents[id(owner.assignment)]
        if _kind(assign_parent) == "Expressions":
            body_children = geometry._children(owner.method_body)
            if body_children != [assign_parent] or not 0 <= assign_index < len(geometry._children(assign_parent)):
                _fail("empty typed hash Assign must remain in the one authored method-body Expressions layer")
        elif assign_parent is not owner.method_body:
            _fail("empty typed hash Assign must remain a direct method-body statement")
        if parents.get(id(owner.value)) != (owner.assignment, 1):
            _fail("HashLiteral must remain the exact Assign.value child")
        _validate_assignment_source(source, owner.assignment, owner.target, owner.value)
        validate_hash_literal(source, owner.value)


def _member_index(body: dict[str, Any], node: dict[str, Any]) -> int:
    children = body.get("children")
    if isinstance(children, list):
        for index, child in enumerate(children):
            if child is node:
                return index
    _fail("owner is not an identity-equal NominalBody member")


def _direct_nominal_member_for(
    source: bytes,
    module_body: dict[str, Any],
    declaration: dict[str, Any],
    geometry: Any,
) -> tuple[dict[str, Any] | None, dict[str, Any]]:
    for member in geometry._children(module_body):
        if member is declaration:
            return None, declaration
        if _kind(member) == "VisibilityModifier":
            children = geometry._children(member)
            if children == [declaration]:
                return member, declaration
    _fail("owner declaration is not a direct ModuleDef NominalBody member")


def _declaration_for_body(
    source: bytes,
    nominal_body: dict[str, Any],
    parents: dict[int, tuple[dict[str, Any], int]],
    geometry: Any,
) -> tuple[dict[str, Any], dict[str, Any]]:
    """Return the exact ClassDef whose second child is this NominalBody."""
    parent = parents.get(id(nominal_body))
    if parent is None or parent[1] != 1 or _kind(parent[0]) != "ClassDef":
        _fail("hash owner NominalBody must be the second child of its ClassDef")
    declaration = parent[0]
    _, body = geometry._validate_declaration(source, declaration)
    if body is not nominal_body:
        _fail("hash owner ClassDef does not retain the exact NominalBody object")
    return declaration, body


@_translate_visibility_errors
def build_empty_typed_hash_projection_plan(
    projector: Any,
    root: dict[str, Any],
) -> EmptyTypedHashProjectionPlan:
    """Build a complete-root plan for the one measured typed-hash assignment."""
    route = validate_profile_tuple(
        profile=getattr(projector, "profile", None),
        empty_typed_hash_schema=getattr(projector, "empty_typed_hash_schema", None),
        def_field_schema=getattr(projector, "def_field_schema", None),
        ast_field_schema=getattr(projector, "ast_field_schema", None),
        selectors={name: getattr(projector, name, None) for name in _KNOWN_SELECTORS},
    )
    _reject_other_selectors(projector)
    source = getattr(projector, "source", None)
    if type(source) is not bytes or getattr(projector, "_active_projection_root", None) is not root:
        _fail("empty typed hash plan requires the active immutable complete root")
    geometry = _load_visibility_helpers()
    refs, identities, parents, nodes = geometry._inspect_tree(source, root)
    if _kind(root) != "ModuleDef":
        _fail("empty typed hash owner plan requires the measured ModuleDef full root")
    _, module_body = geometry._validate_declaration(source, root)

    hashes = [node for node in nodes.values() if _kind(node) == "HashLiteral"]
    if len(hashes) != 1:
        _fail("full-root empty typed hash fixture requires exactly one HashLiteral")
    value = hashes[0]
    validate_hash_literal(source, value)
    value_parent = parents.get(id(value))
    if value_parent is None or value_parent[1] != 1 or _kind(value_parent[0]) != "Assign":
        _fail("empty typed HashLiteral must be the exact value child of an Assign")
    assignment = value_parent[0]
    assignment_children = geometry._children(assignment)
    if len(assignment_children) != 2 or assignment_children[1] is not value:
        _fail("empty typed HashLiteral Assign must own exactly target then value")
    target = assignment_children[0]
    expected_target_kind = "Var" if route == "snapshot" else "InstanceVariable"
    if _kind(target) != expected_target_kind:
        _fail("HashLiteral assignment target kind does not match the authenticated owner route")
    _validate_assignment_source(source, assignment, target, value)

    assignment_parent = parents.get(id(assignment))
    if assignment_parent is None:
        _fail("empty typed HashLiteral Assign is detached from the complete root")
    statement_layer = assignment_parent[0]
    if _kind(statement_layer) == "Expressions":
        body_parent = parents.get(id(statement_layer))
        if body_parent is None or body_parent[1] != 0 or _kind(body_parent[0]) != "MethodBody":
            _fail("empty typed hash Expressions must be the sole MethodBody child")
        method_body = body_parent[0]
    elif _kind(statement_layer) == "MethodBody" and assignment_parent[1] == 0:
        method_body = statement_layer
    else:
        _fail("empty typed hash Assign must be a direct method statement or one Expressions child")
    method_parent = parents.get(id(method_body))
    if method_parent is None or _kind(method_parent[0]) != "MethodDef":
        _fail("empty typed hash MethodBody must be owned by a MethodDef")
    method = method_parent[0]
    method_children = geometry._children(method)
    if not method_children or method_children[-1] is not method_body:
        _fail("empty typed hash MethodBody must be the final MethodDef child")

    if route == "snapshot":
        nominal_parent = parents.get(id(method))
        if nominal_parent is None or _kind(nominal_parent[0]) != "NominalBody":
            _fail("snapshot HashLiteral method must be a direct nominal-body member")
        nominal_body = nominal_parent[0]
        class_node, class_body = _declaration_for_body(source, nominal_body, parents, geometry)
        if parents.get(id(class_node)) != (module_body, _member_index(module_body, class_node)):
            _fail("snapshot ClassDef must be a direct member of the ModuleDef NominalBody")
        if nominal_parent[0] is not nominal_body or len(method_children) != 3:
            _fail("snapshot method owner must use the measured receiver/signature/body shape")
        _validate_receiver_method(source, method, geometry)
        method_wrapper = None
        class_wrapper = None
    else:
        method_wrapper_parent = parents.get(id(method))
        if method_wrapper_parent is None or _kind(method_wrapper_parent[0]) != "VisibilityModifier" or method_wrapper_parent[1] != 0:
            _fail("inventory receiver-free MethodDef must have its direct visibility wrapper")
        method_wrapper = method_wrapper_parent[0]
        class_body_parent = parents.get(id(method_wrapper))
        if class_body_parent is None or _kind(class_body_parent[0]) != "NominalBody":
            _fail("inventory MethodDef wrapper must be a direct ClassDef nominal member")
        nominal_body = class_body_parent[0]
        class_node, class_body = _declaration_for_body(source, nominal_body, parents, geometry)
        class_wrapper_parent = parents.get(id(class_node))
        if class_wrapper_parent is None or _kind(class_wrapper_parent[0]) != "VisibilityModifier" or class_wrapper_parent[1] != 0:
            _fail("inventory ClassDef must have its direct visibility wrapper")
        class_wrapper = class_wrapper_parent[0]
        module_member = parents.get(id(class_wrapper))
        if module_member is None or module_member[0] is not module_body:
            _fail("inventory private ClassDef wrapper must be a direct ModuleDef member")
        _validate_visibility_class_wrapper(source, class_wrapper, class_node, geometry)
        _, validated_class_body = geometry._validate_declaration(source, class_node)
        if validated_class_body is not class_body:
            _fail("inventory ClassDef NominalBody identity changed")
        _validate_inventory_method_wrapper(geometry, source, method_wrapper, method)
        if len(method_children) != 2 or method_parent[0] is not method or method_parent[1] != 1:
            _fail("inventory MethodBody must follow the receiver-free method signature")

    # The class body and method wrapper are retained for identity-based rechecks.
    owner = EmptyTypedHashAssignmentOwner(
        route=route,
        declaration=class_node,
        nominal_body=nominal_body,
        method=method,
        method_body=method_body,
        assignment=assignment,
        target=target,
        value=value,
        assignment_ref=_ref(assignment, "Assign"),
        method_ref=_ref(method, "MethodDef"),
        target_ref=_ref(target, expected_target_kind),
        value_ref=_ref(value, "HashLiteral"),
        method_wrapper=method_wrapper if route == "inventory" else None,
        class_wrapper=class_wrapper if route == "inventory" else None,
    )
    return EmptyTypedHashProjectionPlan(
        source=source,
        root=root,
        bound_projector=projector,
        route=route,
        candidate_refs=refs,
        node_identities=identities,
        owner=owner,
    )
