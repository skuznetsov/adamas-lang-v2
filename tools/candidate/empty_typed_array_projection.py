"""Source-authenticated plans for the measured empty typed Array slice.

The profile is a comparison capability only. It does not make the parser more
permissive; every ArrayLiteral and (for the inventory route) retained HashLiteral
must be an exact child of a source-authenticated complete-root owner plan.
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


SCHEMA = "empty-typed-array-v1"
PROFILE = "empty-typed-array-full-ast-v1"
CONSUMER_PROFILE = "empty-typed-array-consumer-full-ast-v1"
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"
DERIVED_SUFFIX = "_array_projection.json"
RAW_CAPTURE_FIELDS = frozenset({"schema", "profile", "source_sha256", "source", "pin"})
DERIVED_CAPTURE_FIELDS = RAW_CAPTURE_FIELDS | frozenset({"projection_profile", "parent_raw_sha256"})

HASH_SCHEMA = "empty-typed-hash-v1"
VISIBILITY_SCHEMA = "visibility-multiline-signature-v1"
IVAR_GENERIC_SCHEMA = "method-ivar-generic-parameter-v1"
UNION_SCHEMA = "union-type-v1"
IVAR_ASSIGNMENT_SCHEMA = "method-ivar-assignment-v1"

_BASE_FIELDS = frozenset({
    "ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children",
})
_OWNER_SELECTORS = frozenset({
    "visibility_multiline_signature_schema",
    "method_ivar_generic_parameter_schema",
    "union_type_schema",
    "method_ivar_assignment_schema",
})
_ALL_SELECTORS = _OWNER_SELECTORS | frozenset({
    "case_schema", "case_control_schema", "property_schema", "nominal_constant_schema",
    "index_read_schema", "visibility_receiver_method_schema",
    "visibility_receiver_class_variable_schema", "shorthand_block_schema",
    "block_parameter_schema", "block_ast_schema", "index_write_schema",
    "source_root_require_prefix_schema", "nominal_if_else_schema", "unary_not_schema",
    "nominal_unless_else_schema",
})


class EmptyTypedArrayProjectionError(ValueError):
    """The selected tuple or candidate tree is outside the measured Array slice."""


def _fail(message: str) -> None:
    raise EmptyTypedArrayProjectionError(message)


def _load_module(filename: str, module_name: str) -> Any:
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    path = Path(__file__).with_name(filename)
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        _fail(f"cannot load source-span helper {filename}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(module_name, None)
        raise
    return module


def _hash_module() -> Any:
    return _load_module("empty_typed_hash_projection.py", "_adamas_empty_typed_array_hash")


def _geometry_module() -> Any:
    return _load_module("empty_typed_literal_owner_geometry.py", "_adamas_empty_typed_array_owner_geometry")


def _translate_geometry_refusals(operation: Any) -> Any:
    """Translate only the two expected geometry refusal types at Array APIs.

    The helper modules are loaded under private names, so catch their actual
    exception classes. Other ValueError/AttributeError/programming failures
    are deliberately allowed to propagate unchanged.
    """
    @wraps(operation)
    def checked(*args: Any, **kwargs: Any) -> Any:
        visibility = _visibility_module()
        neutral = _geometry_module()
        try:
            return operation(*args, **kwargs)
        except visibility.VisibilityMultilineSignatureProjectionError as error:
            _fail(f"source/tree geometry refused the Array projection: {error}")
        except neutral.LiteralOwnerGeometryError as error:
            _fail(f"source/tree geometry refused the Array projection: {error}")

    return checked


def _visibility_module() -> Any:
    return _load_module("visibility_multiline_signature_projection.py", "_adamas_empty_typed_array_visibility")


def load_derived_fixture(path: str | Path) -> tuple[dict[str, Any], dict[str, Any]]:
    """Load a two-field derived envelope and verify its immutable raw sibling."""
    derived_path = Path(path)
    if not derived_path.name.endswith(DERIVED_SUFFIX):
        _fail(f"derived Array fixture filename must end in {DERIVED_SUFFIX}")
    try:
        derived_bytes = derived_path.read_bytes()
        derived = json.loads(derived_bytes)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as error:
        _fail(f"cannot load derived empty typed-Array fixture: {error}")
    if not isinstance(derived, dict) or set(derived) != DERIVED_CAPTURE_FIELDS:
        _fail("derived Array fixture must add exactly projection_profile and parent_raw_sha256")
    if type(derived.get("schema")) is not int or derived.get("schema") != 1:
        _fail("derived Array fixture requires exact integer schema 1")
    if derived.get("profile") != "source-span" or derived.get("projection_profile") not in {
        PROFILE, CONSUMER_PROFILE,
    }:
        _fail("derived Array fixture must retain source-span parent and an exact Array projection profile")
    parent_digest = derived.get("parent_raw_sha256")
    if (
        not isinstance(parent_digest, str) or len(parent_digest) != 64 or
        any(char not in "0123456789abcdef" for char in parent_digest)
    ):
        _fail("derived Array fixture requires lowercase SHA-256 parent identity")
    parent_path = derived_path.with_name(derived_path.name[:-len(DERIVED_SUFFIX)] + ".json")
    try:
        parent_bytes = parent_path.read_bytes()
        parent = json.loads(parent_bytes)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as error:
        _fail(f"derived Array fixture has no valid raw Pin sibling: {error}")
    if hashlib.sha256(parent_bytes).hexdigest() != parent_digest:
        _fail("derived Array fixture parent SHA-256 mismatch")
    if (
        not isinstance(parent, dict) or set(parent) != RAW_CAPTURE_FIELDS or
        type(parent.get("schema")) is not int or parent.get("schema") != 1 or
        parent.get("profile") != "source-span"
    ):
        _fail("Array fixture parent must be an exact raw source-span capture")
    if {key: derived[key] for key in RAW_CAPTURE_FIELDS} != parent:
        _fail("derived Array fixture changed a raw Pin field")
    return derived, parent


def validate_profile_tuple(
    *,
    profile: str,
    empty_typed_array_schema: str | None,
    empty_typed_hash_schema: str | None,
    def_field_schema: str,
    ast_field_schema: str,
    selectors: Mapping[str, Any] | None = None,
) -> str:
    """Validate one of the three closed Array tuples and return its route."""
    if empty_typed_array_schema != SCHEMA:
        _fail("empty typed Array requires its explicit selector")
    if def_field_schema != DEF_SCHEMA or ast_field_schema != AST_SCHEMA:
        _fail("empty typed Array requires call-block-full-ast-v1/generic-types-v2")
    provided = dict(selectors or {})
    if set(provided) - _ALL_SELECTORS:
        _fail("empty typed Array received an unknown selector")
    values = {name: provided.get(name) for name in _OWNER_SELECTORS}
    minimal = {name: None for name in _OWNER_SELECTORS}
    inventory = {
        "visibility_multiline_signature_schema": VISIBILITY_SCHEMA,
        "method_ivar_generic_parameter_schema": IVAR_GENERIC_SCHEMA,
        "union_type_schema": UNION_SCHEMA,
        "method_ivar_assignment_schema": IVAR_ASSIGNMENT_SCHEMA,
    }
    if profile == PROFILE and empty_typed_hash_schema is None and values == minimal and all(
        provided.get(name) is None for name in _ALL_SELECTORS - _OWNER_SELECTORS
    ):
        return "minimal"
    if profile == PROFILE and empty_typed_hash_schema == HASH_SCHEMA and values == inventory and all(
        provided.get(name) is None for name in _ALL_SELECTORS - _OWNER_SELECTORS
    ):
        return "inventory"
    consumer = {
        name: None for name in _ALL_SELECTORS - _OWNER_SELECTORS
    }
    consumer.update({
        "index_read_schema": "index-read-v1",
        "nominal_if_else_schema": "nominal-if-else-v1",
        "nominal_unless_else_schema": "nominal-unless-else-v1",
    })
    if (
        profile == CONSUMER_PROFILE and empty_typed_hash_schema is None and values == minimal and
        all(provided.get(name) == expected for name, expected in consumer.items())
    ):
        return "consumer"
    _fail("Array tuple must be minimal, exact retained-Hash inventory, or exact seven-slot consumer tuple")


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
        _fail(f"{kind} requires ordered node-list children")
    return children


def _horizontal(source: bytes, start: int, end: int, *, nonempty: bool = False) -> bool:
    if start < 0 or end < start or end > len(source):
        return False
    gap = source[start:end]
    return (not nonempty or bool(gap)) and all(byte in (0x20, 0x09) for byte in gap)


def _codepoint_width(source: bytes, offset: int) -> int:
    first = source[offset]
    if first < 0x80:
        return 1
    if first < 0xE0:
        return 2
    if first < 0xF0:
        return 3
    return 4


def _authored_open_bracket(source: bytes, target: int) -> bool:
    """Recognize an ordinary authored `[` outside comments and plain strings.

    Unsupported lexical forms stop this source-origin scan. This is not a
    second parser and it never grants syntax beyond the candidate AST.
    """
    if target < 0 or target >= len(source) or source[target] != ord("["):
        return False
    try:
        source.decode("utf-8")
    except UnicodeDecodeError:
        return False
    cursor = 0
    while cursor <= target:
        byte = source[cursor]
        if byte == ord("#"):
            if source.startswith(b"#<loc:", cursor):
                return False
            line_cursor = cursor + 1
            while line_cursor < len(source):
                current = source[line_cursor]
                if current == 0x0A:
                    break
                if current == 0x0D:
                    if line_cursor + 1 >= len(source) or source[line_cursor + 1] != 0x0A:
                        return False
                    break
                if current == 0:
                    return False
                line_cursor += _codepoint_width(source, line_cursor)
            if line_cursor >= len(source) or target < line_cursor:
                return False
            cursor = line_cursor + (2 if source[line_cursor] == 0x0D else 1)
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
        if byte == ord("{") and cursor + 1 < len(source) and source[cursor + 1] == ord("{"):
            return False
        if byte == ord("[") and cursor == target:
            return True
        if byte == 0x0D:
            if cursor + 1 >= len(source) or source[cursor + 1] != 0x0A:
                return False
            cursor += 2
            continue
        if byte == 0:
            return False
        cursor += _codepoint_width(source, cursor)
    return False


def _skip_plain_string(source: bytes, start: int) -> int | None:
    cursor = start + 1
    while cursor < len(source):
        byte = source[cursor]
        if byte == ord('"'):
            return cursor + 1
        if byte in (0, 0x0A, 0x0D, ord("\\")):
            return None
        if byte == ord("#") and cursor + 1 < len(source) and source[cursor + 1] in b"{@$":
            return None
        cursor += _codepoint_width(source, cursor)
    return None


@dataclass(frozen=True, slots=True)
class EmptyTypedArrayShape:
    start: int
    end: int
    element_type: dict[str, Any]


def validate_array_literal(source: bytes, raw: dict[str, Any]) -> EmptyTypedArrayShape:
    """Validate the measured adjacent `[]of TypePath` source/wire corridor."""
    if type(source) is not bytes or not isinstance(raw, dict):
        _fail("ArrayLiteral validation requires immutable source bytes and a raw node")
    if set(raw) != _BASE_FIELDS or raw.get("kind") != "ArrayLiteral":
        _fail("ArrayLiteral carries unrelated or missing candidate fields")
    if any(raw.get(flag) is not False for flag in ("path_is_absolute", "is_struct", "is_abstract")):
        _fail("ArrayLiteral carries unrelated path or declaration flags")
    start, end = _span(source, raw)
    children = _children(raw, "ArrayLiteral")
    if len(children) != 1:
        _fail("empty typed ArrayLiteral requires exactly one ordered of Path child")
    element_type = children[0]
    if set(element_type) != _BASE_FIELDS or element_type.get("kind") != "Path":
        _fail("empty typed ArrayLiteral element type must be a plain Path")
    try:
        type_start, type_end = _hash_module()._path_segment(source, element_type, "element type")
    except _hash_module().EmptyTypedHashProjectionError as error:
        _fail(str(error))
    if not (start < type_start < type_end == end):
        _fail("ArrayLiteral type Path must end at the literal span end")
    if not _authored_open_bracket(source, start):
        _fail("ArrayLiteral opening bracket must be authored outside comments and literals")
    if source[start:start + 2] != b"[]":
        _fail("this ArrayLiteral slice admits only the adjacent empty bracket pair")
    of_start = start + 2
    cursor = of_start
    while cursor < type_start and source[cursor] in (0x20, 0x09):
        cursor += 1
    if source[cursor:cursor + 2] != b"of":
        _fail("ArrayLiteral requires the exact of keyword after its empty brackets")
    of_end = cursor + 2
    # Root's bounded Pin measurements accept `[]of Item`, but require at
    # least one horizontal separator between `of` and the element Path.
    if not _horizontal(source, of_end, type_start, nonempty=True):
        _fail("ArrayLiteral of keyword requires horizontal separation from its type Path")
    if not _hash_module()._keyword_span_matches(source, cursor, "of"):
        _fail("ArrayLiteral of must be a complete source token")
    if any(byte not in (0x20, 0x09) for byte in source[of_start:cursor]):
        _fail("ArrayLiteral bracket-to-of corridor must contain horizontal trivia only")
    return EmptyTypedArrayShape(start=start, end=end, element_type=element_type)


def _kind(node: Any) -> str | None:
    return node.get("kind") if isinstance(node, dict) else None


def _ref(node: dict[str, Any], label: str) -> int:
    value = node.get("ref")
    if type(value) is not int or value < 0:
        _fail(f"{label} requires a nonnegative candidate ref")
    return value


def _exact_edge(
    parent: dict[str, Any], index: int, child: dict[str, Any],
    parents: dict[int, tuple[dict[str, Any], int]], nodes: dict[int, dict[str, Any]],
) -> bool:
    if type(index) is not int:
        return False
    children = parent.get("children")
    reverse = parents.get(id(child))
    return (
        nodes.get(id(parent)) is parent and nodes.get(id(child)) is child and
        isinstance(children, list) and 0 <= index < len(children) and children[index] is child and
        reverse is not None and reverse[0] is parent and type(reverse[1]) is int and reverse[1] == index
    )


def _assignment_value(source: bytes, assignment: dict[str, Any], value: dict[str, Any]) -> dict[str, Any]:
    hash_module = _hash_module()
    children = assignment.get("children")
    if (
        set(assignment) != _BASE_FIELDS or _kind(assignment) != "Assign" or
        not isinstance(children, list) or len(children) != 2 or children[1] is not value
    ):
        _fail("inventory literal must be the exact Assign.value child")
    target = children[0]
    if _kind(target) != "InstanceVariable":
        _fail("inventory Array/Hash literal assignments require an instance-variable target")
    try:
        hash_module._validate_assignment_source(source, assignment, target, value)
    except hash_module.EmptyTypedHashProjectionError as error:
        _fail(str(error))
    return target


@dataclass(frozen=True, slots=True)
class _LiteralAssignment:
    assignment: dict[str, Any]
    target: dict[str, Any]
    value: dict[str, Any]
    assignment_ref: int
    target_ref: int
    value_ref: int


def _active_selectors(projector: Any) -> dict[str, Any]:
    return {name: getattr(projector, name, None) for name in _ALL_SELECTORS}


def _validate_minimal_route(source: bytes, root: dict[str, Any], array: dict[str, Any], geometry: Any):
    """Recheck the measured public zero-argument method route by identity."""
    _refs, _identities, parents, nodes = geometry._inspect_tree(source, root)
    visibility = _visibility_module()
    root_children = geometry._children(root)
    if _kind(root) != "ModuleDef" or len(root_children) != 2 or _kind(root_children[1]) != "NominalBody":
        _fail("minimal Array route requires a ModuleDef with its exact NominalBody")
    module_body = root_children[1]
    if not _exact_edge(root, 1, module_body, parents, nodes):
        _fail("minimal Array ModuleDef body edge changed")
    try:
        checked_root_path, checked_module_body = visibility._validate_declaration(source, root)
    except visibility.VisibilityMultilineSignatureProjectionError as error:
        _fail(str(error))
    if checked_module_body is not module_body or nodes.get(id(checked_root_path)) is not checked_root_path:
        _fail("minimal Array root is not the source-authenticated ModuleDef")
    members = geometry._children(module_body)
    if len(members) != 1 or _kind(members[0]) != "ClassDef":
        _fail("minimal Array route requires one direct public ClassDef member")
    declaration = members[0]
    try:
        _class_path, class_body = visibility._validate_declaration(source, declaration)
    except visibility.VisibilityMultilineSignatureProjectionError as error:
        _fail(str(error))
    if not _exact_edge(module_body, 0, declaration, parents, nodes):
        _fail("minimal Array ClassDef is not the exact direct ModuleDef member")
    class_members = geometry._children(class_body)
    if len(class_members) != 1 or _kind(class_members[0]) != "MethodDef":
        _fail("minimal Array route requires one direct public receiver-free MethodDef")
    method = class_members[0]
    method_children = geometry._children(method)
    if len(method_children) != 2 or _kind(method_children[0]) != "MethodSignature" or _kind(method_children[1]) != "MethodBody":
        _fail("minimal Array method requires an empty receiver-free signature and body")
    signature, body = method_children
    signature_children = geometry._children(signature)
    if signature_children:
        _fail("minimal Array method must have zero parameters")
    if not _exact_edge(class_body, 0, method, parents, nodes) or not _exact_edge(method, 1, body, parents, nodes):
        _fail("minimal Array MethodDef owner/body edges changed")
    try:
        visibility._validate_receiver_free_method_source(source, method)
    except visibility.VisibilityMultilineSignatureProjectionError as error:
        _fail(str(error))
    body_children = geometry._children(body)
    if len(body_children) != 1 or body_children[0] is not array:
        _fail("minimal Array literal must be the sole method-body expression")
    if not _exact_edge(body, 0, array, parents, nodes):
        _fail("minimal Array literal lost its exact MethodBody edge")
    return declaration, class_body, method, body


def _validate_inventory_route(
    source: bytes,
    root: dict[str, Any],
    method: dict[str, Any],
    method_body: dict[str, Any],
    arrays: list[dict[str, Any]],
    hash_node: dict[str, Any],
):
    visibility_geometry = _visibility_module()
    refs, identities, parents, nodes = visibility_geometry._inspect_tree(source, root)
    del refs, identities
    neutral_geometry = _geometry_module()
    try:
        owner = neutral_geometry.authenticate_inventory_method(source, root, method, method_body, parents, nodes)
    except neutral_geometry.LiteralOwnerGeometryError as error:
        _fail(str(error))
    statements_layer, statements = _children_for_inventory(method_body)
    allowed_assignments: list[_LiteralAssignment] = []
    for literal in [*arrays, hash_node]:
        parent = parents.get(id(literal))
        if parent is None or type(parent[1]) is not int or parent[1] != 1 or _kind(parent[0]) != "Assign":
            _fail("inventory Array/Hash literals must each be exact Assign.value children")
        assignment = parent[0]
        target = _assignment_value(source, assignment, literal)
        assignment_parent = parents.get(id(assignment))
        if assignment_parent is None or assignment_parent[0] is not statements_layer:
            _fail("inventory literal assignments must be direct statements in the authenticated MethodBody")
        if not _exact_edge(statements_layer, assignment_parent[1], assignment, parents, nodes):
            _fail("inventory assignment lost its exact MethodBody statement edge")
        if not any(statement is assignment for statement in statements):
            _fail("inventory assignment is not one of the authenticated method-body statements")
        allowed_assignments.append(_LiteralAssignment(
            assignment=assignment,
            target=target,
            value=literal,
            assignment_ref=_ref(assignment, "Assign"),
            target_ref=_ref(target, "InstanceVariable"),
            value_ref=_ref(literal, _kind(literal) or "literal"),
        ))
    return owner, tuple(allowed_assignments)


@dataclass(frozen=True, slots=True)
class _ConsumerEdge:
    parent: dict[str, Any]
    index: int
    child: dict[str, Any]


@dataclass(frozen=True, slots=True)
class _ConsumerArraySlot:
    role: str
    array: dict[str, Any]
    method: dict[str, Any]
    edges: tuple[_ConsumerEdge, ...]
    array_ref: int
    method_ref: int


@dataclass(frozen=True, slots=True)
class _ConsumerOwnerGeometry:
    root: dict[str, Any]
    module_body: dict[str, Any]
    declaration: dict[str, Any]
    class_body: dict[str, Any]
    methods: tuple[dict[str, Any], ...]
    method_bodies: tuple[dict[str, Any], ...]
    slots: tuple[_ConsumerArraySlot, ...]
    index_read: dict[str, Any]
    index_body: dict[str, Any]
    index_method: dict[str, Any]
    index_edges: tuple[_ConsumerEdge, ...]


_CONSUMER_ARRAY_ROLES = frozenset({
    "parameter-default", "call-argument", "return-value", "local-assignment",
    "parenthesized", "if-condition", "unless-condition",
})


def _checked_consumer_edge(
    parent: dict[str, Any], index: int, child: dict[str, Any],
    parents: dict[int, tuple[dict[str, Any], int]], nodes: dict[int, dict[str, Any]], label: str,
) -> _ConsumerEdge:
    if not _exact_edge(parent, index, child, parents, nodes):
        _fail(f"consumer Array {label} edge changed")
    return _ConsumerEdge(parent, index, child)


def _parent_edge(
    child: dict[str, Any], parents: dict[int, tuple[dict[str, Any], int]],
    nodes: dict[int, dict[str, Any]], label: str,
) -> tuple[dict[str, Any], int]:
    pair = parents.get(id(child))
    if pair is None or type(pair[1]) is not int or not _exact_edge(pair[0], pair[1], child, parents, nodes):
        _fail(f"consumer Array {label} parent edge is missing or foreign")
    return pair


def _validate_consumer_route(
    source: bytes,
    root: dict[str, Any],
    arrays: list[dict[str, Any]],
    geometry: Any,
) -> _ConsumerOwnerGeometry:
    """Revalidate the measured direct public consumer root and seven slot edges."""
    refs, _identities, parents, nodes = geometry._inspect_tree(source, root)
    visibility = _visibility_module()
    if _kind(root) != "ModuleDef":
        _fail("consumer Array route requires a ModuleDef root")
    root_children = geometry._children(root)
    if len(root_children) != 2 or _kind(root_children[1]) != "NominalBody":
        _fail("consumer Array route requires the source-owned ModuleDef NominalBody")
    module_body = root_children[1]
    _checked_consumer_edge(root, 1, module_body, parents, nodes, "ModuleDef body")
    try:
        root_path, checked_module_body = visibility._validate_declaration(source, root)
    except visibility.VisibilityMultilineSignatureProjectionError as error:
        _fail(str(error))
    if checked_module_body is not module_body or nodes.get(id(root_path)) is not root_path:
        _fail("consumer Array ModuleDef declaration is not source-authenticated")

    module_members = geometry._children(module_body)
    if len(module_members) != 1 or _kind(module_members[0]) != "ClassDef":
        _fail("consumer Array route requires one direct ClassDef under the ModuleDef")
    declaration = module_members[0]
    _checked_consumer_edge(module_body, 0, declaration, parents, nodes, "ModuleDef member")
    try:
        class_path, class_body = visibility._validate_declaration(source, declaration)
    except visibility.VisibilityMultilineSignatureProjectionError as error:
        _fail(str(error))
    if nodes.get(id(class_path)) is not class_path:
        _fail("consumer Array ClassDef Path is not part of the complete root")

    members = geometry._children(class_body)
    if not members or any(_kind(member) != "MethodDef" for member in members):
        _fail("consumer Array ClassDef must contain direct receiver-free MethodDef members only")
    methods: list[dict[str, Any]] = []
    method_bodies: list[dict[str, Any]] = []
    body_methods: dict[int, dict[str, Any]] = {}
    for index, method in enumerate(members):
        _checked_consumer_edge(class_body, index, method, parents, nodes, "direct MethodDef")
        method_children = geometry._children(method)
        if len(method_children) != 2 or [_kind(child) for child in method_children] != ["MethodSignature", "MethodBody"]:
            _fail("consumer MethodDef requires its exact signature and body children")
        signature, body = method_children
        _checked_consumer_edge(method, 0, signature, parents, nodes, "MethodSignature")
        _checked_consumer_edge(method, 1, body, parents, nodes, "MethodBody")
        try:
            visibility._validate_receiver_free_method_source(source, method)
        except visibility.VisibilityMultilineSignatureProjectionError as error:
            _fail(str(error))
        methods.append(method)
        method_bodies.append(body)
        body_methods[id(body)] = method

    # The consumer corpus contains one ordinary indexed-read control. Bind its
    # direct method-body path by identity and ordered edges; the IndexRead
    # adapter may use this capability only while this exact complete root is
    # being projected.
    index_reads = [
        node for node in nodes.values()
        if _kind(node) == "Call" and (
            node.get("call_form") in {"IndexRead", "IndexReadSafe"}
            or node.get("name") in {"[]", "[]?"}
        )
    ]
    if len(index_reads) != 1:
        _fail("consumer Array route requires exactly one measured IndexRead control")
    index_read = index_reads[0]
    if index_read.get("call_form") != "IndexRead" or index_read.get("name") != "[]":
        _fail("consumer Array route admits only the ordinary IndexRead name [] control")
    index_body, index_body_index = _parent_edge(index_read, parents, nodes, "IndexRead body")
    if (
        _kind(index_body) != "MethodBody" or index_body_index != 0
        or len(geometry._children(index_body)) != 1
    ):
        _fail("consumer IndexRead must be the sole direct MethodBody[0] expression")
    index_method, index_method_index = _parent_edge(index_body, parents, nodes, "IndexRead MethodBody")
    method_children = geometry._children(index_method)
    if (
        _kind(index_method) != "MethodDef" or index_method_index != 1
        or len(method_children) != 2 or method_children[1] is not index_body
        or body_methods.get(id(index_body)) is not index_method
        or not any(method is index_method for method in methods)
    ):
        _fail("consumer IndexRead must belong to a direct source-owned MethodDef body")
    method_owner, method_owner_index = _parent_edge(index_method, parents, nodes, "IndexRead owner")
    if method_owner is not class_body or method_owner_index >= len(methods) or methods[method_owner_index] is not index_method:
        _fail("consumer IndexRead MethodDef must be a direct ordered ClassDef member")
    index_edges = (
        _checked_consumer_edge(index_body, 0, index_read, parents, nodes, "IndexRead expression"),
        _checked_consumer_edge(index_method, 1, index_body, parents, nodes, "IndexRead MethodBody"),
        _checked_consumer_edge(class_body, method_owner_index, index_method, parents, nodes, "IndexRead owner"),
    )

    if len(arrays) != len(_CONSUMER_ARRAY_ROLES):
        _fail("consumer Array route requires exactly the seven measured direct-slot literals")
    if len({id(array) for array in arrays}) != len(arrays):
        _fail("consumer Array route contains a repeated ArrayLiteral object")

    slots: list[_ConsumerArraySlot] = []
    seen_roles: set[str] = set()
    for array in arrays:
        validate_array_literal(source, array)
        parent, parent_index = _parent_edge(array, parents, nodes, "literal")
        parent_kind = _kind(parent)
        edges: list[_ConsumerEdge] = []
        role: str
        method: dict[str, Any]

        if parent_kind == "ParameterDefault":
            role = "parameter-default"
            if parent_index != 0 or len(geometry._children(parent)) != 1:
                _fail("consumer Array default must be the sole ParameterDefault expression")
            edges.append(_checked_consumer_edge(parent, 0, array, parents, nodes, role))
            parameter, parameter_index = _parent_edge(parent, parents, nodes, "default wrapper")
            if _kind(parameter) != "MethodParameter" or parameter_index != 1:
                _fail("consumer Array default must be the measured MethodParameter default child")
            edges.append(_checked_consumer_edge(parameter, 1, parent, parents, nodes, role))
            signature, signature_index = _parent_edge(parameter, parents, nodes, "MethodParameter")
            if _kind(signature) != "MethodSignature" or signature_index < 0:
                _fail("consumer Array default must belong to a MethodSignature")
            edges.append(_checked_consumer_edge(signature, signature_index, parameter, parents, nodes, role))
            method, method_index = _parent_edge(signature, parents, nodes, "MethodSignature")
            method_children = geometry._children(method)
            if (
                _kind(method) != "MethodDef" or method_index != 0 or len(method_children) != 2 or
                method_children[0] is not signature or body_methods.get(id(method_children[1])) is not method
            ):
                _fail("consumer Array default must belong to a direct source-owned MethodDef")
            edges.append(_checked_consumer_edge(method, 0, signature, parents, nodes, role))
        else:
            if parent_kind == "Call":
                role = "call-argument"
                if parent_index != 0:
                    _fail("consumer Array is admitted only in Call.args[0]")
            elif parent_kind == "Return":
                role = "return-value"
                if parent_index != 0 or len(geometry._children(parent)) != 1:
                    _fail("consumer Array is admitted only as the sole Return value")
            elif parent_kind == "Assign":
                role = "local-assignment"
                assign_children = geometry._children(parent)
                if parent_index != 1 or len(assign_children) != 2 or _kind(assign_children[0]) != "Var":
                    _fail("consumer Array is admitted only as a local Var Assign.value")
                try:
                    _hash_module()._validate_assignment_source(source, parent, assign_children[0], array)
                except _hash_module().EmptyTypedHashProjectionError as error:
                    _fail(f"consumer Array Assign is not a source-authenticated local assignment: {error}")
                edges.append(_checked_consumer_edge(parent, 0, assign_children[0], parents, nodes, role))
                expression_layer, expression_index = _parent_edge(parent, parents, nodes, "local assignment")
                if _kind(expression_layer) != "Expressions" or expression_index != 0:
                    _fail("consumer Array local Assign must be the first statement in its Expressions layer")
                edges.append(_checked_consumer_edge(expression_layer, 0, parent, parents, nodes, role))
                body, body_index = _parent_edge(expression_layer, parents, nodes, "assignment Expressions")
                if _kind(body) != "MethodBody" or body_index != 0:
                    _fail("consumer Array assignment Expressions must be a direct MethodBody child")
                edges.append(_checked_consumer_edge(body, 0, expression_layer, parents, nodes, role))
                method, method_index = _parent_edge(body, parents, nodes, "assignment MethodBody")
                if _kind(method) != "MethodDef" or method_index != 1 or body_methods.get(id(body)) is not method:
                    _fail("consumer Array assignment must belong to a direct source-owned MethodDef")
                edges.append(_checked_consumer_edge(method, 1, body, parents, nodes, role))
                edges.append(_checked_consumer_edge(parent, 1, array, parents, nodes, role))
                method_ref = _ref(method, "MethodDef")
                slots.append(_ConsumerArraySlot(role, array, method, tuple(edges), _ref(array, "ArrayLiteral"), method_ref))
                seen_roles.add(role)
                continue
            elif parent_kind == "ExpressionsParen":
                role = "parenthesized"
                if parent_index != 0 or len(geometry._children(parent)) != 1:
                    _fail("consumer Array grouping must be a one-child ExpressionsParen")
            elif parent_kind == "If":
                role = "if-condition"
                if parent_index != 0:
                    _fail("consumer Array is admitted only in If.cond")
            elif parent_kind == "Unless":
                role = "unless-condition"
                if parent_index != 0:
                    _fail("consumer Array is admitted only in Unless.cond")
            else:
                _fail("consumer Array has an unmeasured immediate parent slot")

            edges.append(_checked_consumer_edge(parent, parent_index, array, parents, nodes, role))
            body, body_index = _parent_edge(parent, parents, nodes, "consumer slot")
            if _kind(body) != "MethodBody" or body_index != 0:
                _fail("consumer Array slot parent must be a direct MethodBody expression")
            edges.append(_checked_consumer_edge(body, 0, parent, parents, nodes, role))
            method, method_index = _parent_edge(body, parents, nodes, "consumer MethodBody")
            if _kind(method) != "MethodDef" or method_index != 1 or body_methods.get(id(body)) is not method:
                _fail("consumer Array slot must belong to a direct source-owned MethodDef")
            edges.append(_checked_consumer_edge(method, 1, body, parents, nodes, role))

        if role in seen_roles:
            _fail("consumer Array route requires one literal in each measured direct slot")
        if not any(owned_method is method for owned_method in methods):
            _fail("consumer Array owner method is foreign or not directly class-owned")
        slots.append(_ConsumerArraySlot(role, array, method, tuple(edges), _ref(array, "ArrayLiteral"), _ref(method, "MethodDef")))
        seen_roles.add(role)

    if seen_roles != _CONSUMER_ARRAY_ROLES:
        _fail("consumer Array route is missing one or more measured direct slots")
    slots.sort(key=lambda slot: slot.array_ref)
    return _ConsumerOwnerGeometry(
        root, module_body, declaration, class_body, tuple(methods), tuple(method_bodies), tuple(slots),
        index_read, index_body, index_method, index_edges,
    )


def _same_consumer_geometry(left: _ConsumerOwnerGeometry, right: _ConsumerOwnerGeometry) -> bool:
    """Compare a revalidated route by object identity and exact edge order."""
    if any(
        old is not new for old, new in (
            (left.root, right.root),
            (left.module_body, right.module_body),
            (left.declaration, right.declaration),
            (left.class_body, right.class_body),
        )
    ):
        return False
    if len(left.methods) != len(right.methods) or any(
        old is not new for old, new in zip(left.methods, right.methods, strict=True)
    ):
        return False
    if len(left.method_bodies) != len(right.method_bodies) or any(
        old is not new for old, new in zip(left.method_bodies, right.method_bodies, strict=True)
    ):
        return False
    if len(left.slots) != len(right.slots):
        return False
    if any(old is not new for old, new in (
        (left.index_read, right.index_read),
        (left.index_body, right.index_body),
        (left.index_method, right.index_method),
    )):
        return False
    if len(left.index_edges) != len(right.index_edges) or any(
        before.parent is not after.parent or before.index != after.index or before.child is not after.child
        for before, after in zip(left.index_edges, right.index_edges, strict=True)
    ):
        return False
    for old, new in zip(left.slots, right.slots, strict=True):
        if (
            old.role != new.role or old.array is not new.array or old.method is not new.method or
            old.array_ref != new.array_ref or old.method_ref != new.method_ref or
            len(old.edges) != len(new.edges)
        ):
            return False
        if any(
            before.parent is not after.parent or before.index != after.index or before.child is not after.child
            for before, after in zip(old.edges, new.edges, strict=True)
        ):
            return False
    return True


@dataclass(slots=True)
class EmptyTypedArrayConsumerProjectionPlan:
    """Identity-bound capability for the measured seven consumer slots."""

    source: bytes
    root: dict[str, Any]
    bound_projector: Any
    candidate_refs: frozenset[int]
    node_identities: tuple[tuple[int, int], ...]
    owner: _ConsumerOwnerGeometry

    @property
    def route(self) -> str:
        return "consumer"

    @property
    def array_nodes(self) -> tuple[dict[str, Any], ...]:
        return tuple(slot.array for slot in self.owner.slots)

    @property
    def method_nodes(self) -> tuple[dict[str, Any], ...]:
        return self.owner.methods

    @_translate_geometry_refusals
    def _active(
        self, projector: Any,
    ) -> tuple[Any, dict[int, tuple[dict[str, Any], int]], dict[int, dict[str, Any]]]:
        if (
            projector is not self.bound_projector or getattr(projector, "source", None) != self.source or
            getattr(projector, "_active_projection_root", None) is not self.root
        ):
            _fail("consumer Array plan is foreign, stale, or outside its complete root")
        route = validate_profile_tuple(
            profile=getattr(projector, "profile", None),
            empty_typed_array_schema=getattr(projector, "empty_typed_array_schema", None),
            empty_typed_hash_schema=getattr(projector, "empty_typed_hash_schema", None),
            def_field_schema=getattr(projector, "def_field_schema", None),
            ast_field_schema=getattr(projector, "ast_field_schema", None),
            selectors=_active_selectors(projector),
        )
        if route != "consumer":
            _fail("consumer Array plan requires its exact distinct profile and selector tuple")
        geometry = _visibility_module()
        refs, identities, parents, nodes = geometry._inspect_tree(self.source, self.root)
        if refs != self.candidate_refs or identities != self.node_identities:
            _fail("consumer Array plan no longer matches complete-root object/ref identities")
        arrays = [slot.array for slot in self.owner.slots]
        current = _validate_consumer_route(self.source, self.root, arrays, geometry)
        if not _same_consumer_geometry(self.owner, current):
            _fail("consumer Array owner/slot identity facts changed after plan construction")
        return geometry, parents, nodes

    def authenticates_array_literal(self, projector: Any, raw: dict[str, Any], *, context: str) -> bool:
        _geometry, parents, nodes = self._active(projector)
        if context != "empty-typed-array-consumer-slot":
            return False
        slot = next((item for item in self.owner.slots if item.array is raw), None)
        if slot is None:
            return False
        validate_array_literal(self.source, raw)
        if not any(
            _exact_edge(edge.parent, edge.index, edge.child, parents, nodes)
            for edge in slot.edges if edge.child is raw
        ):
            _fail("consumer ArrayLiteral lost its authenticated parent slot")
        return True

    def authenticates_method(self, projector: Any, raw: dict[str, Any]) -> bool:
        _geometry, parents, nodes = self._active(projector)
        if not any(method is raw for method in self.owner.methods) or nodes.get(id(raw)) is not raw:
            return False
        return True

    def authenticates_index_read(self, projector: Any, raw: dict[str, Any]) -> bool:
        """Authorize only the captured ordinary IndexRead under its exact owner chain."""
        _geometry, parents, nodes = self._active(projector)
        if raw is not self.owner.index_read or nodes.get(id(raw)) is not raw:
            return False
        if raw.get("call_form") != "IndexRead" or raw.get("name") != "[]":
            return False
        if (
            _kind(self.owner.index_body) != "MethodBody"
            or _kind(self.owner.index_method) != "MethodDef"
            or not any(method is self.owner.index_method for method in self.owner.methods)
        ):
            return False
        return all(
            _exact_edge(edge.parent, edge.index, edge.child, parents, nodes)
            for edge in self.owner.index_edges
        )

    def authenticates_visibility_wrapper(self, projector: Any, raw: dict[str, Any], child: dict[str, Any]) -> bool:
        self._active(projector)
        return False

    def authenticates_assignment(self, projector: Any, raw: dict[str, Any]) -> bool:
        self._active(projector)
        return False

    def authorizes_instance_variable_assignment(self, projector: Any, raw: dict[str, Any]) -> bool:
        self._active(projector)
        return False

    def authenticates_hash_literal(self, projector: Any, assignment: dict[str, Any], raw: dict[str, Any]) -> bool:
        self._active(projector)
        return False

    def validate_complete(self, seen_refs: set[int] | frozenset[int]) -> None:
        if frozenset(seen_refs) != self.candidate_refs:
            _fail("projected candidate refs do not account for the complete consumer root")


def _children_for_inventory(method_body: dict[str, Any]) -> tuple[dict[str, Any], list[dict[str, Any]]]:
    children = _children(method_body, "MethodBody")
    if len(children) == 1 and _kind(children[0]) == "Expressions":
        layer = children[0]
        return layer, _children(layer, "Expressions")
    return method_body, children


@dataclass(slots=True)
class EmptyTypedArrayProjectionPlan:
    source: bytes
    root: dict[str, Any]
    bound_projector: Any
    route: str
    candidate_refs: frozenset[int]
    node_identities: tuple[tuple[int, int], ...]
    array_nodes: tuple[dict[str, Any], ...]
    hash_node: dict[str, Any] | None
    assignments: tuple[_LiteralAssignment, ...]
    declaration: dict[str, Any]
    method: dict[str, Any]
    method_body: dict[str, Any]
    wrapper_nodes: tuple[tuple[dict[str, Any], dict[str, Any]], ...]

    @_translate_geometry_refusals
    def _active(self, projector: Any) -> tuple[Any, dict[int, tuple[dict[str, Any], int]], dict[int, dict[str, Any]]]:
        if (
            projector is not self.bound_projector or getattr(projector, "source", None) != self.source or
            getattr(projector, "_active_projection_root", None) is not self.root
        ):
            _fail("empty typed Array plan is foreign, stale, or outside its complete root")
        current_route = validate_profile_tuple(
            profile=getattr(projector, "profile", None),
            empty_typed_array_schema=getattr(projector, "empty_typed_array_schema", None),
            empty_typed_hash_schema=getattr(projector, "empty_typed_hash_schema", None),
            def_field_schema=getattr(projector, "def_field_schema", None),
            ast_field_schema=getattr(projector, "ast_field_schema", None),
            selectors=_active_selectors(projector),
        )
        if current_route != self.route:
            _fail("empty typed Array selector tuple changed after owner-plan construction")
        tree_geometry = _visibility_module()
        refs, identities, parents, nodes = tree_geometry._inspect_tree(self.source, self.root)
        if refs != self.candidate_refs or identities != self.node_identities:
            _fail("empty typed Array plan no longer matches complete-root object/ref identities")
        self._revalidate(tree_geometry, parents, nodes)
        return tree_geometry, parents, nodes

    def _revalidate(self, geometry: Any, parents: dict[int, tuple[dict[str, Any], int]], nodes: dict[int, dict[str, Any]]) -> None:
        if nodes.get(id(self.root)) is not self.root or nodes.get(id(self.method)) is not self.method:
            _fail("empty typed Array root/method identity changed")
        if self.route == "minimal":
            if len(self.array_nodes) != 1 or self.hash_node is not None or self.assignments:
                _fail("minimal Array plan acquired inventory-only owners")
            owner = _validate_minimal_route(self.source, self.root, self.array_nodes[0], geometry)
            if owner[0] is not self.declaration or owner[2] is not self.method or owner[3] is not self.method_body:
                _fail("minimal Array owner chain changed after plan construction")
        else:
            if len(self.array_nodes) != 3 or self.hash_node is None or len(self.assignments) != 4:
                _fail("inventory Array plan lost its exact Hash-plus-three-Arrays roster")
            if sum(item.value is self.hash_node for item in self.assignments) != 1 or any(
                sum(item.value is array for item in self.assignments) != 1 for array in self.array_nodes
            ):
                _fail("inventory Array plan contains a foreign or duplicate literal assignment")
            owner, current_assignments = _validate_inventory_route(
                self.source, self.root, self.method, self.method_body,
                list(self.array_nodes), self.hash_node,
            )
            if (
                owner.root is not self.root or owner.declaration is not self.declaration or
                owner.method is not self.method or owner.method_body is not self.method_body or
                len(current_assignments) != len(self.assignments) or
                any(not _same_assignment_record(old, new) for old, new in zip(self.assignments, current_assignments, strict=True))
            ):
                _fail("inventory Array owner/Assign.value identity facts changed after plan construction")
        for wrapper, child in self.wrapper_nodes:
            children = _children(wrapper, "VisibilityModifier")
            if len(children) != 1 or children[0] is not child or not _edge_identity(wrapper, 0, child, parents, nodes):
                _fail("Array profile visibility owner edge changed")

    def authenticates_array_literal(self, projector: Any, raw: dict[str, Any], *, context: str) -> bool:
        geometry, parents, nodes = self._active(projector)
        if not any(raw is item for item in self.array_nodes):
            return False
        if context not in ({"empty-typed-array-method-body"} if self.route == "minimal" else {"empty-typed-array-assignment-value"}):
            return False
        validate_array_literal(self.source, raw)
        if self.route == "minimal":
            if raw is not self.array_nodes[0] or not _edge_identity(self.method_body, 0, raw, parents, nodes):
                _fail("minimal Array is not the exact method-body expression")
        else:
            match = next((entry for entry in self.assignments if entry.value is raw), None)
            if match is None or not _edge_identity(match.assignment, 1, raw, parents, nodes):
                _fail("ArrayLiteral is not one of the exact inventory Assign.value nodes")
        return True

    def authenticates_assignment(self, projector: Any, raw: dict[str, Any]) -> bool:
        self._active(projector)
        return any(raw is entry.assignment for entry in self.assignments)

    def authenticates_hash_literal(self, projector: Any, assignment: dict[str, Any], raw: dict[str, Any]) -> bool:
        geometry, parents, nodes = self._active(projector)
        if self.route != "inventory" or self.hash_node is not raw:
            return False
        owner = next((item for item in self.assignments if item.value is raw), None)
        if owner is None or owner.assignment is not assignment or not _edge_identity(assignment, 1, raw, parents, nodes):
            return False
        try:
            _hash_module().validate_hash_literal(self.source, raw)
        except _hash_module().EmptyTypedHashProjectionError as error:
            _fail(str(error))
        return True

    def authorizes_instance_variable_assignment(self, projector: Any, raw: dict[str, Any]) -> bool:
        """Authorize only one of this inventory plan's four literal assignments."""
        self._active(projector)
        if self.route != "inventory":
            return False
        match = next((item for item in self.assignments if item.assignment is raw), None)
        return match is not None and _kind(match.target) == "InstanceVariable"

    def authenticates_method(self, projector: Any, raw: dict[str, Any]) -> bool:
        _geometry, parents, nodes = self._active(projector)
        if raw is not self.method or nodes.get(id(raw)) is not raw:
            return False
        if self.route == "inventory":
            neutral = _geometry_module()
            try:
                owner = neutral.authenticate_inventory_method(
                    self.source, self.root, self.method, self.method_body, parents, nodes
                )
            except neutral.LiteralOwnerGeometryError as error:
                _fail(str(error))
            if owner.method is not raw or owner.root is not self.root or owner.method_body is not self.method_body:
                _fail("inventory MethodDef no longer matches its exact neutral owner geometry")
        else:
            owner = _validate_minimal_route(self.source, self.root, self.array_nodes[0], _geometry)
            if owner[2] is not raw:
                _fail("minimal Array MethodDef lost its measured owner route")
        return True

    def authenticates_visibility_wrapper(self, projector: Any, raw: dict[str, Any], child: dict[str, Any]) -> bool:
        geometry, parents, nodes = self._active(projector)
        if self.route != "inventory":
            return False
        if not any(wrapper is raw and member is child for wrapper, member in self.wrapper_nodes):
            return False
        if not _edge_identity(raw, 0, child, parents, nodes):
            _fail("Array profile visibility wrapper lost its exact child identity")
        return True

    def validate_complete(self, seen_refs: set[int] | frozenset[int]) -> None:
        if frozenset(seen_refs) != self.candidate_refs:
            _fail("projected candidate refs do not account for the complete authenticated Array root")


def _edge_identity(
    parent: dict[str, Any], index: int, child: dict[str, Any],
    parents: dict[int, tuple[dict[str, Any], int]], nodes: dict[int, dict[str, Any]],
) -> bool:
    return _exact_edge(parent, index, child, parents, nodes)


def _same_assignment_record(left: _LiteralAssignment, right: _LiteralAssignment) -> bool:
    return (
        left.assignment is right.assignment and left.target is right.target and left.value is right.value and
        left.assignment_ref == right.assignment_ref and left.target_ref == right.target_ref and
        left.value_ref == right.value_ref
    )


@_translate_geometry_refusals
def build_empty_typed_array_projection_plan(
    projector: Any, root: dict[str, Any],
) -> EmptyTypedArrayProjectionPlan | EmptyTypedArrayConsumerProjectionPlan:
    """Build one exact complete-root Array capability for the selected tuple."""
    route = validate_profile_tuple(
        profile=getattr(projector, "profile", None),
        empty_typed_array_schema=getattr(projector, "empty_typed_array_schema", None),
        empty_typed_hash_schema=getattr(projector, "empty_typed_hash_schema", None),
        def_field_schema=getattr(projector, "def_field_schema", None),
        ast_field_schema=getattr(projector, "ast_field_schema", None),
        selectors=_active_selectors(projector),
    )
    source = getattr(projector, "source", None)
    if type(source) is not bytes or getattr(projector, "_active_projection_root", None) is not root:
        _fail("Array plan requires immutable source and the active complete root")
    geometry = _visibility_module()
    refs, identities, parents, nodes = geometry._inspect_tree(source, root)
    if _kind(root) != "ModuleDef":
        _fail("empty typed Array plan requires the measured ModuleDef complete root")
    arrays = [node for node in nodes.values() if _kind(node) == "ArrayLiteral"]
    hashes = [node for node in nodes.values() if _kind(node) == "HashLiteral"]
    if route == "consumer":
        if hashes:
            _fail("consumer Array root cannot borrow the retained-Hash inventory capability")
        if len(arrays) != len(_CONSUMER_ARRAY_ROLES):
            _fail("consumer Array root requires exactly the seven measured ArrayLiteral slots")
        for array in arrays:
            validate_array_literal(source, array)
        owner = _validate_consumer_route(source, root, arrays, geometry)
        return EmptyTypedArrayConsumerProjectionPlan(
            source=source,
            root=root,
            bound_projector=projector,
            candidate_refs=refs,
            node_identities=identities,
            owner=owner,
        )
    if route == "minimal":
        if len(arrays) != 1 or hashes:
            _fail("minimal Array root requires exactly one ArrayLiteral and no HashLiteral")
        array = arrays[0]
        validate_array_literal(source, array)
        declaration, _class_body, method, method_body = _validate_minimal_route(source, root, array, geometry)
        return EmptyTypedArrayProjectionPlan(
            source, root, projector, route, refs, identities, (array,), None, (), declaration,
            method, method_body, (),
        )

    # The Hash guard intentionally precedes neutral owner geometry: the Array
    # composite cannot borrow a partial or duplicated Hash owner capability.
    if len(hashes) != 1:
        _fail("inventory Array root requires exactly one retained HashLiteral")
    if len(arrays) != 3:
        _fail("inventory Array root requires its exact three ArrayLiteral assignment values")
    hash_node = hashes[0]
    hash_module = _hash_module()
    try:
        hash_module.validate_hash_literal(source, hash_node)
    except hash_module.EmptyTypedHashProjectionError as error:
        _fail(f"retained HashLiteral is outside the exact Array inventory route: {error}")
    for array in arrays:
        validate_array_literal(source, array)
    literals = [*arrays, hash_node]
    value_parents = [parents.get(id(node)) for node in literals]
    if any(parent is None or type(parent[1]) is not int or parent[1] != 1 or _kind(parent[0]) != "Assign" for parent in value_parents):
        _fail("inventory Array/Hash literals must be exact Assign.value nodes")
    method_bodies = set()
    methods = set()
    for parent in value_parents:
        assignment = parent[0]
        assignment_parent = parents.get(id(assignment))
        if assignment_parent is None:
            _fail("inventory literal assignment is detached from the complete root")
        statement_layer = assignment_parent[0]
        if _kind(statement_layer) == "Expressions":
            body_parent = parents.get(id(statement_layer))
            if body_parent is None or body_parent[1] != 0 or _kind(body_parent[0]) != "MethodBody":
                _fail("inventory Expressions must be the sole MethodBody statement layer")
            body = body_parent[0]
        elif _kind(statement_layer) == "MethodBody":
            body = statement_layer
        else:
            _fail("inventory literals are restricted to direct method-body Assign.value slots")
        method_parent = parents.get(id(body))
        if method_parent is None or _kind(method_parent[0]) != "MethodDef":
            _fail("inventory Array/Hash assignments require one authenticated method owner")
        method_bodies.add(id(body))
        methods.add(id(method_parent[0]))
    if len(method_bodies) != 1 or len(methods) != 1:
        _fail("inventory Array and retained Hash must belong to one method body")
    method_body = next((node for node in nodes.values() if id(node) in method_bodies), None)
    method_parent = parents.get(id(method_body)) if method_body is not None else None
    method = method_parent[0] if method_parent is not None else None
    if not isinstance(method, dict):
        _fail("inventory method owner is not a candidate MethodDef")
    _owner, assignment_records = _validate_inventory_route(source, root, method, method_body, arrays, hash_node)
    if len(assignment_records) != 4:
        _fail("inventory owner must retain exactly the measured four literal assignments")
    method_parent = parents.get(id(method))
    if method_parent is None or _kind(method_parent[0]) != "VisibilityModifier":
        _fail("inventory Array method requires its measured visibility wrapper")
    method_wrapper = method_parent[0]
    method_wrapper_parent = parents.get(id(method_wrapper))
    if method_wrapper_parent is None or _kind(method_wrapper_parent[0]) != "NominalBody":
        _fail("inventory method wrapper is not a direct nominal member")
    declaration_parent = parents.get(id(method_wrapper_parent[0]))
    if declaration_parent is None or _kind(declaration_parent[0]) != "ClassDef":
        _fail("inventory method must belong to the measured private ClassDef")
    declaration = declaration_parent[0]
    class_wrapper_parent = parents.get(id(declaration))
    if class_wrapper_parent is None or _kind(class_wrapper_parent[0]) != "VisibilityModifier":
        _fail("inventory ClassDef must retain its private visibility wrapper")
    class_wrapper = class_wrapper_parent[0]
    return EmptyTypedArrayProjectionPlan(
        source, root, projector, route, refs, identities, tuple(arrays), hash_node,
        assignment_records, declaration, method, method_body,
        ((class_wrapper, declaration), (method_wrapper, method)),
    )
