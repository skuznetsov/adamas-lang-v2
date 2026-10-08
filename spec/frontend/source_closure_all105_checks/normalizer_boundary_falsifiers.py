"""Exercise caller-bound refusal paths on one authenticated candidate pair."""

from __future__ import annotations

from copy import deepcopy
import hashlib
from typing import Any, Callable

from tools.candidate.source_closure_ast_comparison import constructor_mapping, leaf_mapping
from tools.candidate.source_closure_ast_comparison.normalize import normalize_member
from tools.candidate.source_closure_candidate_tree import wire


CONSTANT_ASSIGNMENT_SOURCE_KEY = (
    "src/adamas_v2.cr",
    4_943,
    "d9397924db1dd54ebed6b4503412daf01cf263e55d3ace80f8e2d1e71b807905",
)
CONSTANT_ASSIGNMENT_CANDIDATE_SHA256 = "7f983fd9911b6477bc2580d9a7cc12dea4257813f8be370dcabfbba06675cbfe"
CONSTANT_ASSIGNMENT_PIN_SHA256 = "75e8f092f6c9f93a799be9346969709e04e31bb5bd36ae4791557c2af4b7c82a"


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
            f"{label} did not reach {code} at {path} with no tree: {result!r}"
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
    """Keep order-zero status conditional while binding it to its exact source key.

    A successful whole-row result must cover all 97 Pin objects. A later typed
    Unsupported result remains diagnostic progress and is reported in the
    matrix; this check does not predict whole-file completion.
    """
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
        or pair.candidate.artifact_sha256 != CONSTANT_ASSIGNMENT_CANDIDATE_SHA256
        or pair.pin.artifact_sha256 != CONSTANT_ASSIGNMENT_PIN_SHA256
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
        or row.candidate_artifact_sha256 != CONSTANT_ASSIGNMENT_CANDIDATE_SHA256
        or row.pin_artifact_sha256 != CONSTANT_ASSIGNMENT_PIN_SHA256
        or not row.pin_tree_available
        or row.pin_object_count != 97
    ):
        raise NormalizerBoundaryFalsifierError("constant-assignment matrix row lost its paired 97-object Pin graph")
    if row.normalization_status == "Complete":
        if row.comparison_status != "Equal" or row.comparison_object_pairs != 97:
            raise NormalizerBoundaryFalsifierError("Complete order-zero assignment did not compare Equal over all 97 Pin objects")
        return {"normalization_status": "Complete", "comparison_status": "Equal", "pin_object_count": 97}
    if row.normalization_status == "Unsupported":
        issue = row.normalization_issue
        if issue is None or row.comparison_status != "NotAttempted":
            raise NormalizerBoundaryFalsifierError("conditional order-zero refusal lacks its typed issue or skipped comparison")
        return {
            "normalization_status": "Unsupported",
            "comparison_status": "NotAttempted",
            "issue_code": issue.code,
            "issue_path": issue.path,
            "issue_reason": issue.message,
            "pin_object_count": 97,
        }
    raise NormalizerBoundaryFalsifierError(
        f"order-zero constant assignment left the conditional Complete/Unsupported frontier: "
        f"{row.normalization_status}/{row.comparison_status}"
    )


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
    if (
        materialized.pair.candidate.artifact_sha256 != CONSTANT_ASSIGNMENT_CANDIDATE_SHA256
        or hashlib.sha256(materialized.candidate_artifact_bytes).hexdigest() != CONSTANT_ASSIGNMENT_CANDIDATE_SHA256
    ):
        raise NormalizerBoundaryFalsifierError("constant-assignment controls received a different candidate artifact")
    if (
        materialized.pair.pin.artifact_sha256 != CONSTANT_ASSIGNMENT_PIN_SHA256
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
