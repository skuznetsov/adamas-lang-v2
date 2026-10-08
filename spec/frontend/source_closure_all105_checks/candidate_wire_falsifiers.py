"""Repaired-digest adversaries for the authenticated candidate wire boundary."""

from __future__ import annotations

from copy import deepcopy
import hashlib
import json
from typing import Any

from tools.candidate.source_closure_candidate_tree import wire


class CandidateWireFalsifierError(AssertionError):
    """A repaired candidate artifact mutation escaped its wire validator."""


def _encode(value: Any) -> bytes:
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")


def _must_reject(materialized: Any, document: dict[str, Any], label: str) -> None:
    raw = _encode(document)
    try:
        wire.validate_artifact_bytes(
            raw,
            expected_sha256=hashlib.sha256(raw).hexdigest(),
            expected_member=materialized.candidate_expected_member,
            capture=materialized.candidate_capture,
            schema=materialized.candidate_schema,
            source_bytes=materialized.source_bytes,
        )
    except wire.CandidateWireError:
        return
    raise CandidateWireFalsifierError(f"repaired-digest {label} candidate artifact was accepted")


def check_repaired_digest_candidate_wire_mutations(materialized: Any) -> int:
    """Require graph, field, identity, and wrapper mutations to be rejected.

    The source bytes, member binding, capture, and schemas come from one
    publicly authenticated all-105 materialization. Each mutant only repairs
    its artifact SHA so validation reaches the production wire invariant.
    """

    document = wire.parse_json(
        materialized.candidate_artifact_bytes,
        cap=wire.MAX_ARTIFACT_BYTES_EACH,
        label="authenticated candidate falsifier source",
    )
    tree = document.get("tree") if type(document) is dict else None
    if type(tree) is not dict or type(tree.get("nodes")) is not list or not tree["nodes"]:
        raise CandidateWireFalsifierError("falsifier requires a complete authenticated candidate tree")

    unknown_kind = deepcopy(document)
    unknown_kind["tree"]["nodes"][0]["kind"] = "UnknownCandidateConstructor"
    _must_reject(materialized, unknown_kind, "unknown node kind")

    unknown_field = deepcopy(document)
    unknown_field["tree"]["nodes"][0]["unreviewed_semantic_fact"] = True
    _must_reject(materialized, unknown_field, "unknown node field")

    dangling = deepcopy(document)
    node = dangling["tree"]["nodes"][0]
    node["children"] = [{"arena_ref": "a0", "slot": dangling["tree"]["allocated_node_count"]}]
    _must_reject(materialized, dangling, "dangling child identity")

    missing_complete_tree = deepcopy(document)
    missing_complete_tree["tree"] = None
    _must_reject(materialized, missing_complete_tree, "Complete projection without a tree")

    forged_parse_status = deepcopy(document)
    forged_parse_status["parse"]["status"] = "Rejected"
    _must_reject(materialized, forged_parse_status, "forged rejected parse status with a published tree")

    forged_projection_status = deepcopy(document)
    forged_projection_status["projection"]["status"] = "Unsupported"
    _must_reject(materialized, forged_projection_status, "forged unsupported projection status with a published tree")

    forged_capture_head = deepcopy(document)
    head = forged_capture_head["capture"]["head"]
    forged_capture_head["capture"]["head"] = ("0" if head[0] != "0" else "1") + head[1:]
    _must_reject(materialized, forged_capture_head, "forged capture wrapper HEAD")

    return 7
