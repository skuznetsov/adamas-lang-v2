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
SCRATCH = Path("/private/tmp/adamas-v2-post-parser-source-closure-phase1-20261008-01")
CHECKPOINT = SCRATCH / "all105-checkpoint-09"
MATRIX_OUTPUT = CHECKPOINT / "matrix-output-02"
PYTHON = Path("/opt/homebrew/Caskroom/miniconda/base/bin/python3.12")
CURRENT_MANIFEST = SCRATCH / "manifest-producer-01/static-local-manifest-10.json"
LINEAGE_RECEIPT = CHECKPOINT / "manifest10-lineage-check-v2.json"
HISTORICAL_MANIFEST = CURRENT_MANIFEST
CANDIDATE_RUN = Path(
    "/private/tmp/adamas-v2-post-parser-candidate-capture-preparation-20261008-02/full-run-04"
)
PIN_ROOT = SCRATCH / "pin-capture-02"
PIN_SCHEMA = ROOT / "tools/oracle/pin_full_ast_projection/schema-v1.json"
CANDIDATE_SCHEMA = ROOT / "tools/candidate/source_closure_candidate_schema_v1.json"

CURRENT_HEAD = "70c91b203bd852e6ec21c2c81f39cb696e0a7489"
HISTORICAL_HEAD = CURRENT_HEAD
CURRENT_MANIFEST_SHA256 = "90954984cd0d69a5eb21682cbdf1b33bc92927ce83d4d72e575005eb3827fbb4"
CURRENT_CLOSURE_SHA256 = "90aea041395fd1c312ad22766af65921971ac4699b2effdd98bc6a0917726bbb"
LINEAGE_SHA256 = "540d726784d5ac69f26b0859a0fe63f572de480117ba7e5e53612d5b332f74e1"
HISTORICAL_MANIFEST_SHA256 = CURRENT_MANIFEST_SHA256
HISTORICAL_CLOSURE_SHA256 = CURRENT_CLOSURE_SHA256
CANDIDATE_VIEW_SHA256 = "1a8fea11bb7f9679e86231bfacf4d31d22ff2ad71d8c78c647c39e1a16ace4fc"
CANDIDATE_INDEX_SHA256 = "776d0befc0402c1fbc765f277c24612d1f231f1c16e8b2b4b64482690704b532"
CANDIDATE_RECORD_SHA256 = "be0977d04e1d5482b22c92c19d17161947b8d869eb78486f7567b2a934c49444"
PIN_PREFLIGHT_SHA256 = "0f93f312665fc3450a22509976ad139ba02b0f1c036bfb0ff53850dfd337a139"
PIN_RELEASE_SHA256 = "c3a43a439b8c8cd6d8dfe5a35f1680f6b6daac33d656fd039cb1535450bbcf2d"
PIN_PRECHILD_SHA256 = "c3cb771349d667340f5a8ba3a8afcf8081e0240971d0f2883c1dc0d0088d792d"
PIN_TERMINAL_SHA256 = "45656e61e58cc5929d1ef49ab0508de7785ac97e1c9a2f383aff225d0e337577"
PIN_RECORD_SHA256 = "64ec5f8341e7dcac04486435ceab2e2d698f6273ec2867f138745e21e9ce679a"
PIN_INDEX_SHA256 = "483ec87467bd3383e949da7578167307f06565e7beefb5955bae0c2bc63024cd"
PIN_SCHEMA_SHA256 = "feae9121410ddd2a414db15d1c5006f8868ee27ead9e2389fc9a2b6cb746e00d"
CANDIDATE_SCHEMA_SHA256 = "636556adeb5316c1719362adfc66f9e2a5ed31323557f9f65e71730d4b0112ff"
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


def _candidate_ready(pair: Any) -> bool:
    return pair.candidate.parse_status == "Complete" and pair.candidate.projection_status == "Complete"


def _candidate_frontier(pair: Any) -> str:
    return pair.candidate.parse_status if pair.candidate.parse_status != "Complete" else pair.candidate.projection_status


def _frontier_counts(pairs: Any) -> dict[str, int]:
    counts: dict[str, int] = {}
    for pair in pairs:
        frontier = _candidate_frontier(pair)
        counts[frontier] = counts.get(frontier, 0) + 1
    return counts


def _validate_matrix_rows(inputs: Any, result: Any) -> dict[str, int]:
    """Check the matrix preserves authenticated input rows and legal phase transitions."""
    pairs_by_key = {pair.key: pair for pair in inputs.pairs}
    rows_by_key = {row.key: row for row in result.rows}
    if len(pairs_by_key) != len(inputs.pairs) or set(rows_by_key) != set(pairs_by_key):
        raise RuntimeError("matrix rows do not preserve the exact authenticated SourceKey set")
    if len(rows_by_key) != len(result.rows):
        raise RuntimeError("matrix contains duplicate SourceKey rows")

    frontiers: dict[str, int] = {}
    for row in result.rows:
        pair = pairs_by_key[row.key]
        candidate = pair.candidate
        pin = pair.pin
        expected_fields = (
            (row.candidate_order, candidate.order, "candidate order"),
            (row.candidate_capture_status, candidate.capture_status, "candidate capture status"),
            (row.candidate_parse_status, candidate.parse_status, "candidate parse status"),
            (row.candidate_parse_issue, candidate.parse_issue, "candidate parse issue"),
            (row.candidate_projection_status, candidate.projection_status, "candidate projection status"),
            (row.candidate_projection_issue, candidate.projection_issue, "candidate projection issue"),
            (row.candidate_artifact_name, candidate.artifact_name, "candidate artifact name"),
            (row.candidate_artifact_bytes, candidate.artifact_bytes, "candidate artifact size"),
            (row.candidate_artifact_sha256, candidate.artifact_sha256, "candidate artifact digest"),
            (row.pin_ordinal, pin.ordinal, "Pin ordinal"),
            (row.pin_status, pin.status, "Pin status"),
            (row.pin_artifact_status, pin.artifact_status, "Pin artifact status"),
            (row.pin_parse_status, pin.parse_status, "Pin parse status"),
            (row.pin_parse_issue, pin.parse_issue, "Pin parse issue"),
            (row.pin_projection_status, pin.projection_status, "Pin projection status"),
            (row.pin_projection_issue, pin.projection_issue, "Pin projection issue"),
            (row.pin_artifact_bytes, pin.artifact_bytes, "Pin artifact size"),
            (row.pin_artifact_sha256, pin.artifact_sha256, "Pin artifact digest"),
            (row.pin_receipt_sha256, pin.receipt_sha256, "Pin receipt digest"),
            (row.pin_tree_available, pin.tree_available, "Pin availability"),
            (row.pin_unavailable_issue, pin.unavailable_issue, "Pin unavailable issue"),
        )
        for actual, expected, label in expected_fields:
            if actual != expected:
                raise RuntimeError(f"matrix changed authenticated {label} for {row.key.path}")

        ready = _candidate_ready(pair)
        if ready != (row.normalization_status != "NotAttempted"):
            raise RuntimeError(f"matrix normalization attempt disagrees with candidate phase readiness for {row.key.path}")
        if row.normalization_status == "Complete" and row.pin_tree_available:
            if row.comparison_status not in {"Equal", "Mismatch", "ProjectionUnsupported"}:
                raise RuntimeError(f"complete graphs lack a comparator result for {row.key.path}")
        elif row.comparison_status != "NotAttempted":
            raise RuntimeError(f"matrix compared without two available Complete graphs for {row.key.path}")

        frontier = _candidate_frontier(pair)
        frontiers[frontier] = frontiers.get(frontier, 0) + 1

    return frontiers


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

    witness_specs = {
        "src/adamas_v2.cr": (
            4_943,
            "d9397924db1dd54ebed6b4503412daf01cf263e55d3ace80f8e2d1e71b807905",
            0,
            1,
            97,
        ),
        "src/adamas_v2/frontend/raw_byte_range.cr": (
            1_368,
            "416566bdbafb5e7526eae5571299df5393186febf309b4dfccff2bd5b9a87de1",
            4,
            5,
            130,
        ),
        "src/adamas_v2/semantic/nominal_index.cr": (
            1_091,
            "1d270964860d45772a268a222b824770156f5bdc998ba59256b336e8ea94aea4",
            68,
            69,
            66,
        ),
    }
    witness_pairs: dict[str, Any] = {}
    for path, (source_bytes, source_sha256, order, ordinal, _object_count) in witness_specs.items():
        key = batch_rows.SourceKey(path, source_bytes, source_sha256)
        matches = [pair for pair in inputs.pairs if pair.key == key]
        if len(matches) != 1:
            raise RuntimeError(f"mandatory equality SourceKey {path} matched {len(matches)} authenticated pairs")
        pair = matches[0]
        if (
            pair.candidate.order != order
            or pair.pin.ordinal != ordinal
            or not _candidate_ready(pair)
            or not pair.pin.tree_available
        ):
            raise RuntimeError(f"mandatory equality SourceKey lost its authenticated ready pair: {path}")
        witness_pairs[path] = pair
    frontier_counts = _frontier_counts(inputs.pairs)
    if sum(frontier_counts.values()) != len(inputs.pairs):
        raise RuntimeError("authenticated candidate frontier counts do not cover the paired rows")
    ready = [pair for pair in inputs.pairs if _candidate_ready(pair)]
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
    if constant_assignment_pair is None or constant_assignment_pair != witness_pairs["src/adamas_v2.cr"]:
        raise RuntimeError("source-key-bound order-zero constant-assignment pair is absent or changed")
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

    selected = witness_pairs["src/adamas_v2/frontend/raw_byte_range.cr"]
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
    result_frontiers = _validate_matrix_rows(inputs, result)
    if result.summary["row_count"] != len(inputs.pairs):
        raise RuntimeError(f"matrix row count differs from the authenticated pair roster: {result.summary}")
    if result.summary["candidate_complete_attempts"] != len(ready):
        raise RuntimeError(
            "normalizer attempt count differs from the authenticated Complete parse/projection rows: "
            f"{result.summary['candidate_complete_attempts']} != {len(ready)}"
        )
    if len({row.key.path for row in result.rows}) != len(inputs.pairs):
        raise RuntimeError("matrix does not preserve one row per unique authenticated source path")
    if result_frontiers != frontier_counts:
        raise RuntimeError(f"matrix did not preserve authenticated candidate frontiers: {result_frontiers}")
    rows_by_key = {row.key: row for row in result.rows}
    for path, (source_bytes, source_sha256, candidate_order, pin_ordinal, object_count) in witness_specs.items():
        key = batch_rows.SourceKey(path, source_bytes, source_sha256)
        row = rows_by_key.get(key)
        pair = witness_pairs[path]
        if row is None or (row.candidate_order, row.pin_ordinal) != (candidate_order, pin_ordinal):
            raise RuntimeError(f"matrix row identity changed for mandatory source-key witness {path}")
        if (
            row.candidate_artifact_sha256 != pair.candidate.artifact_sha256
            or row.pin_artifact_sha256 != pair.pin.artifact_sha256
            or row.normalization_status != "Complete"
            or row.comparison_status != "Equal"
        ):
            raise RuntimeError(
                f"mandatory source-key witness did not preserve its authenticated Equal result: {path}: "
                f"{row.normalization_status}/{row.comparison_status} {row.comparison_path!r} {row.comparison_reason!r}"
            )
        if row.comparison_object_pairs != object_count or row.pin_object_count != object_count:
            raise RuntimeError(f"mandatory source-key witness did not compare every Pin object for {path}")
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
