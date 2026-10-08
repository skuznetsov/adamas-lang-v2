"""Source-authenticated helpers for the measured ternary full-AST projection.

The helper owns the opt-in tuple, the candidate node's exact source shape, and
the frozen Pin representation. Whole-root/ref/arena accounting remains in the
shared SourceSpan projector; this module does not run Crystal or emit candidate
ASTs.
"""

from __future__ import annotations

from dataclasses import dataclass
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import sys
from typing import Any, Mapping


SCHEMA = "ternary-expression-v1"
PROFILE = "ternary-expression-full-ast-v1"
IS_A_SCHEMA = "is-a-predicate-v1"
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"
UNION_SCHEMA = "union-type-v1"
NOT_SCHEMA = "unary-not-v1"
RAW_CAPTURE_FIELDS = frozenset({"schema", "profile", "source_sha256", "source", "pin"})
PIN_FIELDS = frozenset({
    "ast", "commit", "compiler_sha256", "node_count", "parse_mode", "projection_sha256", "root_kind",
})
CANDIDATE_FIELDS = frozenset({
    "ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children",
})
ALL_SELECTORS = frozenset({
    "ternary_expression_schema", "is_a_predicate_schema", "def_field_schema", "ast_field_schema",
    "union_type_schema", "unary_not_schema", "case_schema", "case_control_schema",
    "property_schema", "nominal_constant_schema", "index_read_schema",
    "visibility_receiver_method_schema", "visibility_receiver_class_variable_schema",
    "shorthand_block_schema", "block_parameter_schema", "block_ast_schema",
    "index_write_schema", "source_root_require_prefix_schema", "nominal_if_else_schema",
    "nominal_unless_else_schema", "empty_typed_hash_schema", "empty_typed_array_schema",
    "visibility_multiline_signature_schema", "method_ivar_generic_parameter_schema",
    "method_ivar_assignment_schema",
})
PIN_NODE_FIELDS = frozenset({"id", "kind", "fields", "children", "location", "end_location", "name_location"})
PIN_EDGE_FIELDS = frozenset({"edge", "node"})
PIN_LOCATION_FIELDS = frozenset({"byte_offset", "column", "filename", "line"})
PIN_EDGES = ("cond", "then", "else")
SELF_METHOD_RE = re.compile(rb"^def[ \t]+self[ \t]*\.[ \t]*[A-Za-z_][A-Za-z_0-9?!]*")


class TernaryProjectionError(ValueError):
    """The explicit ternary profile or its source/Pin shape is invalid."""


def _fail(message: str) -> None:
    raise TernaryProjectionError(message)


def validate_profile_tuple(
    *,
    profile: str,
    ternary_expression_schema: str | None,
    is_a_predicate_schema: str | None,
    def_field_schema: str,
    ast_field_schema: str,
    union_type_schema: str | None,
    unary_not_schema: str | None,
    selectors: Mapping[str, Any] | None = None,
) -> str:
    """Admit exactly the composed ternary/IsA full-AST route."""
    if profile != PROFILE:
        _fail("ternary projection requires its explicit full-AST profile")
    if (
        ternary_expression_schema != SCHEMA
        or is_a_predicate_schema != IS_A_SCHEMA
        or def_field_schema != DEF_SCHEMA
        or ast_field_schema != AST_SCHEMA
        or union_type_schema != UNION_SCHEMA
        or unary_not_schema != NOT_SCHEMA
    ):
        _fail("ternary projection requires its exact ternary/IsA/Def/AST selector tuple")
    provided = dict(selectors or {})
    expected = {
        "ternary_expression_schema": SCHEMA,
        "is_a_predicate_schema": IS_A_SCHEMA,
        "def_field_schema": DEF_SCHEMA,
        "ast_field_schema": AST_SCHEMA,
        "union_type_schema": UNION_SCHEMA,
        "unary_not_schema": NOT_SCHEMA,
    }
    if set(provided) - ALL_SELECTORS:
        _fail("ternary projection received an unknown selector")
    if any(provided.get(name) != value for name, value in expected.items()):
        _fail("ternary selector map does not match the explicit profile tuple")
    if any(value is not None for name, value in provided.items() if name not in expected):
        _fail("ternary profile does not compose with unrelated selectors")
    return "ternary-expression"


def load_raw_fixture(path: str | Path, *, expected_profile: str) -> dict[str, Any]:
    """Read an immutable source-span Pin capture without deriving or trimming it."""
    if expected_profile != PROFILE:
        _fail("ternary raw fixture requires the explicit full-AST profile")
    try:
        raw = json.loads(Path(path).read_bytes())
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as error:
        _fail(f"cannot read raw ternary Pin fixture: {error}")
    if (
        not isinstance(raw, dict)
        or set(raw) != RAW_CAPTURE_FIELDS
        or type(raw.get("schema")) is not int
        or raw.get("schema") != 1
        or raw.get("profile") != "source-span"
    ):
        _fail("ternary fixture must be an exact immutable source-span Pin capture")
    source = raw.get("source")
    digest = raw.get("source_sha256")
    pin = raw.get("pin")
    if not isinstance(source, str) or not _is_sha256(digest) or not isinstance(pin, dict):
        _fail("ternary capture has invalid source or Pin identity fields")
    try:
        source_bytes = source.encode("utf-8")
    except UnicodeEncodeError as error:
        _fail(f"ternary source is not valid UTF-8: {error}")
    if hashlib.sha256(source_bytes).hexdigest() != digest:
        _fail("ternary capture source SHA-256 mismatch")
    if (
        pin.get("commit") != "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
        or pin.get("parse_mode") != "Normal"
        or set(pin) != PIN_FIELDS
        or not _is_sha256(pin.get("compiler_sha256"))
        or not _is_sha256(pin.get("projection_sha256"))
        or type(pin.get("node_count")) is not int
        or pin.get("node_count") < 1
        or not isinstance(pin.get("ast"), dict)
    ):
        _fail("ternary capture does not bind the admitted Crystal 1.21.1 Pin AST")
    node_count, _ternary_ids = validate_pin_ternary_tree(pin["ast"], len(source_bytes))
    if pin["node_count"] != node_count or pin.get("root_kind") != pin["ast"].get("kind"):
        _fail("ternary Pin node count or root kind disagrees with its complete AST")
    return raw


def _is_sha256(value: Any) -> bool:
    return (
        isinstance(value, str)
        and len(value) == 64
        and all(char in "0123456789abcdef" for char in value)
    )


def _candidate_span(source: bytes, node: Any, label: str) -> tuple[int, int]:
    if not isinstance(node, dict):
        _fail(f"{label} is not a candidate syntax node")
    span = node.get("span")
    if (
        not isinstance(span, list)
        or len(span) != 2
        or any(type(part) is not int for part in span)
    ):
        _fail(f"{label} requires an exact half-open source span")
    start, end = span
    if start < 0 or end < start or end > len(source):
        _fail(f"{label} span is outside its SourceRevision")
    return start, end


def _trivia_delimiter_count(source: bytes, start: int, end: int, delimiter: int) -> int:
    """Accept one delimiter surrounded only by horizontal/newline trivia/comments.

    This gap parser deliberately rejects quotes, macro bodies, escapes, and any
    other token. A delimiter hidden in a comment therefore contributes no
    token, while a string or macro cannot lend punctuation to the node.
    """
    cursor = start
    count = 0
    while cursor < end:
        byte = source[cursor]
        if byte in (0x20, 0x09, 0x0A):
            cursor += 1
            continue
        if byte == 0x0D:
            if cursor + 1 >= end or source[cursor + 1] != 0x0A:
                _fail("ternary delimiter gap contains a bare carriage return")
            cursor += 2
            continue
        if byte == ord("#"):
            cursor += 1
            while cursor < end and source[cursor] not in (0x0A, 0x0D):
                cursor += 1
            if cursor < end and source[cursor] == 0x0D:
                if cursor + 1 >= end or source[cursor + 1] != 0x0A:
                    _fail("ternary delimiter gap comment has a bare carriage return")
                cursor += 2
            elif cursor < end:
                cursor += 1
            continue
        if byte == delimiter:
            count += 1
            cursor += 1
            continue
        _fail("ternary delimiter gap contains a token outside delimiter/trivia")
    return count


@dataclass(frozen=True)
class TernaryShape:
    condition: dict[str, Any]
    true_arm: dict[str, Any]
    false_arm: dict[str, Any]
    start: int
    end: int


def validate_ternary_node(source: bytes, node: Any) -> TernaryShape:
    """Authenticate a payload-free candidate Ternary's exact children and delimiters."""
    if not isinstance(source, bytes):
        _fail("ternary validator requires immutable SourceRevision bytes")
    if (
        not isinstance(node, dict)
        or set(node) != CANDIDATE_FIELDS
        or type(node.get("ref")) is not int
        or node.get("ref") < 0
        or node.get("kind") != "Ternary"
        or node.get("path_is_absolute") is not False
        or node.get("is_struct") is not False
        or node.get("is_abstract") is not False
    ):
        _fail("Ternary must be a payload-free candidate node with exact base fields")
    children = node.get("children")
    if not isinstance(children, list) or len(children) != 3 or any(not isinstance(item, dict) for item in children):
        _fail("Ternary requires exactly condition, true-arm, and false-arm child nodes")
    refs: list[int] = []
    spans: list[tuple[int, int]] = []
    for index, child in enumerate(children):
        if type(child.get("ref")) is not int or child["ref"] < 0:
            _fail("Ternary child refs must be exact nonnegative NodeRef identities")
        refs.append(child["ref"])
        spans.append(_candidate_span(source, child, f"Ternary child {index}"))
    if len(set(refs)) != 3:
        _fail("Ternary condition and arms must have distinct NodeRef identities")
    condition, true_arm, false_arm = spans
    if any(start >= end for start, end in spans):
        _fail("Ternary condition and arms must own nonempty expression spans")
    if not (condition[0] == spans[0][0] < condition[1] <= true_arm[0] < true_arm[1] <= false_arm[0] < false_arm[1]):
        _fail("Ternary child spans must be ordered, disjoint, and source-contained")
    parent_start, parent_end = _candidate_span(source, node, "Ternary")
    if (parent_start, parent_end) != (condition[0], false_arm[1]):
        _fail("Ternary span must cover condition start through false-arm end")
    if _trivia_delimiter_count(source, condition[1], true_arm[0], ord("?")) != 1:
        _fail("Ternary condition/true-arm gap must own exactly one authored question mark")
    if _trivia_delimiter_count(source, true_arm[1], false_arm[0], ord(":")) != 1:
        _fail("Ternary true/false-arm gap must own exactly one authored colon")
    return TernaryShape(children[0], children[1], children[2], parent_start, parent_end)


def _pin_location_offset(location: Any, where: str) -> int:
    if (
        not isinstance(location, dict)
        or set(location) != PIN_LOCATION_FIELDS
        or type(location.get("byte_offset")) is not int
        or location["byte_offset"] < 0
    ):
        _fail(f"{where} requires an exact Pin source location")
    if (
        type(location.get("column")) is not int
        or location["column"] < 1
        or type(location.get("line")) is not int
        or location["line"] < 1
        or not isinstance(location.get("filename"), str)
        or not location["filename"]
    ):
        _fail(f"{where} requires exact positive line/column and filename metadata")
    return location["byte_offset"]


def validate_pin_ternary_node(node: Any, source_length: int) -> None:
    """Require the complete Crystal::If ternary field/edge/span representation."""
    if (
        not isinstance(node, dict)
        or set(node) != PIN_NODE_FIELDS
        or type(node.get("id")) is not int
        or node.get("id") < 0
        or node.get("kind") != "Crystal::If"
        or node.get("name_location") is not None
    ):
        _fail("Pin ternary must be a complete Crystal::If node envelope")
    fields = node.get("fields")
    if (
        not isinstance(fields, dict)
        or set(fields) != {"else_location", "ternary"}
        or fields.get("else_location") is not None
        or type(fields.get("ternary")) is not bool
        or fields.get("ternary") is not True
    ):
        _fail("Pin ternary fields must be exactly else_location=null and ternary=true")
    children = node.get("children")
    if not isinstance(children, list) or len(children) != 3:
        _fail("Pin ternary must have exactly three ordered children")
    if any(
        not isinstance(edge, dict)
        or set(edge) != PIN_EDGE_FIELDS
        or edge.get("edge") != PIN_EDGES[index]
        or not isinstance(edge.get("node"), dict)
        for index, edge in enumerate(children)
    ):
        _fail("Pin ternary edges must be exactly cond, then, else in that order")
    start = _pin_location_offset(node.get("location"), "Pin ternary start")
    end = _pin_location_offset(node.get("end_location"), "Pin ternary end")
    child_nodes = [edge["node"] for edge in children]
    child_starts = [_pin_location_offset(child.get("location"), "Pin ternary child start") for child in child_nodes]
    child_ends = [_pin_location_offset(child.get("end_location"), "Pin ternary child end") for child in child_nodes]
    if (
        start != child_starts[0]
        or end != child_ends[2]
        or start >= end
        or end >= source_length
        or any(
            child_start > child_end or child_end >= source_length
            for child_start, child_end in zip(child_starts, child_ends, strict=True)
        )
        or child_ends[0] >= child_starts[1]
        or child_ends[1] >= child_starts[2]
    ):
        _fail("Pin ternary location/end_location must span ordered condition and arms")


def validate_pin_ternary_tree(root: Any, source_length: int) -> tuple[int, tuple[int, ...]]:
    """Validate every ternary in a complete raw AST and enforce unique dense IDs."""
    if not isinstance(root, dict):
        _fail("Pin full-AST root must be a node object")
    pending = [root]
    seen_objects: set[int] = set()
    seen_ids: set[int] = set()
    ternary_ids: list[int] = []
    while pending:
        node = pending.pop()
        if id(node) in seen_objects:
            _fail("Pin AST repeats a node object")
        seen_objects.add(id(node))
        if not isinstance(node, dict) or type(node.get("id")) is not int or node["id"] < 0:
            _fail("Pin full AST requires exact nonnegative dense node ids")
        if node["id"] in seen_ids:
            _fail("Pin full AST repeats a node id")
        seen_ids.add(node["id"])
        if (
            set(node) != PIN_NODE_FIELDS
            or not isinstance(node.get("kind"), str)
            or not node["kind"]
            or not isinstance(node.get("fields"), dict)
        ):
            _fail("Pin full AST node has an invalid complete-node envelope")
        location = node.get("location")
        end_location = node.get("end_location")
        if location is not None:
            _pin_location_offset(location, "Pin full AST location")
        if end_location is not None:
            _pin_location_offset(end_location, "Pin full AST end_location")
        name_location = node.get("name_location")
        if name_location is not None:
            _pin_location_offset(name_location, "Pin full AST name_location")
        children = node.get("children")
        if not isinstance(children, list):
            _fail("Pin full AST child collection must be an array")
        for edge in reversed(children):
            if not isinstance(edge, dict) or set(edge) != PIN_EDGE_FIELDS or not isinstance(edge.get("node"), dict):
                _fail("Pin full AST child edge has an invalid envelope")
            pending.append(edge["node"])
        if node.get("kind") == "Crystal::If" and isinstance(node.get("fields"), dict):
            if "ternary" in node["fields"] and type(node["fields"]["ternary"]) is not bool:
                _fail("Crystal::If ternary field must retain its Pin Boolean type")
            if node["fields"].get("ternary") is True:
                validate_pin_ternary_node(node, source_length)
                ternary_ids.append(node["id"])
    if seen_ids != set(range(len(seen_ids))):
        _fail("Pin full AST node ids must be dense from zero")
    return len(seen_ids), tuple(ternary_ids)


def _not_projection_module() -> Any:
    module_name = "_adamas_source_span_not_projection_for_ternary"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    path = Path(__file__).with_name("source_span_not_projection.py")
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        _fail("cannot load the existing source-authenticated nominal owner helper")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(module_name, None)
        raise
    return module


@dataclass(frozen=True)
class DirectSelfIsAOwnerPlan:
    """Source and exact-root certificate for IsA nodes under direct typed self methods."""

    source: bytes
    root: dict[str, Any]
    allowed_node_ids: frozenset[int]
    self_method_ranges: tuple[tuple[int, int], ...]

    def requires_direct_self_owner(self, node: dict[str, Any], start: int, end: int) -> bool:
        return any(left <= start < end <= right for left, right in self.self_method_ranges)

    def authenticates(self, source: bytes, root: dict[str, Any], node: dict[str, Any]) -> bool:
        return (
            source is self.source
            and root is self.root
            and id(node) in self.allowed_node_ids
        )


def _source_authentic_private_class_wrapper(
    projector: Any,
    wrapper: Any,
    declaration: Any,
    owner_module: Any,
) -> bool:
    """Authenticate the one measured `private class` owner wrapper shape."""
    if (
        not isinstance(wrapper, dict)
        or set(wrapper) != CANDIDATE_FIELDS | {"visibility"}
        or wrapper.get("kind") != "VisibilityModifier"
        or wrapper.get("visibility") != "Private"
        or any(wrapper.get(flag) is not False for flag in ("path_is_absolute", "is_struct", "is_abstract"))
        or type(wrapper.get("ref")) is not int
        or wrapper["ref"] < 0
        or not isinstance(declaration, dict)
        or declaration.get("kind") != "ClassDef"
        or wrapper.get("children") != [declaration]
        or wrapper["children"][0] is not declaration
    ):
        return False
    try:
        wrapper_start, wrapper_end = owner_module._span(projector, wrapper, "private ClassDef wrapper")
        class_start, class_end = owner_module._span(projector, declaration, "wrapped ClassDef")
    except (owner_module.NotProjectionError, ValueError, IndexError, KeyError, TypeError):
        return False
    source = projector.source
    private_end = wrapper_start + len(b"private")
    line_start = source.rfind(b"\n", 0, wrapper_start) + 1
    return (
        wrapper_start < wrapper_end
        and wrapper_end == class_end
        and wrapper_start < private_end < class_start
        and source[wrapper_start:private_end] == b"private"
        and (wrapper_start == 0 or not owner_module._identifier_byte(source[wrapper_start - 1]))
        and (private_end == len(source) or not owner_module._identifier_byte(source[private_end]))
        and owner_module._horizontal_gap(source, line_start, wrapper_start)
        and source[class_start:class_start + len(b"class")] == b"class"
        and owner_module._horizontal_gap(source, private_end, class_start)
    )


def _source_authentic_ternary_nominal_chain(
    projector: Any,
    owner: dict[str, Any],
    parents: dict[int, dict[str, Any] | None],
    owner_module: Any,
) -> dict[str, Any] | None:
    """Keep plain owners and narrowly unwrap one authenticated Private ClassDef."""
    try:
        direct_body = owner_module._source_authentic_nominal_chain(projector, owner, parents)
    except (owner_module.NotProjectionError, ValueError, IndexError, KeyError, TypeError):
        direct_body = None
    if direct_body is not None:
        return direct_body
    if owner.get("kind") != "ClassDef":
        return None

    wrapper = parents.get(id(owner))
    if not _source_authentic_private_class_wrapper(projector, wrapper, owner, owner_module):
        return None
    outer_body = parents.get(id(wrapper))
    if (
        not isinstance(outer_body, dict)
        or outer_body.get("kind") != "NominalBody"
        or not isinstance(outer_body.get("children"), list)
        or sum(child is wrapper for child in outer_body["children"]) != 1
    ):
        return None
    outer_owner = parents.get(id(outer_body))
    if (
        not isinstance(outer_owner, dict)
        or outer_owner.get("kind") not in {"ClassDef", "ModuleDef"}
        or not isinstance(outer_owner.get("children"), list)
        or not outer_owner["children"]
        or outer_owner["children"][-1] is not outer_body
    ):
        return None
    try:
        class_body = owner_module._source_authentic_nominal_body(projector, owner)
        authenticated_outer_body = owner_module._source_authentic_nominal_chain(
            projector, outer_owner, parents,
        )
        class_span = owner_module._span(projector, owner, "wrapped ClassDef")
        outer_body_span = owner_module._span(projector, outer_body, "enclosing NominalBody")
    except (owner_module.NotProjectionError, ValueError, IndexError, KeyError, TypeError):
        return None
    if (
        class_body is None
        or authenticated_outer_body is not outer_body
        or not outer_body_span[0] <= class_span[0] < class_span[1] <= outer_body_span[1]
    ):
        return None
    return class_body


def build_direct_self_is_a_owner_plan(projector: Any, root: dict[str, Any]) -> DirectSelfIsAOwnerPlan:
    """Bind IsA below typed ``def self.<name>`` to its direct nominal owner.

    The existing source-span owner verifier supplies source-authenticated
    NominalBody and MethodDef layout checks. This layer additionally requires
    the direct three-child self form and typed parameter/result slots, then
    records only IsA nodes reachable from that MethodBody. Ternary edges are
    traversed only after their own exact source-shape validator succeeds.
    """
    source = projector.source
    if not isinstance(source, bytes) or not isinstance(root, dict):
        _fail("direct-self IsA owner check requires one immutable root and SourceRevision")
    owner_module = _not_projection_module()
    nodes: list[dict[str, Any]] = []
    parents: dict[int, dict[str, Any] | None] = {}
    pending: list[tuple[dict[str, Any], dict[str, Any] | None]] = [(root, None)]
    object_ids: set[int] = set()
    refs: set[int] = set()
    while pending:
        node, parent = pending.pop()
        if id(node) in object_ids:
            _fail("direct-self owner tree repeats a node object")
        object_ids.add(id(node))
        parents[id(node)] = parent
        ref = node.get("ref")
        if type(ref) is not int or ref < 0 or ref in refs:
            _fail("direct-self owner tree requires unique nonnegative candidate refs")
        refs.add(ref)
        children = node.get("children")
        if not isinstance(children, list) or any(not isinstance(child, dict) for child in children):
            _fail("direct-self owner tree requires ordered child nodes")
        nodes.append(node)
        pending.extend((child, node) for child in reversed(children))

    valid_self_methods: list[tuple[dict[str, Any], dict[str, Any]]] = []
    ranges: list[tuple[int, int]] = []
    for method in nodes:
        if method.get("kind") != "MethodDef":
            continue
        try:
            start, end = _candidate_span(source, method, "MethodDef")
        except TernaryProjectionError:
            continue
        if SELF_METHOD_RE.match(source[start:end]) is not None:
            ranges.append((start, end))

    for nominal in nodes:
        if nominal.get("kind") not in {"ClassDef", "ModuleDef"}:
            continue
        body = _source_authentic_ternary_nominal_chain(projector, nominal, parents, owner_module)
        if body is None:
            continue
        members = body.get("children")
        if not isinstance(members, list):
            continue
        for method in members:
            if method.get("kind") != "MethodDef":
                continue
            children = method.get("children")
            if not isinstance(children, list) or len(children) != 3 or [child.get("kind") for child in children] != [
                "MethodSelfReceiver", "MethodSignature", "MethodBody",
            ]:
                continue
            try:
                source_authentic = owner_module._source_authentic_method(projector, nominal, body, method)
            except (owner_module.NotProjectionError, ValueError, IndexError, KeyError, TypeError):
                source_authentic = False
            if not source_authentic:
                continue
            signature_children = children[1].get("children")
            if not isinstance(signature_children, list) or not signature_children:
                continue
            typed_parameters = [
                item for item in signature_children if item.get("kind") == "MethodParameter"
            ]
            result_types = [item for item in signature_children if item.get("kind") in {"Path", "NilableType"}]
            if (
                not typed_parameters
                or len(result_types) != 1
                or len(signature_children) != len(typed_parameters) + 1
                or signature_children[-1] is not result_types[0]
            ):
                continue
            if any(
                len(parameter.get("children", [])) != 1
                or parameter["children"][0].get("kind") not in {"Path", "NilableType"}
                for parameter in typed_parameters
            ):
                continue
            valid_self_methods.append((method, children[2]))

    allowed_ids: set[int] = set()
    for _method, method_body in valid_self_methods:
        body_children = method_body.get("children")
        if not isinstance(body_children, list) or len(body_children) != 1:
            continue
        work = [body_children[0]]
        visited: set[int] = set()
        while work:
            node = work.pop()
            if id(node) in visited:
                _fail("direct-self method body repeats a candidate node")
            visited.add(id(node))
            kind = node.get("kind")
            children = node.get("children")
            if not isinstance(children, list) or any(not isinstance(child, dict) for child in children):
                _fail("direct-self method body requires ordered candidate children")
            if kind == "Ternary":
                validate_ternary_node(source, node)
            if kind == "IsAPredicate":
                allowed_ids.add(id(node))
            work.extend(reversed(children))

    return DirectSelfIsAOwnerPlan(source, root, frozenset(allowed_ids), tuple(ranges))
