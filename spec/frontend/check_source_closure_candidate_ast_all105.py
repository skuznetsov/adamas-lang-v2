#!/usr/bin/env python3
"""Run the bounded offline all-105 source-closure matrix and its falsifiers."""

from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import sys
from typing import Any


ROOT = Path("/Users/sergey/Projects/Adamas/adamas_v2")
SCRATCH = Path("/private/tmp/adamas-v2-source-closure-all105-preparation-20261008-04")
CHECKPOINT = SCRATCH / "all105-checkpoint-08"
MATRIX_OUTPUT = CHECKPOINT / "matrix-output-01"
PYTHON = Path("/opt/homebrew/Caskroom/miniconda/base/bin/python3.12")
CURRENT_MANIFEST = SCRATCH / "static-local-manifest-09.json"
LINEAGE_RECEIPT = SCRATCH / "manifest09-lineage-check.json"
HISTORICAL_MANIFEST = Path(
    "/private/tmp/adamas-v2-current-closure-manifest-refresh-20261008-01/static-local-manifest-04.json"
)
CANDIDATE_RUN = Path(
    "/private/tmp/adamas-v2-candidate-tree-producer-preflight-20261008-08/full-run"
)
PIN_ROOT = Path(
    "/private/tmp/adamas-v2-current-closure-pin-schema-20261008-01/all105-capture-preflight-20261008-02"
)
PIN_SCHEMA = ROOT / "tools/oracle/pin_full_ast_projection/schema-v1.json"
CANDIDATE_SCHEMA = ROOT / "tools/candidate/source_closure_candidate_schema_v1.json"

CURRENT_HEAD = "1dc5f8ae9e5a15eddee5e00a2ed0812a64dc0a16"
HISTORICAL_HEAD = "30c6020dc4e2ae04b3c4214adda86b69de4ee078"
CURRENT_MANIFEST_SHA256 = "d8f79e59472982ee2cb0f1dd63092419e26c71edbf182854d7439b9fc28c6539"
CURRENT_CLOSURE_SHA256 = "bff6b9fd04739f577132590f51b7a92e02f26de6aca1de55a08b75d5287546c5"
LINEAGE_SHA256 = "d06603f1715d870f86183f7c5e3e99dca1317a9b8ca6f4b5990cd83f090eae6e"
HISTORICAL_MANIFEST_SHA256 = "391665a59af278156ec209ec936fac55a7f2e9cdd7e19964d325ebabcf820e42"
HISTORICAL_CLOSURE_SHA256 = CURRENT_CLOSURE_SHA256
CANDIDATE_VIEW_SHA256 = "b1e62b12b5643f289b51ae66c39dfb1565b4029adc7c43b1a5e398aa01a5368e"
CANDIDATE_INDEX_SHA256 = "793060d02e80492a099caa899e14177e2f1a3df91539eee6da38dbf40fd38a62"
CANDIDATE_RECORD_SHA256 = "5aa5573684e7e1bda3000f8c3172095e7245c0cf9233a48c34050e38ddc65cbb"
PIN_PREFLIGHT_SHA256 = "26ba0cf2ae3cdbb3d6ebbb9ddabe02b0dc745fe93b3a53a4757897be833475c5"
PIN_RELEASE_SHA256 = "c7cebfd44a29870f63eb6c21b65399413018e2bb9b9c19b3dee277b730882e14"
PIN_PRECHILD_SHA256 = "2a9c62ebb14dff5de967d6e1d0d606175cd93944b101a114335779deee9fd3e7"
PIN_TERMINAL_SHA256 = "9219c4ad0d80e4d6ceb390881ec32137a0580b2f6854a6471052c17fbc6c0bb9"
PIN_RECORD_SHA256 = "2ac853bf5f671d5a64d75172799f3eb99cab563c464c5f854ea17989cbd46b35"
PIN_INDEX_SHA256 = "0d6eb4a6e64e22fc798eb4b2f75813cd0f1e3c31d2296b753a473ec52acd8799"
PIN_SCHEMA_SHA256 = "feae9121410ddd2a414db15d1c5006f8868ee27ead9e2389fc9a2b6cb746e00d"
CANDIDATE_SCHEMA_SHA256 = "b1df53e2c4d4c03dde69a0bb72233c7960c4ef30a509ecf15018a1d313ef30de"
PIN = ("1.21.1", "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef", "730a7bb495489de56f9d9681e2f6fbcf86d64794")


def _imports() -> tuple[Any, ...]:
    sys.path.insert(0, str(ROOT))
    from tools.candidate.source_closure_ast_comparison import batch_inputs, batch_rows, normalize, offline_batch
    from tools.candidate.source_closure_ast_comparison.pin_capture import (
        PinCaptureBinding,
        authenticate_pin_capture,
        _parse_json,
        _read_absolute_regular,
    )
    from spec.frontend.source_closure_all105_checks.batch_falsifiers import check_authenticated_pairing
    from spec.frontend.source_closure_all105_checks.batch_input_falsifiers import check_public_batch_caller_bindings
    from spec.frontend.source_closure_all105_checks.batch_input_falsifiers import check_versioned_lineage_contract
    from spec.frontend.source_closure_all105_checks.batch_transition_falsifiers import (
        check_forged_complete_without_tree,
        check_truthful_unsupported_is_not_equal,
    )
    from spec.frontend.source_closure_all105_checks.candidate_wire_falsifiers import (
        check_repaired_digest_candidate_wire_mutations,
    )
    from spec.frontend.source_closure_all105_checks.comparison_falsifiers import (
        check_authenticated_pin_graph_mutations,
    )
    from spec.frontend.source_closure_all105_checks.normalizer_boundary_falsifiers import (
        check_candidate_authentication_refusals,
        check_constant_assignment_normalizer_boundaries,
        check_order_zero_constant_assignment_witness,
        check_visibility_modifier_helper_construction,
        check_visibility_modifier_helper_guard_controls,
        check_visibility_modifier_normalizer_boundaries,
    )
    from spec.frontend.source_closure_all105_checks.output_falsifiers import (
        check_occupied_output_is_preserved,
        claim_absent_output_directory,
    )
    from spec.frontend.source_closure_all105_checks.pin_chain_falsifiers import (
        check_pin_caller_bound_capture_digests,
        check_pin_index_duplicate_identity,
        check_pin_input_snapshot_duplicate,
        check_pin_status_count_maps,
        check_pin_symlink_input_snapshot,
        check_pin_row_receipt_raw_and_artifact_crosslinks,
        check_pin_terminal_and_index_crosslinks,
        check_persisted_pin_ordinals_require_exact_int,
    )
    from spec.frontend.source_closure_all105_checks.pin_profile_falsifiers import (
        check_pin_profile_mutations,
        check_pin_schema_drift_is_rejected,
    )
    from spec.frontend.source_closure_all105_checks.strict_io_falsifiers import check_strict_offline_input_guards
    return (
        batch_inputs,
        batch_rows,
        normalize,
        offline_batch,
        PinCaptureBinding,
        authenticate_pin_capture,
        _parse_json,
        _read_absolute_regular,
        check_authenticated_pairing,
        check_public_batch_caller_bindings,
        check_versioned_lineage_contract,
        check_forged_complete_without_tree,
        check_truthful_unsupported_is_not_equal,
        check_repaired_digest_candidate_wire_mutations,
        check_authenticated_pin_graph_mutations,
        check_candidate_authentication_refusals,
        check_constant_assignment_normalizer_boundaries,
        check_order_zero_constant_assignment_witness,
        check_visibility_modifier_helper_construction,
        check_visibility_modifier_helper_guard_controls,
        check_visibility_modifier_normalizer_boundaries,
        check_occupied_output_is_preserved,
        claim_absent_output_directory,
        check_pin_caller_bound_capture_digests,
        check_pin_index_duplicate_identity,
        check_pin_input_snapshot_duplicate,
        check_pin_status_count_maps,
        check_pin_symlink_input_snapshot,
        check_pin_row_receipt_raw_and_artifact_crosslinks,
        check_pin_terminal_and_index_crosslinks,
        check_persisted_pin_ordinals_require_exact_int,
        check_pin_profile_mutations,
        check_pin_schema_drift_is_rejected,
        check_strict_offline_input_guards,
    )


def _binding_types(
    PinCaptureBinding: Any,
    batch_inputs: Any,
    parse_json: Any,
    read_absolute_regular: Any,
) -> tuple[Any, dict[str, Any]]:
    pin_binding = PinCaptureBinding(
        repo_root=ROOT,
        run_dir=PIN_ROOT / "run",
        preflight_sha256=PIN_PREFLIGHT_SHA256,
        release_sha256=PIN_RELEASE_SHA256,
        prechild_sha256=PIN_PRECHILD_SHA256,
        terminal_sha256=PIN_TERMINAL_SHA256,
        record_sha256=PIN_RECORD_SHA256,
        index_sha256=PIN_INDEX_SHA256,
        producer_head=HISTORICAL_HEAD,
        manifest_sha256=HISTORICAL_MANIFEST_SHA256,
        closure_sha256=HISTORICAL_CLOSURE_SHA256,
        pin=PIN,
        pin_schema_path=PIN_SCHEMA,
        pin_schema_sha256=PIN_SCHEMA_SHA256,
    )
    binding = batch_inputs.BatchInputBinding(
        repo_root=ROOT,
        current_manifest_path=CURRENT_MANIFEST,
        current_manifest_sha256=CURRENT_MANIFEST_SHA256,
        current_closure_sha256=CURRENT_CLOSURE_SHA256,
        current_head=CURRENT_HEAD,
        lineage_receipt_path=LINEAGE_RECEIPT,
        lineage_sha256=LINEAGE_SHA256,
        historical_manifest_path=HISTORICAL_MANIFEST,
        historical_manifest_sha256=HISTORICAL_MANIFEST_SHA256,
        historical_closure_sha256=HISTORICAL_CLOSURE_SHA256,
        historical_head=HISTORICAL_HEAD,
        candidate_run_dir=CANDIDATE_RUN,
        candidate_view_sha256=CANDIDATE_VIEW_SHA256,
        candidate_index_sha256=CANDIDATE_INDEX_SHA256,
        candidate_record_sha256=CANDIDATE_RECORD_SHA256,
        pin=PIN,
        pin_capture_binding=pin_binding,
    )
    raw_schema = read_absolute_regular(PIN_SCHEMA, 1024 * 1024, "Pin schema for all105 checks")
    if hashlib.sha256(raw_schema).hexdigest() != PIN_SCHEMA_SHA256:
        raise RuntimeError("Pin schema bytes differ from the fixed all105 binding")
    schema = parse_json(raw_schema, cap=1024 * 1024, label="Pin schema for all105 checks")
    if type(schema) is not dict:
        raise RuntimeError("Pin schema root is not an object")
    candidate_schema_raw = batch_inputs._read_absolute_regular(
        CANDIDATE_SCHEMA, 1024 * 1024, "candidate schema for all105 checks"
    )
    if hashlib.sha256(candidate_schema_raw).hexdigest() != CANDIDATE_SCHEMA_SHA256:
        raise RuntimeError("candidate schema bytes differ from the fixed all105 binding")
    return binding, {"pin_binding": pin_binding, "pin_schema": schema}


def _write_new(path: Path, raw: bytes) -> None:
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600)
    with os.fdopen(fd, "wb") as stream:
        stream.write(raw)
        stream.flush()
        os.fsync(stream.fileno())


def main() -> int:
    if len(sys.argv) != 1:
        raise RuntimeError("the all105 checker accepts no arguments")
    modules = _imports()
    (
        batch_inputs,
        batch_rows,
        _normalize,
        offline_batch,
        PinCaptureBinding,
        authenticate_pin_capture,
        _parse_json,
        _read_absolute_regular,
        check_authenticated_pairing,
        check_public_batch_caller_bindings,
        check_versioned_lineage_contract,
        check_forged_complete_without_tree,
        check_truthful_unsupported_is_not_equal,
        check_repaired_digest_candidate_wire_mutations,
        check_authenticated_pin_graph_mutations,
        check_candidate_authentication_refusals,
        check_constant_assignment_normalizer_boundaries,
        check_order_zero_constant_assignment_witness,
        check_visibility_modifier_helper_construction,
        check_visibility_modifier_helper_guard_controls,
        check_visibility_modifier_normalizer_boundaries,
        check_occupied_output_is_preserved,
        claim_absent_output_directory,
        check_pin_caller_bound_capture_digests,
        check_pin_index_duplicate_identity,
        check_pin_input_snapshot_duplicate,
        check_pin_status_count_maps,
        check_pin_symlink_input_snapshot,
        check_pin_row_receipt_raw_and_artifact_crosslinks,
        check_pin_terminal_and_index_crosslinks,
        check_persisted_pin_ordinals_require_exact_int,
        check_pin_profile_mutations,
        check_pin_schema_drift_is_rejected,
        check_strict_offline_input_guards,
    ) = modules

    controls: dict[str, int] = {
        "strict_io": check_strict_offline_input_guards(),
    }
    binding, pin_values = _binding_types(
        PinCaptureBinding,
        batch_inputs,
        _parse_json,
        _read_absolute_regular,
    )
    controls["public_batch_caller_bindings"] = check_public_batch_caller_bindings(binding)
    inputs = batch_inputs.authenticate_batch_inputs(binding)
    if len(inputs.pairs) != 105:
        raise RuntimeError("public batch authenticator did not return 105 paired rows")
    controls["versioned_lineage_schema"] = check_versioned_lineage_contract(binding)
    capture = authenticate_pin_capture(binding.pin_capture_binding, tuple(pair.key for pair in inputs.pairs), pin_values["pin_schema"])
    controls["pin_caller_bound_capture_digests"] = check_pin_caller_bound_capture_digests(capture)
    controls["pin_terminal_index_crosslinks"] = check_pin_terminal_and_index_crosslinks(capture)
    controls["pin_input_snapshot_duplicate"] = check_pin_input_snapshot_duplicate(capture)
    controls["pin_symlink_input_snapshot"] = check_pin_symlink_input_snapshot(capture)
    controls["pin_status_count_maps"] = check_pin_status_count_maps(capture)
    controls["pin_duplicate_identity"] = check_pin_index_duplicate_identity(capture)
    controls["pin_exact_int_ordinals"] = check_persisted_pin_ordinals_require_exact_int(capture)
    controls["pin_schema_drift"] = check_pin_schema_drift_is_rejected(capture)
    controls["pairing"] = check_authenticated_pairing(
        tuple(pair.candidate for pair in inputs.pairs),
        tuple(pair.pin for pair in inputs.pairs),
        inputs.pairs,
    )

    required = {
        "src/adamas_v2/frontend/raw_byte_range.cr": 4,
        "src/adamas_v2/semantic/nominal_index.cr": 68,
    }
    ready = [
        pair for pair in inputs.pairs
        if pair.candidate.parse_status == "Complete" and pair.candidate.projection_status == "Complete"
    ]
    if len(ready) != 15:
        raise RuntimeError(f"authenticated candidate Complete parse/projection count changed: {len(ready)}")
    frontier_counts: dict[str, int] = {}
    for pair in inputs.pairs:
        status = (
            pair.candidate.parse_status
            if pair.candidate.parse_status != "Complete"
            else pair.candidate.projection_status
        )
        frontier_counts[status] = frontier_counts.get(status, 0) + 1
    if frontier_counts != {"Complete": 15, "Unsupported": 89, "Rejected": 1}:
        raise RuntimeError(f"authenticated candidate frontier roster changed: {frontier_counts}")
    witness_pairs = {
        path: next((pair for pair in ready if pair.key.path == path and pair.candidate.order == order), None)
        for path, order in required.items()
    }
    if any(pair is None for pair in witness_pairs.values()):
        raise RuntimeError("one of the two original parity witnesses is absent from the authenticated ready rows")
    constant_assignment_pair = next(
        (
            pair
            for pair in ready
            if (pair.key.path, pair.key.source_bytes, pair.key.source_sha256)
            == (
                "src/adamas_v2.cr",
                4_943,
                "d9397924db1dd54ebed6b4503412daf01cf263e55d3ace80f8e2d1e71b807905",
            )
            and pair.candidate.order == 0
        ),
        None,
    )
    if constant_assignment_pair is None:
        raise RuntimeError("source-key-bound order-zero constant-assignment candidate row is absent")
    constant_assignment_materialized = inputs.materialize_pair(constant_assignment_pair)
    if constant_assignment_materialized.pin_tree is None or len(constant_assignment_materialized.pin_tree["objects"]) != 97:
        raise RuntimeError("source-key-bound order-zero constant-assignment Pin graph is not the expected 97-object tree")
    controls["constant_assignment_normalizer_boundaries"] = check_constant_assignment_normalizer_boundaries(
        constant_assignment_materialized
    )
    del constant_assignment_materialized

    visibility_modifier_pair = next(
        (
            pair
            for pair in ready
            if (pair.key.path, pair.key.source_bytes, pair.key.source_sha256)
            == (
                "src/adamas_v2/frontend/source_revision.cr",
                2_628,
                "76be7bc929b004b8a9c8e3d98c88bc35dd5a3c84da2d3bea8482cd867ab7959f",
            )
            and pair.candidate.order == 1
            and pair.pin.ordinal == 2
        ),
        None,
    )
    if visibility_modifier_pair is None:
        raise RuntimeError("source-key-bound order-1 visibility-modifier candidate row is absent")
    visibility_modifier_materialized = inputs.materialize_pair(visibility_modifier_pair)
    controls["visibility_modifier_helper_construction"] = check_visibility_modifier_helper_construction(
        visibility_modifier_materialized
    )
    controls["visibility_modifier_helper_guard_controls"] = check_visibility_modifier_helper_guard_controls(
        visibility_modifier_materialized
    )
    controls["visibility_modifier_normalizer_boundaries"] = check_visibility_modifier_normalizer_boundaries(
        visibility_modifier_materialized
    )
    del visibility_modifier_materialized

    selected = next(pair for pair in inputs.pairs if pair.candidate.order == 4)
    materialized = inputs.materialize_pair(selected)
    if materialized.pin_tree is None:
        raise RuntimeError("the mandatory raw_byte_range Pin tree is unavailable")
    pin_row = capture.rows_by_key[selected.key]
    controls["pin_row_receipt_raw_artifact_crosslinks"] = check_pin_row_receipt_raw_and_artifact_crosslinks(capture, pin_row)
    controls["pin_profile_policy"] = check_pin_profile_mutations(capture, pin_row)
    controls["candidate_wire"] = check_repaired_digest_candidate_wire_mutations(materialized)
    controls["candidate_normalizer_boundary"] = check_candidate_authentication_refusals(materialized)
    controls["real_comparator_graph_mutations"] = check_authenticated_pin_graph_mutations(
        materialized.pin_tree,
        pin_values["pin_schema"],
    )
    del materialized
    controls["output_no_clobber"] = check_occupied_output_is_preserved()
    controls["forged_complete_missing_tree"] = check_forged_complete_without_tree(inputs)
    controls["truthful_unsupported_and_phase_independence"] = check_truthful_unsupported_is_not_equal(inputs)

    result = offline_batch.run_batch(inputs)
    constant_assignment_outcome = check_order_zero_constant_assignment_witness(inputs, result)
    matrix_raw = batch_rows.encode_result(result)
    matrix_doc = json.loads(matrix_raw.decode("ascii"))
    if result.summary["row_count"] != 105 or result.summary["candidate_complete_attempts"] != 15:
        raise RuntimeError(f"matrix row/normalization attempt count differs: {result.summary}")
    if len({row.key for row in result.rows}) != 105 or len({row.key.path for row in result.rows}) != 105:
        raise RuntimeError("matrix does not preserve 105 unique source identities")
    result_frontiers: dict[str, int] = {}
    for row in result.rows:
        status = row.candidate_parse_status if row.candidate_parse_status != "Complete" else row.candidate_projection_status
        result_frontiers[status] = result_frontiers.get(status, 0) + 1
    if result_frontiers != frontier_counts:
        raise RuntimeError(f"matrix did not preserve authenticated candidate frontiers: {result_frontiers}")
    if sum(row.normalization_status == "NotAttempted" for row in result.rows) != 90:
        raise RuntimeError("matrix changed the skipped normalization count for incomplete candidate frontiers")
    rows_by_path = {row.key.path: row for row in result.rows}
    expected_equal = {
        "src/adamas_v2.cr": (0, 1, 97),
        "src/adamas_v2/frontend/raw_byte_range.cr": (4, 5, 130),
        "src/adamas_v2/semantic/nominal_index.cr": (68, 69, 66),
    }
    for path, (candidate_order, pin_ordinal, object_count) in expected_equal.items():
        row = rows_by_path.get(path)
        if row is None or (row.candidate_order, row.pin_ordinal) != (candidate_order, pin_ordinal):
            raise RuntimeError(f"matrix row identity changed for mandatory witness {path}")
        if row.normalization_status != "Complete" or row.comparison_status != "Equal":
            raise RuntimeError(
                f"mandatory witness did not normalize and compare Equal: {path}: "
                f"{row.normalization_status}/{row.comparison_status} {row.comparison_path!r} {row.comparison_reason!r}"
            )
        if row.comparison_object_pairs != object_count or row.pin_object_count != object_count:
            raise RuntimeError(f"mandatory witness did not compare every Pin object for {path}")
    controls["equal_regression_witnesses"] = 3
    if matrix_doc.get("member_count") != 105 or matrix_doc.get("summary") != result.summary:
        raise RuntimeError("canonical matrix encoding disagrees with the validated BatchResult")
    if len(matrix_raw) > 1024 * 1024:
        raise RuntimeError("canonical matrix exceeds the fixed 1 MiB bound")

    claim_absent_output_directory(MATRIX_OUTPUT)
    matrix_path = MATRIX_OUTPUT / "matrix.json"
    _write_new(matrix_path, matrix_raw)
    summary = {
        "schema": "adamas-source-closure-all105-check-receipt/v1",
        "status": "diagnostic_matrix_generated",
        "matrix_path": str(matrix_path),
        "matrix_bytes": len(matrix_raw),
        "matrix_sha256": hashlib.sha256(matrix_raw).hexdigest(),
        "summary": result.summary,
        "candidate_frontiers": frontier_counts,
        "equal_regression_witnesses": 3,
        "constant_assignment_order_zero": constant_assignment_outcome,
        "control_groups": controls,
        "control_group_count": len(controls),
    }
    sys.stdout.write(json.dumps(summary, sort_keys=True, separators=(",", ":")) + "\n")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        sys.stderr.write(f"all105-check-failed: {type(exc).__name__}: {exc}\n")
        raise SystemExit(1)
