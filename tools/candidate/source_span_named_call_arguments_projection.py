"""Source-derived plans for the narrow named-call argument projection.

The source index is independent of candidate node tags.  These helpers only
certify a complete candidate root after the caller has authenticated the
source, wire artifact, selected schema route, and selector tuple.
"""

from __future__ import annotations

from dataclasses import dataclass
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import sys
from types import MappingProxyType
from typing import Any, Mapping


NAMED_CALL_ARGUMENTS_SCHEMA = "named-call-arguments-v1"
V4_SCHEMA_ID = "adamas-v2-candidate-syntax-graph/v4"
V5_SCHEMA_ID = "adamas-v2-candidate-syntax-graph/v5"
_SHA256 = re.compile(r"[0-9a-f]{64}\Z")
MAX_SCHEMA_BYTES = 256 * 1024

_ROUTE_TUPLES = {
    V4_SCHEMA_ID: (
        V4_SCHEMA_ID,
        4,
        "tools/candidate/source_closure_candidate_schema_v4.json",
        V4_SCHEMA_ID,
        "adamas-v2-verified-source-closure-view/v1",
        "adamas-v2-candidate-syntax-run/v1",
    ),
    V5_SCHEMA_ID: (
        V5_SCHEMA_ID,
        5,
        "tools/candidate/source_closure_candidate_schema_v5.json",
        V5_SCHEMA_ID,
        "adamas-v2-verified-source-closure-view/v2",
        "adamas-v2-candidate-syntax-run/v2",
    ),
}


class NamedCallProjectionError(ValueError):
    """A source-owned named-call projection fact is absent or contradictory."""

    def __init__(self, code: str, path: str, reason: str) -> None:
        super().__init__(reason)
        self.code = code
        self.path = path
        self.reason = reason


@dataclass(frozen=True, slots=True)
class NamedArgumentProjection:
    ref: Any
    name: str
    key_span: tuple[int, int]
    full_span: tuple[int, int]
    value_ref: Any
    value_span: tuple[int, int]
    argument_index: int
    order_index: int
    call_child_index: int


@dataclass(frozen=True, slots=True)
class CallProjection:
    ref: Any
    call_form: str
    name: str
    call_span: tuple[int, int]
    receiver_ref: Any | None
    positional_refs: tuple[Any, ...]
    named_arguments: tuple[NamedArgumentProjection, ...]


@dataclass(frozen=True, slots=True)
class NamedCallProjectionPlan:
    calls: tuple[CallProjection, ...]
    named_arguments: tuple[NamedArgumentProjection, ...]
    occurrence_count: int
    raw_identity: bool
    _call_by_identity: Mapping[Any, CallProjection]
    _named_by_identity: Mapping[Any, NamedArgumentProjection]

    def call_for(self, ref: Any) -> CallProjection | None:
        return self._call_by_identity.get(_identity(ref, self.raw_identity))

    def named_for(self, ref: Any) -> NamedArgumentProjection | None:
        return self._named_by_identity.get(_identity(ref, self.raw_identity))


def _identity(ref: Any, raw_identity: bool) -> Any:
    return id(ref) if raw_identity else ref


def _validation_module() -> Any:
    module_name = "_adamas_named_call_arguments_wire_validation"
    existing = sys.modules.get(module_name)
    path = Path(__file__).with_name("source_closure_candidate_tree") / "named_call_arguments_validation.py"
    if existing is not None:
        if Path(existing.__file__).resolve() != path.resolve():
            raise NamedCallProjectionError(
                "NamedCallSourceIndexUnavailable", "$source", "named-call source index is bound to another file",
            )
        return existing
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise NamedCallProjectionError(
            "NamedCallSourceIndexUnavailable", "$source", "cannot load the fixed named-call source index",
        )
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException as error:
        sys.modules.pop(module_name, None)
        raise NamedCallProjectionError(
            "NamedCallSourceIndexUnavailable", "$source", "cannot initialize the named-call source index",
        ) from error
    return module


def discover_source_index(source_bytes: bytes) -> Any:
    """Return the independent source index or a typed fail-closed refusal."""
    if type(source_bytes) is not bytes:
        raise NamedCallProjectionError(
            "NamedCallSourceIndexUnavailable", "$source", "named-call source must be exact immutable bytes",
        )
    module = _validation_module()
    try:
        return module._SourceIndex(source_bytes)
    except (ValueError, UnicodeError) as error:
        raise NamedCallProjectionError(
            "NamedCallSourceIndexUnavailable", "$source", str(error),
        ) from error


def source_named_call_occurrence_count(source_bytes: bytes) -> int:
    return len(discover_source_index(source_bytes).occurrences)


def _span(raw: Any, label: str) -> tuple[int, int]:
    if type(raw) in (tuple, list) and len(raw) == 2:
        start, end = raw
    elif (
        type(raw) is dict
        and set(raw) == {"revision_ref", "start_byte", "end_byte"}
        and type(raw.get("revision_ref")) is str
        and raw.get("revision_ref") == "r0"
    ):
        start, end = raw["start_byte"], raw["end_byte"]
    else:
        raise NamedCallProjectionError(
            "MalformedNamedCallCandidate", label,
            "source span must be a two-endpoint range or exact authenticated r0 range",
        )
    if type(start) is not int or type(end) is not int or start < 0 or end < start:
        raise NamedCallProjectionError("MalformedNamedCallCandidate", label, "source span endpoints are invalid")
    return start, end


def _validate_and_build_plan(
    source_bytes: bytes,
    *,
    nodes: list[dict[str, Any]],
    children: list[list[int]],
    spans: list[tuple[int, int]],
    refs: list[Any],
    raw_identity: bool,
) -> NamedCallProjectionPlan:
    module = _validation_module()
    try:
        index = module._SourceIndex(source_bytes)
        module.validate_named_call_arguments_wire(nodes, children, spans, source_bytes)
    except (ValueError, UnicodeError, KeyError, TypeError, IndexError) as error:
        raise NamedCallProjectionError(
            "NamedCallOwnershipMismatch", "$tree", str(error),
        ) from error

    if not index.occurrences:
        return NamedCallProjectionPlan((), (), 0, raw_identity, MappingProxyType({}), MappingProxyType({}))

    call_indices: dict[tuple[int, int], list[int]] = {}
    named_indices: dict[int, list[int]] = {}
    for node_index, node in enumerate(nodes):
        if node.get("kind") == "Call":
            call_indices.setdefault(spans[node_index], []).append(node_index)
        elif node.get("kind") == "NamedArgument":
            try:
                key_start, _ = _span(node.get("name_span"), f"tree.nodes[{node_index}].name_span")
            except NamedCallProjectionError:
                raise
            named_indices.setdefault(key_start, []).append(node_index)

    occurrences_by_call: dict[int, list[tuple[Any, Any, int, int]]] = {}
    for occurrence in index.occurrences:
        call_fact = occurrence[0]
        occurrences_by_call.setdefault(id(call_fact), []).append(occurrence)

    calls: list[CallProjection] = []
    named_arguments: list[NamedArgumentProjection] = []
    call_lookup: dict[Any, CallProjection] = {}
    named_lookup: dict[Any, NamedArgumentProjection] = {}
    for occurrence_group in occurrences_by_call.values():
        call_fact = occurrence_group[0][0]
        call_span = (call_fact.start, call_fact.end)
        candidates = call_indices.get(call_span, [])
        if len(candidates) != 1:
            raise NamedCallProjectionError(
                "NamedCallOwnershipMismatch", "$tree", "source call has no unique candidate Call owner",
            )
        call_index = candidates[0]
        call_ref = refs[call_index]
        call_children = children[call_index]
        receiver_offset = 1 if call_fact.receiver is not None else 0
        if len(call_children) != len(call_fact.arguments) + receiver_offset:
            raise NamedCallProjectionError(
                "NamedCallOwnershipMismatch", f"tree.nodes[{call_index}].children", "candidate Call arity differs from source",
            )
        receiver_ref = refs[call_children[0]] if receiver_offset else None
        positional_refs: list[Any] = []
        named_for_call: list[NamedArgumentProjection] = []
        for call_fact_item, argument, argument_index, order_index in occurrence_group:
            del call_fact_item
            key_candidates = named_indices.get(argument.key_start, [])
            if len(key_candidates) != 1:
                raise NamedCallProjectionError(
                    "NamedCallOwnershipMismatch", "$tree", "source named key has no unique candidate NamedArgument",
                )
            named_index = key_candidates[0]
            value_index = children[named_index][0]
            call_child_index = argument_index + receiver_offset
            if call_child_index >= len(call_children) or call_children[call_child_index] != named_index:
                raise NamedCallProjectionError(
                    "NamedCallOwnershipMismatch", f"tree.nodes[{call_index}].children", "named argument is not in its source-owned Call slot",
                )
            named = NamedArgumentProjection(
                ref=refs[named_index],
                name=argument.key,
                key_span=(argument.key_start, argument.key_end),
                full_span=(argument.start, argument.end),
                value_ref=refs[value_index],
                value_span=(argument.value_start, argument.value_end),
                argument_index=argument_index,
                order_index=order_index,
                call_child_index=call_child_index,
            )
            named_for_call.append(named)
            named_arguments.append(named)
            named_lookup[_identity(named.ref, raw_identity)] = named

        named_indices_in_call = {item[2] for item in occurrence_group}
        for argument_index in range(len(call_fact.arguments)):
            if argument_index not in named_indices_in_call:
                positional_refs.append(refs[call_children[argument_index + receiver_offset]])

        # The byte-derived source guard requires a contiguous suffix; repeat
        # the relation here so the mapping plan owns the same explicit split.
        first_named_index = occurrence_group[0][2]
        if any(item[2] != first_named_index + item[3] for item in occurrence_group):
            raise NamedCallProjectionError(
                "NamedCallOwnershipMismatch", f"tree.nodes[{call_index}].children", "named arguments are not a contiguous suffix",
            )
        projection = CallProjection(
            ref=call_ref,
            call_form=call_fact.form,
            name=call_fact.name,
            call_span=call_span,
            receiver_ref=receiver_ref,
            positional_refs=tuple(positional_refs),
            named_arguments=tuple(named_for_call),
        )
        calls.append(projection)
        call_lookup[_identity(call_ref, raw_identity)] = projection

    calls.sort(key=lambda item: item.call_span)
    named_arguments.sort(key=lambda item: (item.full_span[0], item.order_index))
    if len(named_arguments) != len(index.occurrences):
        raise NamedCallProjectionError(
            "NamedCallOwnershipMismatch", "$tree", "not every source named occurrence has one projection record",
        )
    return NamedCallProjectionPlan(
        tuple(calls),
        tuple(named_arguments),
        len(index.occurrences),
        raw_identity,
        MappingProxyType(call_lookup),
        MappingProxyType(named_lookup),
    )


def build_raw_named_call_plan(source_bytes: bytes, root: dict[str, Any]) -> NamedCallProjectionPlan:
    """Validate one complete raw candidate tree and return its named-call plan."""
    if type(root) is not dict:
        raise NamedCallProjectionError("MalformedNamedCallCandidate", "$tree.root", "complete candidate root must be an object")
    nodes: list[dict[str, Any]] = []
    refs: list[Any] = []
    identity_to_index: dict[int, int] = {}
    pending = [root]
    while pending:
        node = pending.pop()
        if type(node) is not dict:
            raise NamedCallProjectionError("MalformedNamedCallCandidate", "$tree", "candidate child must be an object")
        identity = id(node)
        if identity in identity_to_index:
            raise NamedCallProjectionError("MalformedNamedCallCandidate", "$tree", "candidate root is cyclic or shares a child node")
        children = node.get("children")
        if type(children) is not list or any(type(child) is not dict for child in children):
            raise NamedCallProjectionError("MalformedNamedCallCandidate", "$tree", "candidate children must be an ordered object list")
        identity_to_index[identity] = len(nodes)
        nodes.append(node)
        refs.append(node)
        pending.extend(reversed(children))

    child_slots: list[list[int]] = []
    spans: list[tuple[int, int]] = []
    for node_index, node in enumerate(nodes):
        child_slots.append([identity_to_index[id(child)] for child in node["children"]])
        spans.append(_span(node.get("span"), f"tree.nodes[{node_index}].span"))

    # The legacy raw-root contract represents spans as two-item lists, while
    # the strict candidate-wire validator requires NamedArgument.name_span
    # to be an authenticated r0 object. It also omits empty block metadata
    # from generic-type nodes. Normalize only those legacy-neutral omissions
    # in the validator's shallow view; keep raw nodes and identity-backed refs.
    validation_nodes = nodes.copy()
    for node_index, node in enumerate(nodes):
        if node.get("kind") != "NamedArgument":
            continue
        key_start, key_end = _span(
            node.get("name_span"), f"tree.nodes[{node_index}].name_span",
        )
        validation_node = dict(node)
        validation_node["name_span"] = {
            "revision_ref": "r0",
            "start_byte": key_start,
            "end_byte": key_end,
        }
        if "block_parameters" not in validation_node:
            validation_node["block_parameters"] = []
        validation_nodes[node_index] = validation_node

    return _validate_and_build_plan(
        source_bytes,
        nodes=validation_nodes,
        children=child_slots,
        spans=spans,
        refs=refs,
        raw_identity=True,
    )


def build_authenticated_named_call_plan(source_bytes: bytes, graph: Any) -> NamedCallProjectionPlan:
    """Validate source ownership against a previously authenticated candidate graph."""
    try:
        by_slot = graph.by_slot
        refs = list(by_slot)
        if len(refs) != len(graph.nodes) or any(ref.slot != index or ref.arena_ref != "a0" for index, ref in enumerate(refs)):
            raise ValueError("candidate graph slots are not one fixed arena in source order")
        slot_by_ref = {ref: ref.slot for ref in refs}
        nodes = [graph.nodes[ref] for ref in refs]
        children: list[list[int]] = []
        spans: list[tuple[int, int]] = []
        for node_index, node in enumerate(nodes):
            raw_children = node.get("children")
            if type(raw_children) is not list:
                raise ValueError("authenticated node children are not an ordered array")
            child_slots: list[int] = []
            for child in raw_children:
                if type(child) is not dict or set(child) != {"arena_ref", "slot"}:
                    raise ValueError("authenticated child reference is malformed")
                child_ref = type(refs[0])(child["arena_ref"], child["slot"])
                if child_ref not in slot_by_ref:
                    raise ValueError("authenticated child reference is outside the graph")
                child_slots.append(slot_by_ref[child_ref])
            children.append(child_slots)
            span = node.get("span")
            if type(span) is not dict or span.get("revision_ref") != "r0":
                raise ValueError("authenticated source span is outside the selected revision")
            spans.append(_span((span.get("start_byte"), span.get("end_byte")), f"tree.nodes[{node_index}].span"))
    except (AttributeError, IndexError, KeyError, TypeError, ValueError) as error:
        raise NamedCallProjectionError("MalformedAuthenticatedCandidate", "$tree", str(error)) from error
    return _validate_and_build_plan(
        source_bytes,
        nodes=nodes,
        children=children,
        spans=spans,
        refs=refs,
        raw_identity=False,
    )


def validate_legacy_named_call_arguments_selector(
    selector: Any,
    *,
    profile: str,
    def_field_schema: str,
    ast_field_schema: str,
    other_selectors: Mapping[str, Any],
) -> bool:
    """Validate the explicit legacy source-span selector tuple."""
    if selector is not None and type(selector) is not str:
        raise NamedCallProjectionError(
            "UnsupportedNamedCallSelector", "$selector", "named-call selector must be exact text or null",
        )
    if selector is not None and selector != NAMED_CALL_ARGUMENTS_SCHEMA:
        raise NamedCallProjectionError(
            "UnsupportedNamedCallSelector", "$selector", "named-call selector is outside the fixed selector domain",
        )
    if selector is None:
        return False
    expected = ("source-span", "call-block-full-ast-v1", "generic-types-v2")
    observed = (profile, def_field_schema, ast_field_schema)
    active_other_selectors = {
        name: value for name, value in other_selectors.items() if value is not None
    }
    expected_visibility_composition = {
        "visibility_receiver_method_schema": "visibility-receiver-method-v1",
    }
    if (
        any(type(actual) is not type(wanted) or actual != wanted for actual, wanted in zip(observed, expected, strict=True))
        or active_other_selectors not in ({}, expected_visibility_composition)
    ):
        raise NamedCallProjectionError(
            "NamedCallSelectorProfileMismatch", "$selector",
            "named-call projection requires its isolated source-span tuple or exact visibility-method composition",
        )
    return True


def _typed_json_equal(left: Any, right: Any) -> bool:
    pending = [(left, right)]
    seen: set[tuple[int, int]] = set()
    while pending:
        actual, expected = pending.pop()
        if type(actual) is not type(expected):
            return False
        if type(actual) is dict:
            pair = (id(actual), id(expected))
            if pair in seen:
                # The parsed side is acyclic. A repeated pair therefore
                # indicates a cycle in a caller-carried schema object.
                return False
            seen.add(pair)
            if set(actual) != set(expected):
                return False
            pending.extend((actual[key], expected[key]) for key in actual)
        elif type(actual) is list:
            pair = (id(actual), id(expected))
            if pair in seen:
                return False
            seen.add(pair)
            if len(actual) != len(expected):
                return False
            pending.extend(zip(actual, expected, strict=True))
        elif actual != expected:
            return False
    return True


def _strict_json_object(raw: bytes) -> Any:
    def pairs(items: list[tuple[str, Any]]) -> dict[str, Any]:
        result: dict[str, Any] = {}
        for key, value in items:
            if key in result:
                raise ValueError("schema JSON contains a duplicate object key")
            result[key] = value
        return result

    def reject_constant(value: str) -> None:
        raise ValueError(f"schema JSON contains unsupported constant {value}")

    return json.loads(
        raw.decode("utf-8", "strict"),
        object_pairs_hook=pairs,
        parse_constant=reject_constant,
        parse_float=lambda _value: (_ for _ in ()).throw(ValueError("schema JSON cannot contain floating-point values")),
    )


def validate_active_named_call_arguments_route(
    *,
    selector: Any,
    candidate_schema_id: Any,
    candidate_route: Any,
    candidate_schema: Any,
    candidate_schema_sha256: Any,
    candidate_schema_bytes: Any,
    capture: Any,
) -> str:
    """Authenticate the supplied resolved route and loader-carried raw schema map.

    Returns the bound V4/V5 schema identity.  This helper performs no file
    access and accepts no resolver object as authority.
    """
    if selector is not None and type(selector) is not str:
        raise NamedCallProjectionError(
            "UnsupportedNamedCallSelector", "$selector", "named-call selector must be exact text or null",
        )
    if selector is not None and selector != NAMED_CALL_ARGUMENTS_SCHEMA:
        raise NamedCallProjectionError(
            "UnsupportedNamedCallSelector", "$selector", "named-call selector is outside the fixed selector domain",
        )
    if type(candidate_schema_id) is not str or candidate_schema_id not in _ROUTE_TUPLES:
        raise NamedCallProjectionError(
            "CandidateSchemaRouteMismatch", "$candidate_schema", "candidate schema identity is unknown",
        )
    expected = _ROUTE_TUPLES[candidate_schema_id]
    try:
        observed = tuple(getattr(candidate_route, field) for field in (
            "schema_id", "version", "map_path", "wire_schema", "view_schema", "run_schema",
        ))
    except Exception as error:
        raise NamedCallProjectionError(
            "CandidateSchemaRouteMismatch", "$candidate_schema", "resolved candidate schema route is incomplete",
        ) from error
    if len(observed) != len(expected) or any(
        type(actual) is not type(wanted) or actual != wanted
        for actual, wanted in zip(observed, expected, strict=True)
    ):
        raise NamedCallProjectionError(
            "CandidateSchemaRouteMismatch", "$candidate_schema", "resolved candidate schema route differs from its fixed tuple",
        )
    version = expected[1]
    if (
        type(candidate_schema) is not dict
        or type(candidate_schema.get("schema_id")) is not str
        or candidate_schema.get("schema_id") != candidate_schema_id
        or type(candidate_schema.get("version")) is not int
        or candidate_schema.get("version") != version
        or type(capture) is not dict
        or type(capture.get("schema_sha256")) is not str
        or type(candidate_schema_sha256) is not str
        or _SHA256.fullmatch(candidate_schema_sha256) is None
        or candidate_schema_sha256 != capture.get("schema_sha256")
    ):
        raise NamedCallProjectionError(
            "CandidateSchemaRouteMismatch", "$candidate_schema", "candidate schema or capture identity differs from its loader binding",
        )
    if version == 5:
        if (
            type(capture.get("candidate_schema_id")) is not str
            or capture.get("candidate_schema_id") != candidate_schema_id
            or type(capture.get("candidate_schema_version")) is not int
            or capture.get("candidate_schema_version") != version
        ):
            raise NamedCallProjectionError(
                "CandidateSchemaRouteMismatch", "$candidate_schema", "V5 capture identity differs from its resolved route",
            )
    elif "candidate_schema_id" in capture or "candidate_schema_version" in capture:
        raise NamedCallProjectionError(
            "CandidateSchemaRouteMismatch", "$candidate_schema", "V4 capture cannot carry V5 identity fields",
        )
    if (
        type(candidate_schema_bytes) is not bytes
        or len(candidate_schema_bytes) > MAX_SCHEMA_BYTES
        or hashlib.sha256(candidate_schema_bytes).hexdigest() != candidate_schema_sha256
    ):
        raise NamedCallProjectionError(
            "CandidateSchemaRouteMismatch", "$candidate_schema", "raw candidate schema bytes differ from the verified loader digest",
        )
    try:
        parsed = _strict_json_object(candidate_schema_bytes)
    except (UnicodeError, ValueError, TypeError, RecursionError) as error:
        raise NamedCallProjectionError(
            "CandidateSchemaRouteMismatch", "$candidate_schema", "raw candidate schema bytes are not strict JSON",
        ) from error
    if not _typed_json_equal(parsed, candidate_schema):
        raise NamedCallProjectionError(
            "CandidateSchemaRouteMismatch", "$candidate_schema", "raw candidate schema bytes do not encode the carried schema object",
        )
    return candidate_schema_id
