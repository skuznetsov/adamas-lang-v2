#!/usr/bin/env python3
"""Offline falsifiers for authenticated candidate-to-Pin AST normalization."""

from __future__ import annotations

import copy
import hashlib
import json
from pathlib import Path
import sys
from types import SimpleNamespace
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from tools.candidate.source_closure_ast_comparison.compare import (  # noqa: E402
    Equal,
    Mismatch,
    ProjectionUnsupported,
    compare_graphs,
)
from tools.candidate.source_closure_ast_comparison.normalize import (  # noqa: E402
    NormalizationResult,
    normalize_member,
)
from tools.candidate.source_closure_ast_comparison.candidate_graph import NodeRef  # noqa: E402
from tools.candidate.source_closure_ast_comparison.constructor_mapping import (  # noqa: E402
    _Context,
    _PinObject,
    _from_slots,
)
from tools.candidate.source_closure_ast_comparison.locations import SourceIndex  # noqa: E402
from tools.candidate.source_closure_candidate_schema import (  # noqa: E402
    load_verified_schema_binding,
)
from spec.frontend import check_source_closure_ast_comparison as comparator_controls  # noqa: E402


PASS_COUNT = 0

SEMANTIC_NODE_FIELDS = (
    "kind",
    "span",
    "name",
    "value",
    "call_form",
    "name_span",
    "path_is_absolute",
    "is_struct",
    "is_abstract",
    "visibility",
    "end_span",
    "integer_literal",
    "header_span",
    "children",
    "block_parameters",
)
TREE_TRANSPORT_FIELDS = ("revision_ref", "arena_ref", "allocated_node_count")

PIN_BASE = Path(
    "/private/tmp/adamas-v2-current-closure-pin-schema-20261008-01/"
    "all105-capture-preflight-20261008-02"
)
CANDIDATE_RUN = Path(
    "/private/tmp/adamas-v2-candidate-tree-producer-preflight-20261008-08/full-run"
)
CANDIDATE_INDEX_SHA256 = "793060d02e80492a099caa899e14177e2f1a3df91539eee6da38dbf40fd38a62"
PIN_SCHEMA_PATH = ROOT / "tools/oracle/pin_full_ast_projection/schema-v1.json"

PIN = {
    "version": "1.21.1",
    "commit": "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef",
    "tree": "730a7bb495489de56f9d9681e2f6fbcf86d64794",
}
CAPTURE = {
    "manifest_sha256": "391665a59af278156ec209ec936fac55a7f2e9cdd7e19964d325ebabcf820e42",
    "closure_sha256": "bff6b9fd04739f577132590f51b7a92e02f26de6aca1de55a08b75d5287546c5",
    "head": "30c6020dc4e2ae04b3c4214adda86b69de4ee078",
    "pin": PIN,
    "schema_sha256": "b1df53e2c4d4c03dde69a0bb72233c7960c4ef30a509ecf15018a1d313ef30de",
}
EXPECTED_CANDIDATE_SCHEMA_SHA256 = CAPTURE["schema_sha256"]
EXPECTED_PIN_SCHEMA_SHA256 = "feae9121410ddd2a414db15d1c5006f8868ee27ead9e2389fc9a2b6cb746e00d"

# These are the two complete immutable candidate witnesses paired to the full
# raw Pin graphs. Pin graph values are loaded only by this test and never enter
# normalize_member.
WITNESSES = (
    {
        "label": "candidate order-4 / Pin ordinal-5",
        "order": 4,
        "pin_ordinal": 5,
        "logical_path": "src/adamas_v2/frontend/raw_byte_range.cr",
        "source_sha256": "416566bdbafb5e7526eae5571299df5393186febf309b4dfccff2bd5b9a87de1",
        "source_bytes": 1368,
        "candidate_artifact": "member-000004.json",
        "candidate_artifact_sha256": "d8805de8779c558497e7ef81d09fad648d4888609b7ffa917e8cd6f0e65afec6",
        "pin_artifact": "005-pin-full-ast.json",
        "pin_artifact_sha256": "3de2b1f032dcef17f42fbd3045fac022bd0d731f5d7c627f795de3df56804de8",
        "pin_object_count": 130,
        "pin_receipt_sha256": "8e04992eb019245167b76d33030222eedb037b7bf7ed1601cf45db7f8fcaefbf",
    },
    {
        "label": "candidate order-68 / Pin ordinal-69",
        "order": 68,
        "pin_ordinal": 69,
        "logical_path": "src/adamas_v2/semantic/nominal_index.cr",
        "source_sha256": "1d270964860d45772a268a222b824770156f5bdc998ba59256b336e8ea94aea4",
        "source_bytes": 1091,
        "candidate_artifact": "member-000068.json",
        "candidate_artifact_sha256": "65c3cf75e07a1be2d59f050d625595f8c10aa64c8d6292b0908934c43e6a13f8",
        "pin_artifact": "069-pin-full-ast.json",
        "pin_artifact_sha256": "22aa3ee608a8b946babcccadb12de657c81b3c7935835277710502dae0d956f4",
        "pin_object_count": 66,
        "pin_receipt_sha256": "fed516a78ab026d566122cb2be727e16863fa975b202982845602ea8cf82a64d",
    },
)


def check(condition: bool, message: str) -> None:
    global PASS_COUNT
    if not condition:
        raise AssertionError(message)
    PASS_COUNT += 1


def _run_singleton_call_block_reanchor_control() -> None:
    """Preserve CallWithBlock identity while applying a MethodBody anchor.

    Crystal's body-present Def path applies `Expressions.from(exps).at(body)`.
    A singleton Expressions.from returns its Call unchanged, and ASTNode#at
    mutates that object. The Block.call backlink must therefore still point to
    the same Call after the constructor-owned coordinates are applied.
    """
    source = b"header\ncall\n"
    body_ref = NodeRef("a0", 0)
    call_ref = NodeRef("a0", 1)
    span = {"start_byte": 7, "end_byte": 11}
    graph = SimpleNamespace(
        nodes={body_ref: {"span": span}, call_ref: {"span": span}},
        source_roles=(),
    )
    context = _Context(
        graph,
        source,
        {},
        "identity-control.cr",
        SourceIndex(source),
    )
    call = _PinObject(
        "Crystal::Call",
        {"location": {"sentinel": "old-start"}, "end_location": {"sentinel": "old-end"}},
    )
    block = _PinObject("Crystal::Block", {"call": call})
    call.values["block"] = block
    context.cache[call_ref] = call

    mapped = _from_slots(
        context,
        [call_ref],
        body_ref,
        role="MethodBody.Expressions.from[a0:0]",
        reanchor_to_slot=True,
    )

    expected_start = {
        "$record": "Crystal::Location",
        "fields": [
            {"name": "filename", "value": "identity-control.cr"},
            {"name": "line_number", "value": 2},
            {"name": "column_number", "value": 1},
        ],
    }
    expected_end = {
        "$record": "Crystal::Location",
        "fields": [
            {"name": "filename", "value": "identity-control.cr"},
            {"name": "line_number", "value": 2},
            {"name": "column_number", "value": 4},
        ],
    }
    check(mapped is call, "singleton MethodBody coordinate application cloned the Call object")
    check(mapped.values["block"] is block, "singleton MethodBody reanchor detached the Call's Block")
    check(block.values["call"] is mapped, "singleton MethodBody reanchor broke Block.call identity")
    check(mapped.values["location"] == expected_start, "MethodBody start coordinate was not applied to the singleton Call")
    check(mapped.values["end_location"] == expected_end, "MethodBody end coordinate was not applied to the singleton Call")


def sha256(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def _short(value: object, limit: int = 240) -> str:
    text = str(value).replace("\n", " ")
    return text if len(text) <= limit else text[: limit - 3] + "..."


def _read_bound(path: Path, expected_sha256: str, label: str) -> bytes:
    raw = path.read_bytes()
    check(sha256(raw) == expected_sha256, f"{label} bytes differ from the fixed witness digest")
    return raw


def _json(raw: bytes, label: str) -> Any:
    try:
        return json.loads(raw.decode("utf-8", "strict"))
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise AssertionError(f"{label} is not strict UTF-8 JSON: {_short(error)}") from error


def _encode_artifact(document: dict[str, Any]) -> bytes:
    return json.dumps(document, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")


def _member(witness: dict[str, Any]) -> dict[str, Any]:
    return {
        "order": witness["order"],
        "path": witness["logical_path"],
        "bytes": witness["source_bytes"],
        "sha256": witness["source_sha256"],
    }


def _load_inputs() -> tuple[dict[str, Any], dict[str, Any], list[dict[str, Any]]]:
    candidate_schema, candidate_schema_sha256 = load_verified_schema_binding(ROOT)
    check(
        candidate_schema_sha256 == EXPECTED_CANDIDATE_SCHEMA_SHA256,
        "candidate schema map differs from the caller-bound digest",
    )
    pin_schema_raw = _read_bound(PIN_SCHEMA_PATH, EXPECTED_PIN_SCHEMA_SHA256, "Pin schema")
    pin_schema = _json(pin_schema_raw, "Pin schema")
    check(type(pin_schema) is dict, "Pin schema root is not an object")

    candidate_index_raw = _read_bound(
        CANDIDATE_RUN / "artifacts" / "run-index.json",
        CANDIDATE_INDEX_SHA256,
        "candidate run index",
    )
    candidate_index = _json(candidate_index_raw, "candidate run index")
    check(
        type(candidate_index) is dict
        and candidate_index.get("schema") == "adamas-v2-candidate-syntax-run/v1"
        and candidate_index.get("capture") == CAPTURE
        and candidate_index.get("status") == "Complete"
        and candidate_index.get("member_count") == 105
        and type(candidate_index.get("members")) is list
        and len(candidate_index["members"]) == 105,
        "candidate index is not the caller-bound complete 105-member run",
    )
    cases: list[dict[str, Any]] = []
    for witness in WITNESSES:
        source_bytes = _read_bound(
            ROOT / witness["logical_path"], witness["source_sha256"], witness["label"] + " source"
        )
        check(len(source_bytes) == witness["source_bytes"], f"{witness['label']} source byte count changed")
        check(all(byte < 0x80 for byte in source_bytes), f"{witness['label']} left the ASCII geometry domain")
        check(b"\r" not in source_bytes, f"{witness['label']} left the LF geometry domain")

        candidate_artifact = _read_bound(
            CANDIDATE_RUN / "artifacts" / witness["candidate_artifact"],
            witness["candidate_artifact_sha256"],
            witness["label"] + " candidate artifact",
        )
        pin_artifact = _read_bound(
            PIN_BASE / "artifacts" / witness["pin_artifact"],
            witness["pin_artifact_sha256"],
            witness["label"] + " Pin artifact",
        )
        candidate_row = candidate_index["members"][witness["order"]]
        check(
            candidate_row.get("order") == witness["order"]
            and candidate_row.get("path") == witness["logical_path"]
            and candidate_row.get("source_sha256") == witness["source_sha256"]
            and candidate_row.get("capture_status") == "Published"
            and candidate_row.get("artifact") == witness["candidate_artifact"]
            and candidate_row.get("artifact_bytes") == len(candidate_artifact)
            and candidate_row.get("artifact_sha256") == witness["candidate_artifact_sha256"]
            and candidate_row.get("parse_status") == "Complete"
            and candidate_row.get("projection_status") == "Complete",
            f"{witness['label']} candidate run-index row does not bind the expected artifact/source",
        )

        receipt_raw = _read_bound(
            PIN_BASE / "rows" / f"{witness['pin_ordinal']:03d}-member.json",
            witness["pin_receipt_sha256"],
            witness["label"] + " Pin capture receipt",
        )
        receipt = _json(receipt_raw, witness["label"] + " Pin capture receipt")
        receipt_member = receipt.get("member") if type(receipt) is dict else None
        check(
            type(receipt) is dict
            and receipt.get("schema") == "adamas-pin-full-ast-member-receipt-v1"
            and type(receipt_member) is dict
            and receipt_member.get("ordinal") == witness["pin_ordinal"]
            and receipt_member.get("logical_path") == witness["logical_path"]
            and receipt_member.get("source_bytes") == witness["source_bytes"]
            and receipt_member.get("source_sha256") == witness["source_sha256"]
            and receipt_member.get("artifact_path")
            == str(PIN_BASE / "artifacts" / witness["pin_artifact"])
            and receipt_member.get("artifact_bytes") == len(pin_artifact)
            and receipt_member.get("artifact_sha256") == witness["pin_artifact_sha256"]
            and receipt_member.get("artifact_schema") == "adamas-pin-full-ast-result-v1"
            and receipt_member.get("artifact_status") == "written"
            and receipt_member.get("schema_map_sha256") == EXPECTED_PIN_SCHEMA_SHA256
            and receipt_member.get("parse_status") == "accepted"
            and receipt_member.get("projection_status") == "projected"
            and receipt_member.get("raw_capture_complete") is True
            and receipt_member.get("terminal_artifact_sha256") == witness["pin_artifact_sha256"]
            and receipt_member.get("terminal_artifact_bytes") == len(pin_artifact)
            and receipt_member.get("terminal_source_sha256") == witness["source_sha256"]
            and receipt_member.get("terminal_source_bytes") == witness["source_bytes"]
            and receipt_member.get("terminal_source_binding_match") is True
            and type(receipt_member.get("run_raw_result")) is dict
            and receipt_member["run_raw_result"].get("exit_code") == 0
            and receipt_member["run_raw_result"].get("timed_out") is False
            and receipt_member["run_raw_result"].get("output_limit_exceeded") is False,
            f"{witness['label']} Pin receipt does not bind the complete artifact/source observation",
        )
        pin_document = _json(pin_artifact, witness["label"] + " Pin artifact")
        check(pin_document.get("schema") == "adamas-pin-full-ast-result-v1", f"{witness['label']} Pin artifact schema changed")
        check(pin_document.get("pin") == PIN, f"{witness['label']} Pin identity changed")
        check(
            pin_document.get("schema_map_sha256") == EXPECTED_PIN_SCHEMA_SHA256,
            f"{witness['label']} Pin schema binding changed",
        )
        check(
            pin_document.get("source") == {
                "path": witness["logical_path"],
                "bytes": witness["source_bytes"],
                "sha256": witness["source_sha256"],
            },
            f"{witness['label']} Pin source binding changed",
        )
        parser_configuration = pin_document.get("parser_configuration")
        check(
            type(parser_configuration) is dict
            and parser_configuration.get("filename") == witness["logical_path"]
            and parser_configuration.get("typechecking") is False
            and parser_configuration.get("macro_expansion") is False
            and parser_configuration.get("wants_doc") is False,
            f"{witness['label']} Pin parser configuration changed",
        )
        check(pin_document.get("parse_status") == "accepted", f"{witness['label']} Pin parse is not accepted")
        check(pin_document.get("projection_status") == "projected", f"{witness['label']} Pin graph is not projected")
        check(pin_document.get("diagnostic") is None, f"{witness['label']} Pin artifact has a diagnostic")
        pin_tree = pin_document.get("tree")
        check(
            type(pin_tree) is dict
            and type(pin_tree.get("objects")) is list
            and len(pin_tree["objects"]) == witness["pin_object_count"],
            f"{witness['label']} is not the complete raw Pin graph",
        )
        try:
            comparator_controls.checker.SCHEMA = pin_schema
            comparator_controls.checker.validate_wire(
                pin_tree,
                pin_schema,
                comparator_controls.checker.effective_fields(pin_schema),
            )
        except Exception as error:
            raise AssertionError(
                f"{witness['label']} Pin graph failed the existing full-AST schema checker: {_short(error)}"
            ) from error
        cases.append({
            "witness": witness,
            "source_bytes": source_bytes,
            "candidate_artifact": candidate_artifact,
            "pin_tree": pin_tree,
        })
    return candidate_schema, pin_schema, cases


def _normalize(
    case: dict[str, Any],
    candidate_schema: dict[str, Any],
    pin_schema: dict[str, Any],
    *,
    artifact_bytes: bytes | None = None,
    expected_artifact_sha256: str | None = None,
    expected_member: dict[str, Any] | None = None,
    source_bytes: bytes | None = None,
) -> NormalizationResult:
    witness = case["witness"]
    artifact = case["candidate_artifact"] if artifact_bytes is None else artifact_bytes
    artifact_digest = witness["candidate_artifact_sha256"] if expected_artifact_sha256 is None else expected_artifact_sha256
    member = _member(witness) if expected_member is None else expected_member
    source = case["source_bytes"] if source_bytes is None else source_bytes
    return normalize_member(
        artifact,
        expected_artifact_sha256=artifact_digest,
        expected_member=member,
        capture=copy.deepcopy(CAPTURE),
        candidate_schema=candidate_schema,
        source_bytes=source,
        pin_schema=pin_schema,
    )


def _assert_result_instance(result: NormalizationResult, label: str) -> None:
    check(isinstance(result, NormalizationResult), f"{label} returned an untyped normalization result")


def _assert_no_partial_tree(result: NormalizationResult, label: str, expected_status: str) -> None:
    _assert_result_instance(result, label)
    check(result.normalization_status == expected_status, f"{label} status is {result.normalization_status!r}")
    check(result.tree is None, f"{label} exposed a partial tree")


def _assert_bound_provenance(
    result: NormalizationResult,
    witness: dict[str, Any],
    artifact_bytes: bytes,
    label: str,
    *,
    source_sha256: str | None = None,
) -> None:
    provenance = result.provenance
    check(
        provenance.artifact_sha256 == sha256(artifact_bytes),
        f"{label} did not report the authenticated artifact digest",
    )
    check(
        provenance.source_sha256 == (witness["source_sha256"] if source_sha256 is None else source_sha256),
        f"{label} did not report the caller-bound source digest",
    )


def _candidate_ref_key(value: Any) -> tuple[str, int] | None:
    if value is None:
        return None
    arena_ref = getattr(value, "arena_ref", None)
    slot = getattr(value, "slot", None)
    check(type(arena_ref) is str and type(slot) is int, "candidate provenance contains a malformed ref")
    return arena_ref, slot


def _role_key(value: Any) -> tuple[tuple[str, int] | None, str]:
    role = getattr(value, "role", None)
    check(type(role) is str and bool(role), "candidate provenance contains a malformed role path")
    return _candidate_ref_key(getattr(value, "candidate_ref", None)), role


def _expected_role_inventory(
    document: dict[str, Any],
) -> tuple[set[tuple[tuple[str, int] | None, str]], set[tuple[tuple[str, int] | None, str]]]:
    """Derive transport and semantic role IDs from the authenticated candidate wire."""
    transport: set[tuple[tuple[str, int] | None, str]] = set()
    semantic: set[tuple[tuple[str, int] | None, str]] = set()
    for key in document:
        transport.add((None, f"artifact.{key}"))

    tree = document["tree"]
    transport.add((None, "tree"))
    for field in TREE_TRANSPORT_FIELDS:
        transport.add((None, f"tree.{field}"))
    transport.add((None, "tree.nodes"))
    transport.add((None, "tree.root"))
    root = tree["root"]
    transport.add((None, "tree.root.arena_ref"))
    transport.add((None, "tree.root.slot"))

    for node in tree["nodes"]:
        slot = node["ref"]["slot"]
        ref = (node["ref"]["arena_ref"], slot)
        prefix = f"tree.nodes[a0:{slot}]"
        transport.add((ref, prefix))
        transport.add((ref, f"{prefix}.ref"))
        transport.add((ref, f"{prefix}.ref.arena_ref"))
        transport.add((ref, f"{prefix}.ref.slot"))
        for field in SEMANTIC_NODE_FIELDS:
            semantic.add((ref, f"{prefix}.{field}"))
        for ordinal, child in enumerate(node["children"]):
            child_ref = (child["arena_ref"], child["slot"])
            edge_path = f"{prefix}.children[{ordinal}]"
            semantic.add((child_ref, edge_path))
            semantic.add((child_ref, f"{edge_path}.arena_ref"))
            semantic.add((child_ref, f"{edge_path}.slot"))
        for ordinal, _parameter in enumerate(node["block_parameters"]):
            parameter_path = f"{prefix}.block_parameters[{ordinal}]"
            semantic.add((ref, parameter_path))
            semantic.add((ref, f"{parameter_path}.name"))
            semantic.add((ref, f"{parameter_path}.name_span"))

    check(root == {"arena_ref": "a0", "slot": len(tree["nodes"]) - 1}, "authenticated tree root identity changed")
    edge_count = sum(len(node["children"]) for node in tree["nodes"])
    block_parameter_count = sum(len(node["block_parameters"]) for node in tree["nodes"])
    expected_transport_count = len(document) + 8 + 4 * len(tree["nodes"])
    expected_semantic_count = (
        15 * len(tree["nodes"]) + 3 * edge_count + 3 * block_parameter_count
    )
    check(len(transport) == expected_transport_count, "candidate transport inventory has duplicate role IDs")
    check(len(semantic) == expected_semantic_count, "candidate semantic inventory has duplicate role IDs")
    return transport, semantic


def _assert_role_partition(
    result: NormalizationResult,
    document: dict[str, Any],
    label: str,
) -> None:
    """Require every explicit candidate field, edge, and transport field exactly once."""
    provenance = result.provenance
    expected_transport, expected_semantic = _expected_role_inventory(document)
    transport = {_role_key(role) for role in provenance.transport_wrappers}
    consumed = {_role_key(role) for role in provenance.consumed_source_roles}
    unconsumed = {_role_key(role) for role in provenance.unconsumed_candidate_roles}
    all_roles = transport | consumed | unconsumed
    check(
        len(transport) == len(provenance.transport_wrappers)
        and len(consumed) == len(provenance.consumed_source_roles)
        and len(unconsumed) == len(provenance.unconsumed_candidate_roles),
        f"{label} duplicated a candidate role across or within provenance dispositions",
    )
    check(transport == expected_transport, f"{label} transport role inventory is incomplete or misclassified")
    check(
        consumed.isdisjoint(unconsumed) and consumed | unconsumed == expected_semantic,
        f"{label} semantic field/edge inventory has missing, extra, or multiply disposed roles",
    )
    check(all_roles == expected_transport | expected_semantic, f"{label} has unexplained candidate fields or edges")
    check(
        provenance.candidate_node_count == len(document["tree"]["nodes"]),
        f"{label} candidate node count differs from the authenticated node table",
    )

    consumed_refs = {_candidate_ref_key(role.candidate_ref) for role in provenance.consumed_source_roles}
    generated_keys: set[tuple[str, str]] = set()
    for generated in provenance.generated_constructor_nodes:
        check(
            type(generated.pin_kind) is str and bool(generated.pin_kind)
            and type(generated.role) is str and bool(generated.role),
            f"{label} generated constructor evidence is malformed",
        )
        key = (generated.pin_kind, generated.role)
        check(key not in generated_keys, f"{label} duplicated a generated constructor role")
        generated_keys.add(key)
        check(bool(generated.source_refs), f"{label} generated constructor has no candidate source refs")
        check(
            all(_candidate_ref_key(ref) in consumed_refs for ref in generated.source_refs),
            f"{label} generated constructor cites a candidate ref with no consumed source role",
        )

    if result.normalization_status == "Complete":
        check(not unconsumed, f"{label} Complete result left explicit candidate fields or edges unconsumed")
    elif result.normalization_status in {"Unsupported", "Rejected"}:
        check(result.tree is None, f"{label} refusal exposed a partial normalized tree")


def _assert_auth_rejected(result: NormalizationResult, label: str) -> None:
    _assert_no_partial_tree(result, label, "Rejected")
    check(result.candidate_parse_status is None, f"{label} exposed an unauthenticated parse status")
    check(result.candidate_parse_issue is None, f"{label} exposed an unauthenticated parse issue")
    check(result.candidate_projection_status is None, f"{label} exposed an unauthenticated projection status")
    check(result.candidate_projection_issue is None, f"{label} exposed an unauthenticated projection issue")
    check(result.issue is not None and result.issue.path == "$artifact", f"{label} lost its typed artifact refusal")
    provenance = result.provenance
    check(
        provenance.artifact_sha256 is None
        and provenance.source_sha256 is None
        and provenance.candidate_node_count == 0
        and not provenance.transport_wrappers
        and not provenance.consumed_source_roles
        and not provenance.unconsumed_candidate_roles
        and not provenance.generated_constructor_nodes,
        f"{label} published provenance before artifact authentication",
    )


def _run_authentication_controls(
    case: dict[str, Any], candidate_schema: dict[str, Any], pin_schema: dict[str, Any]
) -> None:
    witness = case["witness"]
    raw = case["candidate_artifact"]
    member = _member(witness)

    _assert_auth_rejected(
        _normalize(
            case,
            candidate_schema,
            pin_schema,
            expected_artifact_sha256="0" * 64,
        ),
        witness["label"] + " wrong artifact digest",
    )

    changed_source = bytearray(case["source_bytes"])
    changed_source[0] ^= 1
    _assert_auth_rejected(
        _normalize(case, candidate_schema, pin_schema, source_bytes=bytes(changed_source)),
        witness["label"] + " wrong source binding",
    )

    changed_member = dict(member)
    changed_member["path"] = "logical/wrong-member-binding.cr"
    _assert_auth_rejected(
        _normalize(case, candidate_schema, pin_schema, expected_member=changed_member),
        witness["label"] + " wrong member binding",
    )

    # These are synthetic status carriers made from an authenticated witness
    # in memory. They exercise status separation without changing the sealed
    # source artifacts or presenting a Pin graph to the normalizer.
    parse_refusal = copy.deepcopy(_json(raw, witness["label"] + " candidate artifact"))
    parse_refusal["parse"] = {
        "status": "Unsupported",
        "issue": {
            "code": "UnsupportedSyntax",
            "message": "synthetic parse refusal control",
            "range": {
                "type": "SourceSpan",
                "revision_ref": "r0",
                "start_byte": 0,
                "end_byte": 1,
            },
        },
    }
    parse_refusal["projection"] = {"status": "NotAttempted", "issue": None}
    parse_refusal["tree"] = None
    parse_bytes = _encode_artifact(parse_refusal)
    parse_result = _normalize(
        case,
        candidate_schema,
        pin_schema,
        artifact_bytes=parse_bytes,
        expected_artifact_sha256=sha256(parse_bytes),
    )
    _assert_no_partial_tree(parse_result, witness["label"] + " parse-status carrier", "NotAttempted")
    check(parse_result.candidate_parse_status == "Unsupported", "parse refusal status was collapsed")
    check(parse_result.candidate_projection_status == "NotAttempted", "parse refusal projection status was collapsed")
    check(
        parse_result.candidate_parse_issue is not None
        and parse_result.candidate_parse_issue.code == "UnsupportedSyntax"
        and parse_result.candidate_projection_issue is None,
        "parse refusal issue was not preserved independently",
    )

    projection_refusal = copy.deepcopy(_json(raw, witness["label"] + " candidate artifact"))
    projection_refusal["projection"] = {
        "status": "Unsupported",
        "issue": {"code": "SyntheticProjectionIssue", "message": "synthetic projection refusal control"},
    }
    projection_refusal["tree"] = None
    projection_bytes = _encode_artifact(projection_refusal)
    projection_result = _normalize(
        case,
        candidate_schema,
        pin_schema,
        artifact_bytes=projection_bytes,
        expected_artifact_sha256=sha256(projection_bytes),
    )
    _assert_no_partial_tree(
        projection_result,
        witness["label"] + " projection-status carrier",
        "NotAttempted",
    )
    check(projection_result.candidate_parse_status == "Complete", "projection refusal changed parse status")
    check(projection_result.candidate_projection_status == "Unsupported", "projection refusal status was collapsed")
    check(
        projection_result.candidate_parse_issue is None
        and projection_result.candidate_projection_issue is not None
        and projection_result.candidate_projection_issue.code == "SyntheticProjectionIssue",
        "projection refusal issue was not preserved independently",
    )
    _assert_bound_provenance(parse_result, witness, parse_bytes, witness["label"] + " parse control")
    _assert_bound_provenance(
        projection_result,
        witness,
        projection_bytes,
        witness["label"] + " projection control",
    )


def _rebound_source(
    witness: dict[str, Any], document: dict[str, Any], source_bytes: bytes
) -> dict[str, Any]:
    member = _member(witness)
    member["bytes"] = len(source_bytes)
    member["sha256"] = sha256(source_bytes)
    document["member"].update(member)
    return member


def _run_candidate_wire_controls(
    case: dict[str, Any], candidate_schema: dict[str, Any], pin_schema: dict[str, Any]
) -> None:
    """Rehash malformed candidate-wire copies so each control reaches wire validation."""
    witness = case["witness"]
    source = case["source_bytes"]

    controls: tuple[tuple[str, Any, str], ...]
    unknown_kind = copy.deepcopy(_json(case["candidate_artifact"], witness["label"] + " candidate artifact"))
    unknown_kind["tree"]["nodes"][0]["kind"] = "UnreviewedSyntaxKind"
    controls = (("unknown kind", unknown_kind, "unknown SyntaxNodeKind"),)

    unknown_field = copy.deepcopy(_json(case["candidate_artifact"], witness["label"] + " candidate artifact"))
    unknown_field["tree"]["nodes"][0]["unreviewed_test_field"] = None
    controls += (("unknown field", unknown_field, "extra="),)

    dangling = copy.deepcopy(_json(case["candidate_artifact"], witness["label"] + " candidate artifact"))
    parent = next((node for node in dangling["tree"]["nodes"] if node["children"]), None)
    check(parent is not None, f"{witness['label']} candidate graph has no child edge for dangling-ref control")
    parent["children"][0] = {
        "arena_ref": dangling["tree"]["arena_ref"],
        "slot": len(dangling["tree"]["nodes"]) + 17,
    }
    controls += (("dangling identity", dangling, "outside"),)

    for label, document, reason_fragment in controls:
        raw = _encode_artifact(document)
        check(sha256(raw) != case["witness"]["candidate_artifact_sha256"], f"{label} control did not repair its artifact digest")
        result = _normalize(
            case,
            candidate_schema,
            pin_schema,
            artifact_bytes=raw,
            expected_artifact_sha256=sha256(raw),
        )
        _assert_auth_rejected(result, f"{witness['label']} candidate {label}")
        check(
            result.issue is not None
            and result.issue.code == "CandidateArtifactInvalid"
            and reason_fragment in result.issue.reason,
            f"{witness['label']} candidate {label} did not reach its intended wire refusal: {_issue_text(result)}",
        )


def _run_geometry_control(
    case: dict[str, Any], candidate_schema: dict[str, Any], pin_schema: dict[str, Any]
) -> None:
    """Authenticate same-length tab geometry, then require measured fail-closed refusal."""
    witness = case["witness"]
    source = case["source_bytes"]
    whitespace = source.find(b" ")
    check(whitespace >= 0, f"{witness['label']} has no ASCII space for measured tab control")
    altered_source = source[:whitespace] + b"\t" + source[whitespace + 1 :]
    document = copy.deepcopy(_json(case["candidate_artifact"], witness["label"] + " candidate artifact"))
    member = _rebound_source(witness, document, altered_source)
    raw = _encode_artifact(document)
    result = _normalize(
        case,
        candidate_schema,
        pin_schema,
        artifact_bytes=raw,
        expected_artifact_sha256=sha256(raw),
        expected_member=member,
        source_bytes=altered_source,
    )
    _assert_no_partial_tree(result, witness["label"] + " tab geometry", "Unsupported")
    check(result.candidate_parse_status == "Complete", "tab geometry control lost authenticated parse status")
    check(result.candidate_projection_status == "Complete", "tab geometry control lost authenticated projection status")
    check(
        result.issue is not None
        and result.issue.code == "UnknownSourceGeometry"
        and "tab" in result.issue.reason,
        f"tab geometry did not produce its measured typed refusal: {_issue_text(result)}",
    )
    _assert_bound_provenance(
        result,
        witness,
        raw,
        witness["label"] + " tab geometry",
        source_sha256=member["sha256"],
    )
    _assert_role_partition(result, document, witness["label"] + " tab geometry")


def _shift_candidate_ranges(value: Any, offset: int) -> None:
    if isinstance(value, list):
        for item in value:
            _shift_candidate_ranges(item, offset)
    elif isinstance(value, dict):
        if {"revision_ref", "start_byte", "end_byte"}.issubset(value):
            for boundary in ("start_byte", "end_byte"):
                if type(value[boundary]) is int and value[boundary] >= offset:
                    value[boundary] += 1
            return
        for item in value.values():
            _shift_candidate_ranges(item, offset)


def _shift_pin_location_lines(value: Any) -> int:
    changed = 0
    if isinstance(value, list):
        for item in value:
            changed += _shift_pin_location_lines(item)
    elif isinstance(value, dict):
        if value.get("$record") == "Crystal::Location" and isinstance(value.get("fields"), list):
            for field in value["fields"]:
                if type(field) is dict and field.get("name") == "line_number" and type(field.get("value")) is int:
                    field["value"] += 1
                    changed += 1
        for item in value.values():
            changed += _shift_pin_location_lines(item)
    return changed


def _pin_field_value(obj: dict[str, Any], name: str) -> Any:
    matches = [field["value"] for field in obj["fields"] if field.get("name") == name]
    check(len(matches) == 1, f"Pin {obj.get('type')} object does not have exactly one {name} field")
    return matches[0]


def _pin_objects(tree: dict[str, Any], pin_type: str) -> list[dict[str, Any]]:
    return [obj for obj in tree["objects"] if obj.get("type") == pin_type]


def _dereference_pin_value(tree: dict[str, Any], value: Any) -> dict[str, Any] | None:
    if type(value) is not dict or "$ref" not in value:
        return None
    object_id = value["$ref"]
    if type(object_id) is not int or not 0 <= object_id < len(tree["objects"]):
        return None
    return tree["objects"][object_id]


def _synthetic_ivar_assignment_count(tree: dict[str, Any]) -> int:
    count = 0
    for assignment in _pin_objects(tree, "Crystal::Assign"):
        target = _dereference_pin_value(tree, _pin_field_value(assignment, "target"))
        if target is not None and target.get("type") == "Crystal::InstanceVar":
            if _pin_field_value(target, "name") in {"@start_byte", "@end_byte"}:
                count += 1
    return count


def _indexed_write_call(tree: dict[str, Any]) -> dict[str, Any] | None:
    calls = [call for call in _pin_objects(tree, "Crystal::Call") if _pin_field_value(call, "name") == "[]="]
    check(len(calls) <= 1, "Pin graph contains multiple indexed-write calls for this witness")
    return calls[0] if calls else None


def _if_else_location(tree: dict[str, Any]) -> dict[str, Any] | None:
    matches = [
        value
        for node in _pin_objects(tree, "Crystal::If")
        if (value := _pin_field_value(node, "else_location")) is not None
    ]
    check(len(matches) == 1, "Pin graph does not contain exactly one ordinary If else location")
    return matches[0]


def _location_coordinates(value: dict[str, Any]) -> tuple[int, int]:
    check(value.get("$record") == "Crystal::Location", "else marker is not a Pin Crystal::Location")
    fields = {field["name"]: field["value"] for field in value["fields"]}
    check(
        type(fields.get("line_number")) is int and type(fields.get("column_number")) is int,
        "Pin else marker lacks integral line/column coordinates",
    )
    return fields["line_number"], fields["column_number"]


def _first_reference(value: Any) -> dict[str, Any] | None:
    if isinstance(value, dict):
        if set(value) == {"$ref", "kind", "type"}:
            return value
        for item in value.values():
            found = _first_reference(item)
            if found is not None:
                return found
    elif isinstance(value, list):
        for item in value:
            found = _first_reference(item)
            if found is not None:
                return found
    return None


def _run_comparator_controls(pin_tree: dict[str, Any]) -> None:
    # Reuse the qualified comparator falsifiers instead of duplicating its
    # graph traversal or schema logic in this harness.
    controls = (
        comparator_controls.test_nested_value_mutation_is_not_hidden_by_repaired_artifact_hash,
        comparator_controls.test_schema_field_and_child_order_are_preserved,
        comparator_controls.test_ordered_hash_entries_are_not_sorted,
        comparator_controls.test_reference_ids_are_transport_only_but_identity_aliasing_is_not,
        comparator_controls.test_inline_location_record_values_are_compared,
        comparator_controls.test_call_block_identity_is_reciprocal,
        comparator_controls.test_unknown_kind_and_field_are_refused,
    )
    for control in controls:
        control()

    dangling = copy.deepcopy(pin_tree)
    reference = _first_reference(dangling)
    check(reference is not None, "Pin graph has no identity reference for the dangling-reference control")
    reference["$ref"] = len(dangling["objects"]) + 17
    result = compare_graphs(pin_tree, dangling)
    check(
        isinstance(result, ProjectionUnsupported),
        f"dangling Pin identity was not refused by the comparator: {result!r}",
    )


def _issue_text(result: NormalizationResult) -> str:
    issue = result.issue
    if issue is None:
        return "no typed issue"
    return f"{_short(issue.code)} at {_short(issue.path)}: {_short(issue.reason)}"


def _pair_failure(case: dict[str, Any], result: NormalizationResult) -> str | None:
    label = case["witness"]["label"]
    candidate_document = _json(case["candidate_artifact"], label + " candidate artifact")
    _assert_bound_provenance(
        result,
        case["witness"],
        case["candidate_artifact"],
        label,
    )
    check(result.candidate_parse_status == "Complete", f"{label} authenticated parse status changed")
    check(result.candidate_parse_issue is None, f"{label} authenticated parse issue appeared")
    check(result.candidate_projection_status == "Complete", f"{label} authenticated projection status changed")
    check(result.candidate_projection_issue is None, f"{label} authenticated projection issue appeared")
    _assert_role_partition(result, candidate_document, label)

    if result.normalization_status == "Unsupported":
        check(result.tree is None, f"{label} Unsupported result exposed a partial tree")
        check(result.issue is not None, f"{label} Unsupported result lacks a typed issue")
        provenance = result.provenance
        check(bool(provenance.unconsumed_candidate_roles), f"{label} refusal omitted unconsumed candidate roles")
        first = provenance.unconsumed_candidate_roles[0]
        first_ref = _candidate_ref_key(first.candidate_ref)
        return (
            f"{label}: Unsupported {_issue_text(result)}; "
            f"unconsumed={len(provenance.unconsumed_candidate_roles)} "
            f"first={first.role}@{first_ref}"
        )

    if result.normalization_status != "Complete":
        check(result.tree is None, f"{label} non-Complete result exposed a partial tree")
        if result.normalization_status in {"Rejected", "Unsupported"}:
            check(result.issue is not None, f"{label} refusal lacks a typed issue")
        return f"{label}: {result.normalization_status} {_issue_text(result)}"

    check(result.tree is not None, f"{label} Complete result has no tree")
    check(result.issue is None, f"{label} Complete result carries an issue")
    provenance = result.provenance
    check(provenance.candidate_node_count > 0, f"{label} Complete result lost candidate node provenance")
    check(bool(provenance.consumed_source_roles), f"{label} Complete result consumed no candidate source roles")

    comparison = compare_graphs(result.tree, case["pin_tree"])
    if isinstance(comparison, Equal):
        check(
            comparison.object_pairs == case["witness"]["pin_object_count"],
            f"{label} equality did not cover the complete Pin graph",
        )
        return None
    if isinstance(comparison, Mismatch):
        return f"{label}: first graph mismatch at {comparison.path}: {_short(comparison.reason)}"
    if isinstance(comparison, ProjectionUnsupported):
        return f"{label}: normalized graph refused at {comparison.path}: {_short(comparison.reason)}"
    return f"{label}: unexpected comparator result {_short(repr(comparison))}"


def _mutation_outcome(
    case: dict[str, Any],
    document: dict[str, Any],
    result: NormalizationResult,
    label: str,
    *,
    source_sha256: str | None = None,
) -> str:
    """Reject silent equality and partial success after a repaired-hash semantic mutation."""
    witness = case["witness"]
    check(result.candidate_parse_status == "Complete", f"{label} did not preserve authenticated parse status")
    check(result.candidate_projection_status == "Complete", f"{label} did not preserve authenticated projection status")
    check(result.candidate_parse_issue is None, f"{label} unexpectedly added a parse issue")
    check(result.candidate_projection_issue is None, f"{label} unexpectedly added a projection issue")
    _assert_bound_provenance(
        result,
        witness,
        _encode_artifact(document),
        label,
        source_sha256=source_sha256,
    )

    if result.normalization_status == "Complete":
        check(result.tree is not None and result.issue is None, f"{label} Complete result has no full tree or carries an issue")
        _assert_role_partition(result, document, label)
        comparison = compare_graphs(result.tree, case["pin_tree"])
        check(
            isinstance(comparison, Mismatch),
            f"{label} silently preserved equality or produced an invalid graph: {comparison!r}",
        )
        return f"Complete+Mismatch at {comparison.path}"

    check(
        result.normalization_status in {"Unsupported", "Rejected"},
        f"{label} returned {result.normalization_status!r} for an authenticated complete input",
    )
    check(result.tree is None and result.issue is not None, f"{label} refusal lacks a typed issue or exposed a partial tree")
    if result.provenance.candidate_node_count:
        _assert_role_partition(result, document, label)
    return f"{result.normalization_status} {_issue_text(result)}"


def _run_pair_mutation_controls(
    case: dict[str, Any], candidate_schema: dict[str, Any], pin_schema: dict[str, Any]
) -> None:
    """Exercise source-derived lowering rules through the public normalizer."""
    witness = case["witness"]
    original = _json(case["candidate_artifact"], witness["label"] + " candidate artifact")

    if witness["order"] == 4:
        baseline_assignments = _synthetic_ivar_assignment_count(case["pin_tree"])
        check(baseline_assignments == 2, "Pin witness no longer contains the two generated @ivar parameter assignments")
        missing_assignment = copy.deepcopy(original)
        parameters = [
            node for node in missing_assignment["tree"]["nodes"] if node["kind"] == "InstanceVariableParameter"
        ]
        check(len(parameters) == 2, "candidate witness no longer contains both @ivar parameter roles")
        parameters[0]["kind"] = "MethodParameter"
        mutated = _encode_artifact(missing_assignment)
        check(sha256(mutated) != witness["candidate_artifact_sha256"], "@ivar mutation did not repair to a distinct digest")
        result = _normalize(
            case,
            candidate_schema,
            pin_schema,
            artifact_bytes=mutated,
            expected_artifact_sha256=sha256(mutated),
        )
        outcome = _mutation_outcome(case, missing_assignment, result, witness["label"] + " missing generated IVarAssign")
        if result.normalization_status == "Complete":
            check(
                _synthetic_ivar_assignment_count(result.tree) == baseline_assignments - 1,
                "missing @ivar candidate role did not remove exactly its generated Pin assignment",
            )
        print(f"PASS: missing generated IVarAssign control reached {outcome}")

        neutral_field = copy.deepcopy(original)
        neutral_calls = [
            node for node in neutral_field["tree"]["nodes"]
            if node["kind"] == "Call" and node["is_abstract"] is False
        ]
        check(bool(neutral_calls), "candidate witness has no Call with a false inapplicable is_abstract fact")
        neutral_calls[0]["is_abstract"] = True
        mutated = _encode_artifact(neutral_field)
        check(
            sha256(mutated) != witness["candidate_artifact_sha256"],
            "inapplicable Call.is_abstract mutation did not repair to a distinct digest",
        )
        neutral_result = _normalize(
            case,
            candidate_schema,
            pin_schema,
            artifact_bytes=mutated,
            expected_artifact_sha256=sha256(mutated),
        )
        neutral_outcome = _mutation_outcome(
            case,
            neutral_field,
            neutral_result,
            witness["label"] + " inapplicable Call.is_abstract",
        )
        print(f"PASS: inapplicable Call.is_abstract control reached {neutral_outcome}")

        block_parameter_name = copy.deepcopy(original)
        block_parameters = [
            parameter
            for node in block_parameter_name["tree"]["nodes"]
            if node["kind"] == "Block"
            for parameter in node["block_parameters"]
        ]
        check(
            len(block_parameters) == 1 and block_parameters[0]["name"] == "index",
            "candidate witness lost its unique Block block_parameters[0].name role",
        )
        source_marker = b"length.times do |index|"
        source_marker_offset = case["source_bytes"].find(source_marker)
        check(
            source_marker_offset >= 0
            and case["source_bytes"].find(source_marker, source_marker_offset + 1) < 0,
            "raw-byte-range source no longer binds the unique index block parameter",
        )
        block_parameters[0]["name"] = "renamed_index"
        mutated = _encode_artifact(block_parameter_name)
        check(
            sha256(mutated) != witness["candidate_artifact_sha256"],
            "block_parameters[0].name mutation did not repair to a distinct digest",
        )
        block_parameter_result = _normalize(
            case,
            candidate_schema,
            pin_schema,
            artifact_bytes=mutated,
            expected_artifact_sha256=sha256(mutated),
        )
        block_parameter_outcome = _mutation_outcome(
            case,
            block_parameter_name,
            block_parameter_result,
            witness["label"] + " block_parameters[0].name",
        )
        print(f"PASS: block_parameters[0].name control reached {block_parameter_outcome}")

        indexed = copy.deepcopy(original)
        writes = [
            node for node in indexed["tree"]["nodes"]
            if node["kind"] == "Call" and node["call_form"] == "IndexWrite"
        ]
        check(len(writes) == 1 and writes[0]["name"] == "[]=", "candidate witness lost its unique indexed write")
        expected_call = _indexed_write_call(case["pin_tree"])
        check(expected_call is not None, "Pin witness lost its indexed-write Call")
        check(_pin_field_value(expected_call, "name_size") == 0, "Pin indexed write no longer uses parser-written name_size zero")
        check(_pin_field_value(expected_call, "args_in_brackets") is True, "Pin indexed write no longer sets args_in_brackets")
        writes[0]["call_form"] = "ParenthesizedDirect"
        mutated = _encode_artifact(indexed)
        check(sha256(mutated) != witness["candidate_artifact_sha256"], "indexed-call mutation did not repair to a distinct digest")
        result = _normalize(
            case,
            candidate_schema,
            pin_schema,
            artifact_bytes=mutated,
            expected_artifact_sha256=sha256(mutated),
        )
        outcome = _mutation_outcome(case, indexed, result, witness["label"] + " indexed-write flags")
        if result.normalization_status == "Complete":
            mutated_call = _indexed_write_call(result.tree)
            check(mutated_call is not None, "normalized indexed-write mutation lost the Call node")
            check(
                _pin_field_value(mutated_call, "name_size") != 0
                and _pin_field_value(mutated_call, "args_in_brackets") is False,
                "candidate call-form mutation did not falsify both indexed-write Pin flags",
            )
        print(f"PASS: indexed-write name_size/bracket control reached {outcome}")

    if witness["order"] == 68:
        marker = b"\n      else\n"
        marker_offset = case["source_bytes"].find(marker)
        check(
            marker_offset >= 0 and case["source_bytes"].find(marker, marker_offset + 1) < 0,
            "ordinary If witness does not have one exact explicit-else source marker",
        )
        insertion_offset = marker_offset + len(b"\n      ")
        changed_source = (
            case["source_bytes"][:insertion_offset]
            + b" "
            + case["source_bytes"][insertion_offset:]
        )
        shifted_else = copy.deepcopy(original)
        _shift_candidate_ranges(shifted_else, insertion_offset)
        member = _rebound_source(witness, shifted_else, changed_source)
        mutated = _encode_artifact(shifted_else)
        check(len(changed_source) == witness["source_bytes"] + 1, "explicit-else mutation source length is not rebound")
        check(member["sha256"] == sha256(changed_source), "explicit-else mutation source digest is not rebound")
        check(sha256(mutated) != witness["candidate_artifact_sha256"], "explicit-else mutation did not repair to a distinct digest")
        result = _normalize(
            case,
            candidate_schema,
            pin_schema,
            artifact_bytes=mutated,
            expected_artifact_sha256=sha256(mutated),
            expected_member=member,
            source_bytes=changed_source,
        )
        label = witness["label"] + " explicit-else location"
        outcome = _mutation_outcome(
            case,
            shifted_else,
            result,
            label,
            source_sha256=member["sha256"],
        )
        if result.normalization_status == "Complete":
            original_line, original_column = _location_coordinates(_if_else_location(case["pin_tree"]))
            mutated_line, mutated_column = _location_coordinates(_if_else_location(result.tree))
            check(
                (mutated_line, mutated_column) == (original_line, original_column + 1),
                "inserted space before else did not move the normalized explicit-else marker by one column",
            )
        else:
            _assert_bound_provenance(
                result,
                witness,
                mutated,
                label,
                source_sha256=member["sha256"],
            )
        print(f"PASS: ordinary If explicit-else mutation reached {outcome}")


def _rewrite_location_filenames(value: Any, old_name: str, new_name: str) -> int:
    changed = 0
    if isinstance(value, list):
        for item in value:
            changed += _rewrite_location_filenames(item, old_name, new_name)
    elif isinstance(value, dict):
        if value.get("$record") == "Crystal::Location" and isinstance(value.get("fields"), list):
            for field in value["fields"]:
                if type(field) is dict and field.get("name") == "filename" and field.get("value") == old_name:
                    field["value"] = new_name
                    changed += 1
        for item in value.values():
            changed += _rewrite_location_filenames(item, old_name, new_name)
    return changed


def _run_unlisted_filename_control(
    case: dict[str, Any], candidate_schema: dict[str, Any], pin_schema: dict[str, Any]
) -> None:
    witness = case["witness"]
    old_name = witness["logical_path"]
    new_name = "logical/caller-controlled-unlisted-name.cr"
    document = copy.deepcopy(_json(case["candidate_artifact"], witness["label"] + " candidate artifact"))
    document["member"]["path"] = new_name
    document["source_unit"]["uri"] = f"source-closure://{CAPTURE['manifest_sha256']}/{new_name}"
    rebound_artifact = _encode_artifact(document)
    rebound_member = _member(witness)
    rebound_member["path"] = new_name

    result = _normalize(
        case,
        candidate_schema,
        pin_schema,
        artifact_bytes=rebound_artifact,
        expected_artifact_sha256=sha256(rebound_artifact),
        expected_member=rebound_member,
    )
    check(
        result.candidate_parse_status == "Complete"
        and result.candidate_parse_issue is None
        and result.candidate_projection_status == "Complete"
        and result.candidate_projection_issue is None,
        "unlisted logical filename changed authenticated producer statuses",
    )
    check(
        result.normalization_status == "Complete" and result.tree is not None and result.issue is None,
        "unlisted logical filename was rejected or yielded a partial result",
    )
    expected_tree = copy.deepcopy(case["pin_tree"])
    rewritten = _rewrite_location_filenames(expected_tree, old_name, new_name)
    check(rewritten > 0, "Pin control has no parser filename locations to rebind")
    comparison = compare_graphs(result.tree, expected_tree)
    check(
        isinstance(comparison, Equal),
        f"caller-provided logical filename did not propagate: {comparison!r}",
    )
    _assert_bound_provenance(
        result,
        witness,
        rebound_artifact,
        witness["label"] + " unlisted logical filename",
    )
    _assert_role_partition(
        result,
        document,
        witness["label"] + " unlisted logical filename",
    )


def _run_source_translation_control(
    case: dict[str, Any], candidate_schema: dict[str, Any], pin_schema: dict[str, Any]
) -> None:
    """Require the same admitted source after a line-preserving prefix translation."""
    witness = case["witness"]
    original = _json(case["candidate_artifact"], witness["label"] + " candidate artifact")
    translated_source = b"\n" + case["source_bytes"]
    translated_document = copy.deepcopy(original)
    # Prefixing one LF moves every old source byte boundary by exactly one.
    _shift_candidate_ranges(translated_document["tree"], 0)
    translated_member = _rebound_source(witness, translated_document, translated_source)
    translated_artifact = _encode_artifact(translated_document)
    result = _normalize(
        case,
        candidate_schema,
        pin_schema,
        artifact_bytes=translated_artifact,
        expected_artifact_sha256=sha256(translated_artifact),
        expected_member=translated_member,
        source_bytes=translated_source,
    )
    label = witness["label"] + " LF source translation"
    check(result.candidate_parse_status == "Complete", f"{label} changed parse status")
    check(result.candidate_projection_status == "Complete", f"{label} changed projection status")
    check(
        result.normalization_status == "Complete" and result.tree is not None and result.issue is None,
        f"{label} did not normalize completely: {_issue_text(result)}",
    )
    _assert_bound_provenance(
        result,
        witness,
        translated_artifact,
        label,
        source_sha256=translated_member["sha256"],
    )
    _assert_role_partition(result, translated_document, label)
    expected_tree = copy.deepcopy(case["pin_tree"])
    shifted_locations = _shift_pin_location_lines(expected_tree)
    check(shifted_locations > 0, f"{label} Pin graph has no locations to translate")
    comparison = compare_graphs(result.tree, expected_tree)
    check(
        isinstance(comparison, Equal),
        f"{label} changed the normalized graph beyond source line translation: {comparison!r}",
    )


def main() -> None:
    candidate_schema, pin_schema, cases = _load_inputs()
    _run_singleton_call_block_reanchor_control()
    print("PASS: singleton MethodBody reanchor preserves Call/Block identity")
    for case in cases:
        _run_authentication_controls(case, candidate_schema, pin_schema)
    _run_comparator_controls(cases[0]["pin_tree"])
    print("PASS: authenticated binding, status-separation, and comparator falsifier controls")

    _run_candidate_wire_controls(cases[0], candidate_schema, pin_schema)
    _run_geometry_control(cases[0], candidate_schema, pin_schema)
    print("PASS: repaired-digest candidate wire refusals and tab-geometry refusal")

    failures: list[str] = []
    for case in cases:
        result = _normalize(case, candidate_schema, pin_schema)
        failure = _pair_failure(case, result)
        if failure is None:
            print(f"PASS: {case['witness']['label']} matches the complete raw Pin graph")
        else:
            failures.append(failure)

    if failures:
        for failure in failures:
            print(f"RED: {failure}")
        raise AssertionError("both authenticated candidate/Pin pairs must normalize completely and compare equal")

    _run_pair_mutation_controls(cases[0], candidate_schema, pin_schema)
    _run_pair_mutation_controls(cases[1], candidate_schema, pin_schema)
    _run_unlisted_filename_control(cases[0], candidate_schema, pin_schema)
    _run_source_translation_control(cases[1], candidate_schema, pin_schema)
    print(f"PASS: candidate-to-Pin AST normalizer ({PASS_COUNT} assertions)")


if __name__ == "__main__":
    main()
