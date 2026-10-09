"""Exercise caller-bound refusal paths on one authenticated candidate pair."""

from __future__ import annotations

from copy import deepcopy
import hashlib
from typing import Any, Callable

from tools.candidate.source_closure_ast_comparison import constructor_mapping, leaf_mapping
from tools.candidate.source_closure_ast_comparison import normalize as normalize_module
from tools.candidate.source_closure_ast_comparison.normalize import normalize_member
from tools.candidate.source_closure_candidate_tree import wire


CONSTANT_ASSIGNMENT_SOURCE_KEY = (
    "src/adamas_v2.cr",
    4_943,
    "d9397924db1dd54ebed6b4503412daf01cf263e55d3ace80f8e2d1e71b807905",
)
VISIBILITY_MODIFIER_SOURCE_KEY = (
    "src/adamas_v2/frontend/source_revision.cr",
    2_628,
    "76be7bc929b004b8a9c8e3d98c88bc35dd5a3c84da2d3bea8482cd867ab7959f",
)
VISIBILITY_MODIFIER_CHILD_KIND_COUNTS = {"ClassDef": 1, "MethodDef": 2}


class NormalizerBoundaryFalsifierError(AssertionError):
    """A candidate authentication mutation did not fail closed."""


def _require_rejected(result: Any, label: str) -> None:
    if (
        getattr(result, "normalization_status", None) != "Rejected"
        or getattr(result, "tree", object()) is not None
        or getattr(result, "candidate_parse_status", object()) is not None
        or getattr(result, "candidate_projection_status", object()) is not None
        or getattr(result, "issue", None) is None
    ):
        raise NormalizerBoundaryFalsifierError(
            f"{label} did not return authentication Rejected with no trusted status/tree: {result!r}"
        )


def check_candidate_authentication_refusals(materialized: Any) -> int:
    """Reject wrong artifact/source/member/capture bindings before graph work.

    ``materialized`` must be produced by the public all105 input accessor. The
    paired Pin tree is intentionally not read or passed to ``normalize_member``.
    """

    pair = materialized.pair
    candidate = pair.candidate
    if candidate.parse_status != "Complete" or candidate.projection_status != "Complete":
        raise NormalizerBoundaryFalsifierError("boundary controls require an authenticated candidate-complete row")

    def call(
        *,
        artifact: bytes | None = None,
        expected_sha256: str | None = None,
        expected_member: dict[str, Any] | None = None,
        capture: dict[str, Any] | None = None,
        source_bytes: bytes | None = None,
    ) -> Any:
        return normalize_member(
            materialized.candidate_artifact_bytes if artifact is None else artifact,
            expected_artifact_sha256=(candidate.artifact_sha256 if expected_sha256 is None else expected_sha256),
            expected_member=(materialized.candidate_expected_member if expected_member is None else expected_member),
            capture=(materialized.candidate_capture if capture is None else capture),
            candidate_schema=materialized.candidate_schema,
            source_bytes=(materialized.source_bytes if source_bytes is None else source_bytes),
            pin_schema=materialized.pin_schema,
        )

    cases: tuple[tuple[str, Callable[[], Any]], ...] = (
        (
            "wrong caller-bound candidate artifact digest",
            lambda: call(expected_sha256="0" * 64),
        ),
        (
            "wrong caller-bound candidate member order",
            lambda: call(
                expected_member={**materialized.candidate_expected_member, "order": candidate.order + 1}
            ),
        ),
    )
    if not materialized.source_bytes:
        raise NormalizerBoundaryFalsifierError("candidate-complete source unexpectedly has no bytes")
    changed_source = bytes([materialized.source_bytes[0] ^ 1]) + materialized.source_bytes[1:]
    cases += (
        ("stale source bytes with unchanged authenticated member key", lambda: call(source_bytes=changed_source)),
    )
    changed_capture = deepcopy(materialized.candidate_capture)
    head = changed_capture.get("head")
    if type(head) is not str or len(head) != 40:
        raise NormalizerBoundaryFalsifierError("authenticated candidate capture has no 40-character producer HEAD")
    changed_capture["head"] = ("0" if head[0] != "0" else "1") + head[1:]
    cases += (("caller capture HEAD drift", lambda: call(capture=changed_capture)),)

    for label, action in cases:
        _require_rejected(action(), label)
    return len(cases)


def _reference_slot(value: Any, label: str) -> int:
    if type(value) is not dict or set(value) != {"arena_ref", "slot"}:
        raise NormalizerBoundaryFalsifierError(f"{label} is not a candidate node reference")
    if value["arena_ref"] != "a0" or type(value["slot"]) is not int:
        raise NormalizerBoundaryFalsifierError(f"{label} has an invalid candidate node identity")
    return value["slot"]


def _candidate_nodes(document: dict[str, Any]) -> tuple[list[dict[str, Any]], dict[int, dict[str, Any]]]:
    tree = document.get("tree")
    nodes = tree.get("nodes") if type(tree) is dict else None
    if type(nodes) is not list or not nodes:
        raise NormalizerBoundaryFalsifierError("constant-assignment controls require a complete candidate graph")
    by_slot: dict[int, dict[str, Any]] = {}
    for ordinal, node in enumerate(nodes):
        if type(node) is not dict:
            raise NormalizerBoundaryFalsifierError("candidate node table contains a non-object")
        slot = _reference_slot(node.get("ref"), f"candidate node {ordinal}.ref")
        if slot != ordinal or slot in by_slot:
            raise NormalizerBoundaryFalsifierError("candidate node identities are not unique allocation slots")
        by_slot[slot] = node
    return nodes, by_slot


def _constant_assignment(document: dict[str, Any], source_bytes: bytes) -> tuple[int, dict[str, Any], int, dict[str, Any], int, dict[str, Any]]:
    _, by_slot = _candidate_nodes(document)
    found: list[tuple[int, dict[str, Any], int, dict[str, Any], int, dict[str, Any]]] = []
    for assign_slot, assign in by_slot.items():
        if assign.get("kind") != "Assign" or type(assign.get("children")) is not list or len(assign["children"]) != 2:
            continue
        target_slot = _reference_slot(assign["children"][0], "Assign target")
        value_slot = _reference_slot(assign["children"][1], "Assign value")
        target = by_slot.get(target_slot)
        value = by_slot.get(value_slot)
        if type(target) is not dict or type(value) is not dict or target.get("kind") != "Path":
            continue
        raw_span = target.get("span")
        if type(raw_span) is not dict:
            continue
        start, end = raw_span.get("start_byte"), raw_span.get("end_byte")
        if type(start) is int and type(end) is int and source_bytes[start:end] == b"VERSION":
            found.append((assign_slot, assign, target_slot, target, value_slot, value))
    if len(found) != 1:
        raise NormalizerBoundaryFalsifierError(
            f"source-bound constant-assignment witness resolved to {len(found)} Assign(Path[VERSION], value) nodes"
        )
    return found[0]


def _repaired_document_call(
    materialized: Any,
    document: dict[str, Any],
    *,
    source_bytes: bytes | None = None,
    expected_member: dict[str, Any] | None = None,
) -> Any:
    raw = wire.canonical_json(document)
    return normalize_member(
        raw,
        expected_artifact_sha256=hashlib.sha256(raw).hexdigest(),
        expected_member=(materialized.candidate_expected_member if expected_member is None else expected_member),
        capture=materialized.candidate_capture,
        candidate_schema=materialized.candidate_schema,
        source_bytes=(materialized.source_bytes if source_bytes is None else source_bytes),
        pin_schema=materialized.pin_schema,
    )


def _expect_unsupported(
    result: Any,
    *,
    label: str,
    code: str,
    path: str,
    reason: str,
) -> None:
    issue = getattr(result, "issue", None)

    def issue_summary(value: Any) -> tuple[Any, Any, Any] | None:
        if value is None:
            return None
        return (
            getattr(value, "code", None),
            getattr(value, "path", None),
            getattr(value, "reason", None),
        )

    parse_issue = issue_summary(getattr(result, "candidate_parse_issue", None))
    projection_issue = issue_summary(getattr(result, "candidate_projection_issue", None))
    normalization_issue = issue_summary(issue)
    if (
        getattr(result, "candidate_parse_status", None) != "Complete"
        or getattr(result, "candidate_parse_issue", object()) is not None
        or getattr(result, "candidate_projection_status", None) != "Complete"
        or getattr(result, "candidate_projection_issue", object()) is not None
        or getattr(result, "normalization_status", None) != "Unsupported"
        or getattr(result, "tree", object()) is not None
        or issue is None
        or getattr(issue, "code", None) != code
        or getattr(issue, "path", None) != path
        or getattr(issue, "reason", None) != reason
    ):
        raise NormalizerBoundaryFalsifierError(
            f"{label} did not reach {code} at {path} with no tree: "
            f"parse={getattr(result, 'candidate_parse_status', None)!r}, "
            f"parse_issue={parse_issue!r}, "
            f"projection={getattr(result, 'candidate_projection_status', None)!r}, "
            f"projection_issue={projection_issue!r}, "
            f"normalization={getattr(result, 'normalization_status', None)!r}, "
            f"issue={normalization_issue!r}, tree_is_none={getattr(result, 'tree', object()) is None}"
        )


def _walk(value: Any):
    if type(value) is dict:
        yield value
        for child in value.values():
            yield from _walk(child)
    elif type(value) is list:
        for child in value:
            yield from _walk(child)


def _shift_candidate_ranges(document: dict[str, Any], insertion: int) -> None:
    """Rebase all explicit source ranges after one inserted source byte."""
    for value in _walk(document["tree"]):
        if "start_byte" not in value or "end_byte" not in value:
            continue
        for coordinate in ("start_byte", "end_byte"):
            offset = value[coordinate]
            if type(offset) is int and offset > insertion:
                value[coordinate] = offset + 1


def _shift_refs(value: Any, insertion_slot: int) -> None:
    if type(value) is dict:
        if set(value) == {"arena_ref", "slot"} and value.get("arena_ref") == "a0":
            if type(value.get("slot")) is int and value["slot"] >= insertion_slot:
                value["slot"] += 1
            return
        for child in value.values():
            _shift_refs(child, insertion_slot)
    elif type(value) is list:
        for child in value:
            _shift_refs(child, insertion_slot)


def _insert_node(document: dict[str, Any], insertion_slot: int, node: dict[str, Any]) -> None:
    tree = document["tree"]
    nodes = tree["nodes"]
    if type(insertion_slot) is not int or not 0 <= insertion_slot <= len(nodes):
        raise NormalizerBoundaryFalsifierError("candidate node insertion slot is outside its allocation table")
    _shift_refs(tree, insertion_slot)
    node["ref"] = {"arena_ref": "a0", "slot": insertion_slot}
    nodes.insert(insertion_slot, node)
    tree["allocated_node_count"] += 1


def _neutral_candidate_node(kind: str, span: dict[str, Any], children: list[dict[str, Any]]) -> dict[str, Any]:
    return {
        "ref": {"arena_ref": "a0", "slot": 0},
        "kind": kind,
        "span": deepcopy(span),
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
        "children": deepcopy(children),
        "block_parameters": [],
    }


def _changed_gap_document(materialized: Any, document: dict[str, Any]) -> tuple[dict[str, Any], bytes, dict[str, Any]]:
    source = materialized.source_bytes
    _, assign, _, target, _, value = _constant_assignment(document, source)
    target_end = target["span"]["end_byte"]
    value_start = value["span"]["start_byte"]
    if source[target_end:value_start] != b" = ":
        raise NormalizerBoundaryFalsifierError("source-bound constant assignment does not have the admitted original gap")
    changed_source = source[:target_end] + b" " + source[target_end:]
    _shift_candidate_ranges(document, target_end)
    changed_member = {
        **materialized.candidate_expected_member,
        "bytes": len(changed_source),
        "sha256": hashlib.sha256(changed_source).hexdigest(),
    }
    document["member"] = dict(changed_member)
    return document, changed_source, changed_member


def _wrong_owner_document(materialized: Any, document: dict[str, Any]) -> tuple[dict[str, Any], int]:
    _, by_slot = _candidate_nodes(document)
    assign_slot, assign, _, _, _, _ = _constant_assignment(document, materialized.source_bytes)
    parent_slot = next(
        (
            slot
            for slot, node in by_slot.items()
            if node.get("kind") == "NominalBody"
            and any(_reference_slot(child, "NominalBody child") == assign_slot for child in node.get("children", []))
        ),
        None,
    )
    if parent_slot is None:
        raise NormalizerBoundaryFalsifierError("constant assignment is not directly under a NominalBody")
    wrapper = _neutral_candidate_node("Expressions", assign["span"], [assign["ref"]])
    _insert_node(document, parent_slot, wrapper)
    shifted_parent = by_slot[parent_slot]
    shifted_parent["children"] = [{"arena_ref": "a0", "slot": parent_slot}]
    return document, _reference_slot(assign["ref"], "shifted Assign")


class _OwnerHelperAPI:
    def __init__(self, assignment_ref: Any, body_ref: Any, owner_ref: Any, later_ref: Any) -> None:
        self._parents = {assignment_ref: body_ref, body_ref: owner_ref, owner_ref: None, later_ref: owner_ref}
        self._nodes = {
            assignment_ref: {"kind": "Assign"},
            body_ref: {"kind": "NominalBody"},
            owner_ref: {"kind": "ModuleDef"},
            later_ref: {"kind": "Require"},
        }
        self._last_children = {owner_ref: later_ref}

    def parent(self, ref: Any) -> Any:
        return self._parents[ref]

    def node(self, ref: Any) -> dict[str, Any]:
        return self._nodes[ref]

    def last_child(self, ref: Any) -> Any:
        return self._last_children[ref]

    def unsupported(self, ref: Any, code: str, field: str, reason: str) -> None:
        raise constructor_mapping.MappingUnsupported(
            code,
            f"tree.nodes[a0:{ref.slot}].{field}",
            reason,
        )


def check_order_zero_constant_assignment_witness(inputs: Any, result: Any) -> dict[str, Any]:
    """Preserve the source-key-bound 97-object equality regression witness."""
    from tools.candidate.source_closure_ast_comparison.batch_rows import SourceKey

    path, source_size, source_sha = CONSTANT_ASSIGNMENT_SOURCE_KEY
    key = SourceKey(path, source_size, source_sha)
    pairs = [pair for pair in inputs.pairs if pair.key == key]
    if len(pairs) != 1:
        raise NormalizerBoundaryFalsifierError(f"order-zero constant-assignment SourceKey matched {len(pairs)} pairs")
    pair = pairs[0]
    if (
        pair.candidate.order != 0
        or pair.pin.ordinal != 1
        or type(pair.candidate.artifact_sha256) is not str
        or type(pair.pin.artifact_sha256) is not str
    ):
        raise NormalizerBoundaryFalsifierError("constant-assignment SourceKey lost its authenticated order-0 / Pin-1 artifact binding")
    rows = [row for row in result.rows if row.key == key]
    if len(rows) != 1:
        raise NormalizerBoundaryFalsifierError(f"order-zero constant-assignment matrix SourceKey matched {len(rows)} rows")
    row = rows[0]
    if (
        (row.candidate_order, row.pin_ordinal) != (0, 1)
        or row.candidate_parse_status != "Complete"
        or row.candidate_projection_status != "Complete"
        or row.candidate_artifact_sha256 != pair.candidate.artifact_sha256
        or row.pin_artifact_sha256 != pair.pin.artifact_sha256
        or not row.pin_tree_available
        or row.pin_object_count != 97
    ):
        raise NormalizerBoundaryFalsifierError("constant-assignment matrix row lost its paired 97-object Pin graph")
    if (
        row.normalization_status != "Complete"
        or row.comparison_status != "Equal"
        or row.comparison_object_pairs != 97
    ):
        raise NormalizerBoundaryFalsifierError(
            "order-zero constant assignment regression witness did not compare Equal over all 97 Pin objects: "
            f"{row.normalization_status}/{row.comparison_status} {row.comparison_path!r} {row.comparison_reason!r}"
        )
    return {"normalization_status": "Complete", "comparison_status": "Equal", "pin_object_count": 97}


def check_constant_assignment_normalizer_boundaries(materialized: Any) -> int:
    """Exercise repaired-digest constant-target guards on the source-key witness.

    These controls call the public normalizer boundary with the candidate
    artifact/source/schema only. The paired Pin graph is intentionally unused.
    The owner-final-child case is an explicitly helper-only control because an
    enclosing nominal mapper may reject malformed topology first.
    """
    key = materialized.pair.key
    if (key.path, key.source_bytes, key.source_sha256) != CONSTANT_ASSIGNMENT_SOURCE_KEY:
        raise NormalizerBoundaryFalsifierError("constant-assignment controls require the exact source-key-bound order-zero witness")
    if materialized.pair.candidate.order != 0 or materialized.pair.pin.ordinal != 1:
        raise NormalizerBoundaryFalsifierError("constant-assignment controls require paired candidate order 0 / Pin ordinal 1")
    candidate_sha256 = materialized.pair.candidate.artifact_sha256
    pin_sha256 = materialized.pair.pin.artifact_sha256
    if (
        type(candidate_sha256) is not str
        or hashlib.sha256(materialized.candidate_artifact_bytes).hexdigest() != candidate_sha256
    ):
        raise NormalizerBoundaryFalsifierError("constant-assignment controls received a different candidate artifact")
    if (
        type(pin_sha256) is not str
        or materialized.pin_tree is None
        or len(materialized.source_bytes) != key.source_bytes
        or hashlib.sha256(materialized.source_bytes).hexdigest() != key.source_sha256
    ):
        raise NormalizerBoundaryFalsifierError("constant-assignment controls lost their paired Pin artifact or source-byte binding")

    source = materialized.source_bytes
    original = wire.parse_json(
        materialized.candidate_artifact_bytes,
        cap=wire.MAX_ARTIFACT_BYTES_EACH,
        label="authenticated order-zero constant-assignment artifact",
    )
    assign_slot, _, _, path_node, _, _ = _constant_assignment(original, source)
    path_children = path_node.get("children")
    if type(path_children) is not list or len(path_children) != 1:
        raise NormalizerBoundaryFalsifierError("source-bound VERSION target is not one PathSegment")
    segment_slot = _reference_slot(path_children[0], "VERSION PathSegment")
    _, by_slot = _candidate_nodes(original)
    segment = by_slot.get(segment_slot)
    if type(segment) is not dict or segment.get("kind") != "PathSegment" or segment.get("name") != "VERSION":
        raise NormalizerBoundaryFalsifierError("source-bound VERSION target lost its simple PathSegment")
    segment_path = f"tree.nodes[a0:{segment_slot}].name"
    assign_path = f"tree.nodes[a0:{assign_slot}]"

    spelling = deepcopy(original)
    _, spelling_nodes = _candidate_nodes(spelling)
    spelling_nodes[segment_slot]["name"] = "VERSI0N"
    _expect_unsupported(
        _repaired_document_call(materialized, spelling),
        label="source-mismatching constant spelling",
        code="PathSourceMismatch",
        path=segment_path,
        reason="path component differs from its source token",
    )

    range_mutant = deepcopy(original)
    _, range_nodes = _candidate_nodes(range_mutant)
    start = range_nodes[segment_slot]["span"]["start_byte"]
    end = range_nodes[segment_slot]["span"]["end_byte"]
    if start + 1 >= end:
        raise NormalizerBoundaryFalsifierError("VERSION segment is too short for a discriminating range mutation")
    range_nodes[segment_slot]["span"]["start_byte"] = start + 1
    _expect_unsupported(
        _repaired_document_call(materialized, range_mutant),
        label="source-mismatching constant segment range",
        code="PathSourceMismatch",
        path=segment_path,
        reason="path component differs from its source token",
    )

    changed_gap, changed_source, changed_member = _changed_gap_document(materialized, deepcopy(original))
    _expect_unsupported(
        _repaired_document_call(
            materialized,
            changed_gap,
            source_bytes=changed_source,
            expected_member=changed_member,
        ),
        label="caller-rebound non-admitted assignment gap",
        code="UnsupportedAssignmentSyntax",
        path=f"{assign_path}.span",
        reason="only exact `target = value` assignment corridors are admitted",
    )

    wrong_owner, wrong_assign_slot = _wrong_owner_document(materialized, deepcopy(original))
    _expect_unsupported(
        _repaired_document_call(materialized, wrong_owner),
        label="reachable assignment with a non-NominalBody direct parent",
        code="UnsupportedAssignmentOwner",
        path=f"tree.nodes[a0:{wrong_assign_slot}].children",
        reason="Path-target assignment must be a direct member of the final NominalBody child of a ClassDef or ModuleDef",
    )

    class _Ref:
        def __init__(self, slot: int) -> None:
            self.slot = slot

        def __hash__(self) -> int:
            return hash(self.slot)

        def __eq__(self, other: Any) -> bool:
            return isinstance(other, _Ref) and self.slot == other.slot

    assignment_ref, body_ref, owner_ref, later_ref = (_Ref(index) for index in range(4))
    helper_api = _OwnerHelperAPI(assignment_ref, body_ref, owner_ref, later_ref)
    try:
        leaf_mapping._require_nominal_assignment_owner(helper_api, assignment_ref)
    except constructor_mapping.MappingUnsupported as exc:
        if (
            exc.code != "UnsupportedAssignmentOwner"
            or exc.path != f"tree.nodes[a0:{assignment_ref.slot}].children"
            or exc.reason != "Path-target assignment must be a direct member of the final NominalBody child of a ClassDef or ModuleDef"
        ):
            raise NormalizerBoundaryFalsifierError(f"helper-only non-final-body owner control refused unexpectedly: {exc!r}") from exc
    else:
        raise NormalizerBoundaryFalsifierError("helper-only non-final NominalBody owner was admitted")

    absolute = deepcopy(original)
    _, absolute_nodes = _candidate_nodes(absolute)
    absolute_nodes[_reference_slot(absolute_nodes[assign_slot]["children"][0], "Assign Path target")]["path_is_absolute"] = True
    _expect_unsupported(
        _repaired_document_call(materialized, absolute),
        label="absolute constant assignment target",
        code="UnsupportedAssignmentTarget",
        path=f"tree.nodes[a0:{assign_slot}].children",
        reason="only a local non-absolute one-segment constant Path is admitted as an assignment target",
    )

    qualified = deepcopy(original)
    _, qualified_by_slot = _candidate_nodes(qualified)
    _, _, qualified_path_slot, qualified_path, _, _ = _constant_assignment(qualified, source)
    old_segment_ref = qualified_path["children"][0]
    old_segment_slot = _reference_slot(old_segment_ref, "qualified target original segment")
    insert_at = qualified_path_slot
    extra_segment = _neutral_candidate_node("PathSegment", qualified_by_slot[old_segment_slot]["span"], [])
    extra_segment["name"] = "OTHER"
    _insert_node(qualified, insert_at, extra_segment)
    qualified_path["children"] = [old_segment_ref, {"arena_ref": "a0", "slot": insert_at}]
    qualified_assign_slot, _, _, _, _, _ = _constant_assignment(qualified, source)
    _expect_unsupported(
        _repaired_document_call(materialized, qualified),
        label="qualified constant assignment target",
        code="UnsupportedAssignmentTarget",
        path=f"tree.nodes[a0:{qualified_assign_slot}].children",
        reason="only a local non-absolute one-segment constant Path is admitted as an assignment target",
    )

    return 7


def _visibility_candidate(materialized: Any) -> tuple[dict[str, Any], Any, dict[int, dict[str, Any]]]:
    key = materialized.pair.key
    if (key.path, key.source_bytes, key.source_sha256) != VISIBILITY_MODIFIER_SOURCE_KEY:
        raise NormalizerBoundaryFalsifierError("visibility controls require the source-key-bound order-1 source_revision.cr row")
    if materialized.pair.candidate.order != 1 or materialized.pair.pin.ordinal != 2:
        raise NormalizerBoundaryFalsifierError("visibility controls require candidate order 1 paired with Pin ordinal 2")
    candidate_sha256 = materialized.pair.candidate.artifact_sha256
    pin_sha256 = materialized.pair.pin.artifact_sha256
    if (
        type(candidate_sha256) is not str
        or hashlib.sha256(materialized.candidate_artifact_bytes).hexdigest() != candidate_sha256
    ):
        raise NormalizerBoundaryFalsifierError("visibility controls received a different candidate artifact")
    if (
        type(pin_sha256) is not str
        or materialized.pin_tree is None
        or len(materialized.source_bytes) != key.source_bytes
        or hashlib.sha256(materialized.source_bytes).hexdigest() != key.source_sha256
    ):
        raise NormalizerBoundaryFalsifierError("visibility controls lost their source or paired Pin identity binding")
    if materialized.pair.candidate.parse_status != "Complete" or materialized.pair.candidate.projection_status != "Complete":
        raise NormalizerBoundaryFalsifierError("visibility controls require the authenticated candidate Complete frontier")

    document = wire.validate_artifact_bytes(
        materialized.candidate_artifact_bytes,
        expected_sha256=candidate_sha256,
        expected_member=materialized.candidate_expected_member,
        capture=materialized.candidate_capture,
        schema=materialized.candidate_schema,
        source_bytes=materialized.source_bytes,
    )
    graph = normalize_module._graph.build_candidate_graph(document, materialized.candidate_schema)
    _, by_slot = _candidate_nodes(document)
    wrapper_child_kinds = _visibility_wrapper_child_kinds(graph, by_slot)
    ref_type = type(graph.root)
    for wrapper_slot, child_kind in wrapper_child_kinds.items():
        wrapper_ref = ref_type("a0", wrapper_slot)
        wrapper = graph.nodes[wrapper_ref]
        child_refs = [ref_type(item["arena_ref"], item["slot"]) for item in wrapper["children"]]
        child_ref = child_refs[0]
        body_ref = graph.parent_of[wrapper_ref]
        owner_ref = graph.parent_of[body_ref] if body_ref is not None else None
        expected_owner_kind = "ModuleDef" if child_kind == "ClassDef" else "ClassDef"
        if (
            body_ref is None
            or graph.nodes[body_ref]["kind"] != "NominalBody"
            or owner_ref is None
            or graph.nodes[owner_ref]["kind"] != expected_owner_kind
            or graph.parent_of[child_ref] != wrapper_ref
            or _reference_slot(graph.nodes[owner_ref]["children"][-1], "visibility owner final child") != body_ref.slot
        ):
            raise NormalizerBoundaryFalsifierError(f"visibility wrapper a0:{wrapper_slot} lost its direct final-body owner chain")
        start, end = wrapper["span"]["start_byte"], wrapper["span"]["end_byte"]
        child_start, child_end = graph.nodes[child_ref]["span"]["start_byte"], graph.nodes[child_ref]["span"]["end_byte"]
        if (
            wrapper["visibility"] != "Private"
            or not start < child_start < child_end
            or end != child_end
            or materialized.source_bytes[start:child_start] != b"private "
        ):
            raise NormalizerBoundaryFalsifierError(f"visibility wrapper a0:{wrapper_slot} lost its source-owned Private geometry")
    return document, graph, by_slot


def _visibility_wrapper_child_kinds(graph: Any, by_slot: dict[int, dict[str, Any]]) -> dict[int, str]:
    """Derive wrapper slots from the authenticated graph, not old capture identities."""
    ref_type = type(graph.root)
    result: dict[int, str] = {}
    for slot, node in by_slot.items():
        if node.get("kind") != "VisibilityModifier":
            continue
        children = node.get("children")
        if type(children) is not list or len(children) != 1:
            raise NormalizerBoundaryFalsifierError(f"visibility wrapper a0:{slot} changed its admitted child shape")
        child_slot = _reference_slot(children[0], "visibility wrapper child")
        child_kind = graph.nodes[ref_type("a0", child_slot)]["kind"]
        if child_kind not in ("ClassDef", "MethodDef"):
            raise NormalizerBoundaryFalsifierError(f"visibility wrapper a0:{slot} changed its admitted child kind")
        result[slot] = child_kind
    observed_counts = {
        kind: sum(child_kind == kind for child_kind in result.values())
        for kind in VISIBILITY_MODIFIER_CHILD_KIND_COUNTS
    }
    if observed_counts != VISIBILITY_MODIFIER_CHILD_KIND_COUNTS:
        raise NormalizerBoundaryFalsifierError(f"visibility witness child-kind census changed: {observed_counts}")
    return result


def _visibility_context(materialized: Any, graph: Any) -> tuple[Any, Any, Any]:
    mapping = normalize_module._mapping
    source_index = normalize_module._locations.SourceIndex(materialized.source_bytes)
    context = mapping._Context(
        graph,
        materialized.source_bytes,
        materialized.pin_schema,
        VISIBILITY_MODIFIER_SOURCE_KEY[0],
        source_index,
    )
    api = mapping._MappingAPI(context)
    definition_family = mapping._family("definition_mapping")
    return context, api, definition_family


def _pin_effective_field_names(schema: dict[str, Any], short_type: str) -> tuple[str, ...]:
    rows = {row["name"]: row for row in schema["classes"]}
    chain: list[dict[str, Any]] = []
    row = rows.get(short_type)
    if row is None:
        raise NormalizerBoundaryFalsifierError(f"Pin schema is missing Crystal::{short_type}")
    while row is not None:
        chain.append(row)
        parent = row["parent"]
        row = None if parent is None else rows.get(parent)
        if parent is not None and row is None:
            raise NormalizerBoundaryFalsifierError(f"Pin schema has an unbound parent {parent!r} for {short_type}")
    fields: list[dict[str, Any]] = []
    for class_row in reversed(chain):
        for field in class_row["direct_fields"]:
            for index, prior in enumerate(fields):
                if prior["name"] == field["name"]:
                    fields[index] = field
                    break
            else:
                fields.append(field)
    return tuple(field["name"] for field in fields)


def _pin_enum_value(schema: dict[str, Any], domain_name: str, declared_type: str, variant_name: str) -> dict[str, Any]:
    domains = [domain for domain in schema["enum_domains"] if domain["name"] == domain_name]
    if len(domains) != 1:
        raise NormalizerBoundaryFalsifierError(f"Pin schema does not uniquely bind enum {domain_name}")
    variants = [variant for variant in domains[0]["variants"] if variant["name"] == variant_name]
    if len(variants) != 1 or type(variants[0]["value"]) is not int:
        raise NormalizerBoundaryFalsifierError(f"Pin schema does not uniquely bind enum {domain_name}::{variant_name}")
    return {"$enum": domain_name, "declared_type": declared_type, "name": variant_name, "value": variants[0]["value"]}


def _expect_mapping_refusal(
    action: Callable[[], Any],
    *,
    label: str,
    code: str,
    path: str,
    reason: str,
) -> None:
    mapping_error = normalize_module._mapping.MappingUnsupported
    try:
        action()
    except mapping_error as exc:
        if (exc.code, exc.path, exc.reason) != (code, path, reason):
            raise NormalizerBoundaryFalsifierError(f"{label} reached a different helper refusal: {exc!r}") from exc
    else:
        raise NormalizerBoundaryFalsifierError(f"{label} did not reach {code} at {path}")


def check_visibility_modifier_helper_construction(materialized: Any) -> int:
    """Check wrapper fields with a child sentinel; this is helper-only, not parity evidence."""
    _, graph, by_slot = _visibility_candidate(materialized)
    context, base_api, definition_family = _visibility_context(materialized, graph)
    mapping = normalize_module._mapping
    source_index = context.source_index
    ref_type = type(graph.root)
    assertion_count = 0

    class SentinelMapAPI(type(base_api)):
        def __init__(self, ctx: Any, target_ref: Any, sentinel: Any) -> None:
            super().__init__(ctx)
            self.target_ref = target_ref
            self.sentinel = sentinel
            self.calls: list[Any] = []

        def map_node(self, ref: Any) -> Any:
            self.calls.append(ref)
            if ref != self.target_ref:
                raise NormalizerBoundaryFalsifierError("visibility helper mapped an unexpected candidate child")
            return self.sentinel

    wrapper_child_kinds = _visibility_wrapper_child_kinds(graph, by_slot)
    for wrapper_slot, child_kind in wrapper_child_kinds.items():
        wrapper_ref = ref_type("a0", wrapper_slot)
        child_ref = ref_type("a0", _reference_slot(graph.nodes[wrapper_ref]["children"][0], "visibility child"))
        child_end = {
            "$record": "Crystal::Location",
            "fields": [
                {"name": "filename", "value": "child-end-sentinel"},
                {"name": "line_number", "value": 700 + wrapper_slot},
                {"name": "column_number", "value": 9},
            ],
        }
        child_sentinel = mapping._PinObject(f"Crystal::{child_kind}", {"end_location": child_end})
        api = SentinelMapAPI(context, child_ref, child_sentinel)
        result = definition_family._visibility_modifier(context, wrapper_ref, api)
        if api.calls != [child_ref]:
            raise NormalizerBoundaryFalsifierError(f"visibility helper a0:{wrapper_slot} did not map exactly its sole child")
        assertion_count += 1
        if result.type_name != "Crystal::VisibilityModifier" or result.values.get("exp") is not child_sentinel:
            raise NormalizerBoundaryFalsifierError(f"visibility helper a0:{wrapper_slot} lost its Pin type or child identity")
        assertion_count += 1
        if result.values.get("end_location") is not child_end:
            raise NormalizerBoundaryFalsifierError(f"visibility helper a0:{wrapper_slot} did not preserve child end-location identity")
        assertion_count += 1
        if tuple(result.values) != _pin_effective_field_names(materialized.pin_schema, "VisibilityModifier"):
            raise NormalizerBoundaryFalsifierError(f"visibility helper a0:{wrapper_slot} did not emit the Pin-schema field order")
        assertion_count += 1

        wrapper_start = graph.nodes[wrapper_ref]["span"]["start_byte"]
        source_location = source_index.at_boundary(wrapper_start)
        expected_location = {
            "$record": "Crystal::Location",
            "fields": [
                {"name": "filename", "value": VISIBILITY_MODIFIER_SOURCE_KEY[0]},
                {"name": "line_number", "value": source_location.line},
                {"name": "column_number", "value": source_location.column},
            ],
        }
        if result.values.get("location") != expected_location:
            raise NormalizerBoundaryFalsifierError(f"visibility helper a0:{wrapper_slot} location is not source-derived")
        assertion_count += 1
        if (
            result.values.get("modifier") != _pin_enum_value(materialized.pin_schema, "Crystal::Visibility", "Visibility", "Private")
            or result.values.get("visibility") != _pin_enum_value(materialized.pin_schema, "Crystal::Visibility", "Visibility", "Public")
            or result.values.get("doc") is not None
            or result.values.get("name_location") is not None
            or result.values.get("name_size") != 0
        ):
            raise NormalizerBoundaryFalsifierError(f"visibility helper a0:{wrapper_slot} changed its modifier/default fields")
        assertion_count += 1
    return assertion_count


def _rebound_visibility_source(
    materialized: Any,
    document: dict[str, Any],
    replacement: bytes,
    wrapper_start: int,
    child_start: int,
) -> tuple[dict[str, Any], bytes, dict[str, Any]]:
    source = materialized.source_bytes
    if replacement == source[wrapper_start:child_start] or len(replacement) != child_start - wrapper_start:
        raise NormalizerBoundaryFalsifierError("visibility source mutation must replace the exact fixed-width keyword gap")
    changed_source = source[:wrapper_start] + replacement + source[child_start:]
    changed_member = {
        **materialized.candidate_expected_member,
        "bytes": len(changed_source),
        "sha256": hashlib.sha256(changed_source).hexdigest(),
    }
    changed_document = deepcopy(document)
    changed_document["member"] = dict(changed_member)
    return changed_document, changed_source, changed_member


def _moved_visibility_parent_document(document: dict[str, Any], wrapper_slot: int) -> tuple[dict[str, Any], int]:
    moved = deepcopy(document)
    _, by_slot = _candidate_nodes(moved)
    wrapper = by_slot.get(wrapper_slot)
    if type(wrapper) is not dict:
        raise NormalizerBoundaryFalsifierError("moved-owner control lost its selected visibility wrapper")
    body_slot = next(
        (
            slot
            for slot, node in by_slot.items()
            if node.get("kind") == "NominalBody"
            and any(_reference_slot(child, "visibility body child") == wrapper_slot for child in node["children"])
        ),
        None,
    )
    if body_slot is None:
        raise NormalizerBoundaryFalsifierError("moved-owner control cannot find the wrapper's direct NominalBody")
    insertion_slot = body_slot
    new_wrapper_slot = wrapper_slot + int(wrapper_slot >= insertion_slot)
    new_body_slot = body_slot + 1
    wrapper_span = deepcopy(wrapper["span"])
    expression = _neutral_candidate_node("Expressions", wrapper_span, [])
    _insert_node(moved, insertion_slot, expression)
    expression["children"] = [{"arena_ref": "a0", "slot": new_wrapper_slot}]
    _, shifted = _candidate_nodes(moved)
    body = shifted[new_body_slot]
    replaced = 0
    for index, child in enumerate(body["children"]):
        if _reference_slot(child, "shifted NominalBody child") == new_wrapper_slot:
            body["children"][index] = {"arena_ref": "a0", "slot": insertion_slot}
            replaced += 1
    if replaced != 1:
        raise NormalizerBoundaryFalsifierError("moved-owner control did not reparent exactly one wrapper edge")
    return moved, new_wrapper_slot


def check_visibility_modifier_normalizer_boundaries(materialized: Any) -> int:
    """Exercise repaired-digest visibility guards through the public normalizer."""
    document, graph, by_slot = _visibility_candidate(materialized)
    wrapper_child_kinds = _visibility_wrapper_child_kinds(graph, by_slot)
    class_wrappers = [slot for slot, child_kind in wrapper_child_kinds.items() if child_kind == "ClassDef"]
    if len(class_wrappers) != 1:
        raise NormalizerBoundaryFalsifierError("visibility boundary controls require one source-bound ClassDef wrapper")
    wrapper_slot = class_wrappers[0]
    wrapper = by_slot[wrapper_slot]
    child_slot = _reference_slot(wrapper["children"][0], "visibility wrapper child")
    wrapper_path = f"tree.nodes[a0:{wrapper_slot}]"
    start = wrapper["span"]["start_byte"]
    end = wrapper["span"]["end_byte"]
    child_start = by_slot[child_slot]["span"]["start_byte"]
    child_end = by_slot[child_slot]["span"]["end_byte"]
    cases = 0

    protected = deepcopy(document)
    _, protected_nodes = _candidate_nodes(protected)
    protected_nodes[wrapper_slot]["visibility"] = "Protected"
    _expect_unsupported(
        _repaired_document_call(materialized, protected),
        label="Protected candidate wrapper over source-private member",
        code="UnsupportedVisibilityModifier",
        path=f"{wrapper_path}.visibility",
        reason="only a source-matched Private visibility wrapper is admitted",
    )
    cases += 1

    for spelling in (b"Private ", b"privateX"):
        changed_document, changed_source, changed_member = _rebound_visibility_source(
            materialized, document, spelling, start, child_start
        )
        _expect_unsupported(
            _repaired_document_call(
                materialized,
                changed_document,
                source_bytes=changed_source,
                expected_member=changed_member,
            ),
            label=f"caller-rebound visibility spelling {spelling!r}",
            code="VisibilityModifierSourceMismatch",
            path=f"{wrapper_path}.span",
            reason="wrapper must start at `private ` and end at the exact end of its sole child",
        )
        cases += 1

    shifted_start = deepcopy(document)
    _, shifted_nodes = _candidate_nodes(shifted_start)
    shifted_nodes[wrapper_slot]["span"]["start_byte"] = start + 1
    wrapper_ref = type(graph.root)("a0", wrapper_slot)
    body_ref = graph.parent_of.get(wrapper_ref)
    if body_ref is None or graph.nodes[body_ref]["kind"] != "NominalBody":
        raise NormalizerBoundaryFalsifierError("shifted-start control lost the wrapper's direct NominalBody")
    body = shifted_nodes.get(body_ref.slot)
    if type(body) is not dict or body["span"]["start_byte"] != start:
        raise NormalizerBoundaryFalsifierError("shifted-start control cannot repair the first-child NominalBody anchor")
    # The wrapper is the body's first child. Move the body anchor with it so
    # the constructor-slot geometry passes and the wrapper's source guard is
    # the first applicable refusal.
    body["span"]["start_byte"] = start + 1
    _expect_unsupported(
        _repaired_document_call(materialized, shifted_start),
        label="visibility wrapper start shifted past its keyword",
        code="VisibilityModifierSourceMismatch",
        path=f"{wrapper_path}.span",
        reason="wrapper must start at `private ` and end at the exact end of its sole child",
    )
    cases += 1

    extended_end = deepcopy(document)
    _, extended_nodes = _candidate_nodes(extended_end)
    body_ref = graph.parent_of.get(type(graph.root)("a0", wrapper_slot))
    if body_ref is None:
        raise NormalizerBoundaryFalsifierError("end-mismatch control lost the wrapper's parent")
    body_children = graph.nodes[body_ref]["children"]
    wrapper_index = next(
        (index for index, item in enumerate(body_children) if _reference_slot(item, "NominalBody child") == wrapper_slot),
        None,
    )
    if wrapper_index is None or wrapper_index + 1 >= len(body_children):
        raise NormalizerBoundaryFalsifierError("end-mismatch control requires a following sibling to preserve wire containment")
    next_sibling_slot = _reference_slot(body_children[wrapper_index + 1], "NominalBody next sibling")
    next_sibling_start = by_slot[next_sibling_slot]["span"]["start_byte"]
    if child_end + 1 >= next_sibling_start:
        raise NormalizerBoundaryFalsifierError("one-byte wrapper extension would overlap the next nominal member")
    extended_nodes[wrapper_slot]["span"]["end_byte"] = child_end + 1
    _expect_unsupported(
        _repaired_document_call(materialized, extended_end),
        label="visibility wrapper end extended past child end",
        code="VisibilityModifierSourceMismatch",
        path=f"{wrapper_path}.span",
        reason="wrapper must start at `private ` and end at the exact end of its sole child",
    )
    cases += 1

    nonneutral = deepcopy(document)
    _, nonneutral_nodes = _candidate_nodes(nonneutral)
    nonneutral_nodes[wrapper_slot]["is_abstract"] = True
    _expect_unsupported(
        _repaired_document_call(materialized, nonneutral),
        label="inapplicable VisibilityModifier abstract flag",
        code="NonNeutralCandidateFact",
        path=f"{wrapper_path}.is_abstract",
        reason="field is inapplicable to VisibilityModifier and must retain its explicit neutral value False",
    )
    cases += 1

    wrong_child = deepcopy(document)
    _, wrong_child_nodes = _candidate_nodes(wrong_child)
    wrong_child_nodes[child_slot]["kind"] = "Nop"
    _expect_unsupported(
        _repaired_document_call(materialized, wrong_child),
        label="visibility wrapper with a wire-valid unsupported child kind",
        code="UnsupportedVisibilityChild",
        path=f"{wrapper_path}.children",
        reason="only ClassDef-under-ModuleDef and MethodDef-under-ClassDef Private wrappers are admitted",
    )
    cases += 1

    moved_owner, moved_wrapper_slot = _moved_visibility_parent_document(document, wrapper_slot)
    _expect_unsupported(
        _repaired_document_call(materialized, moved_owner),
        label="wire-valid reachable wrapper moved below an Expressions node",
        code="UnsupportedVisibilityOwner",
        path=f"tree.nodes[a0:{moved_wrapper_slot}].children",
        reason="Private wrapper must be a direct child of a nominal body",
    )
    cases += 1
    return cases


def check_visibility_modifier_helper_guard_controls(materialized: Any) -> int:
    """Exercise arity/final-body branches with explicit helper-only API substitutions."""
    _, graph, by_slot = _visibility_candidate(materialized)
    context, base_api, definition_family = _visibility_context(materialized, graph)
    ref_type = type(graph.root)
    wrapper_child_kinds = _visibility_wrapper_child_kinds(graph, by_slot)
    class_wrappers = [slot for slot, child_kind in wrapper_child_kinds.items() if child_kind == "ClassDef"]
    if len(class_wrappers) != 1:
        raise NormalizerBoundaryFalsifierError("visibility helper controls require one source-bound ClassDef wrapper")
    wrapper_slot = class_wrappers[0]
    wrapper_ref = ref_type("a0", wrapper_slot)
    body_ref = graph.parent_of[wrapper_ref]
    owner_ref = graph.parent_of[body_ref]
    count = 0

    class ArityAPI(type(base_api)):
        def children(self, ref: Any) -> list[Any]:
            return [] if ref == wrapper_ref else super().children(ref)

    _expect_mapping_refusal(
        lambda: definition_family._visibility_modifier(context, wrapper_ref, ArityAPI(context)),
        label="helper-only zero-child visibility wrapper",
        code="MalformedVisibilityModifier",
        path=f"tree.nodes[a0:{wrapper_slot}].children",
        reason="Private visibility wrapper must own exactly one nominal member",
    )
    count += 1

    class NonFinalBodyAPI(type(base_api)):
        def last_child(self, ref: Any) -> Any | None:
            if ref == owner_ref:
                owner_children = super().children(ref)
                return owner_children[0] if owner_children else None
            return super().last_child(ref)

    _expect_mapping_refusal(
        lambda: definition_family._visibility_modifier(context, wrapper_ref, NonFinalBodyAPI(context)),
        label="helper-only owner whose NominalBody is not its reported final child",
        code="UnsupportedVisibilityOwner",
        path=f"tree.nodes[a0:{wrapper_slot}].children",
        reason="wrapper, member, and final nominal-body owner must match an admitted direct ownership chain",
    )
    count += 1
    return count
