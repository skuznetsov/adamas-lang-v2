"""Targeted cross-link falsifiers for the immutable Pin capture.

The CLI first authenticates the full immutable capture through the public
``authenticate_pin_capture`` API. These controls then exercise production
policy helpers on copied parsed envelope documents or one-row file copies;
they do not claim a second full capture replay or a new capture observation.
"""

from __future__ import annotations

from copy import deepcopy
from dataclasses import replace
import hashlib
import json
from pathlib import Path
import tempfile
from types import MappingProxyType
from typing import Any, Callable

from tools.candidate.source_closure_ast_comparison import pin_capture


class PinChainFalsifierError(AssertionError):
    """A Pin capture cross-link mutation missed its production guard."""


def _encode(value: Any) -> bytes:
    return pin_capture._canonical_json(value)


def _source_keys(capture: Any) -> dict[tuple[str, int, str], Any]:
    return {
        (row.key.path, row.key.source_bytes, row.key.source_sha256): row.key
        for row in capture.rows
    }


def _expect_rejection(action: Callable[[], Any], fragment: str, label: str) -> None:
    try:
        action()
    except pin_capture.PinCaptureError as exc:
        if fragment not in str(exc):
            raise PinChainFalsifierError(
                f"{label} failed outside its intended production guard: {exc}"
            ) from exc
        return
    raise PinChainFalsifierError(f"{label} mutation was accepted")


def check_pin_caller_bound_capture_digests(capture: Any) -> int:
    """Reject drift in each caller-bound historical envelope document digest."""

    if type(capture) is not pin_capture.PinCapture:
        raise PinChainFalsifierError("caller-bound digest controls require public PinCapture output")
    binding = capture._binding
    for field in (
        "preflight_sha256",
        "release_sha256",
        "prechild_sha256",
        "terminal_sha256",
        "record_sha256",
        "index_sha256",
    ):
        original = getattr(binding, field)
        changed = ("0" if original[0] != "0" else "1") + original[1:]
        mutated_binding = replace(binding, **{field: changed})
        _expect_rejection(
            lambda b=mutated_binding: pin_capture._read_bound_capture_documents(b, capture._schema),
            f"Pin {field.removesuffix('_sha256')} bytes differ from caller-bound digest",
            f"caller-bound {field}",
        )
    return 6


def check_pin_terminal_and_index_crosslinks(capture: Any) -> int:
    """Reject repaired in-memory terminal/index conflicts at their own guard."""

    if type(capture) is not pin_capture.PinCapture:
        raise PinChainFalsifierError("terminal/index controls require public PinCapture output")
    binding = capture._binding
    docs = pin_capture._read_bound_capture_documents(binding, capture._schema)
    source_keys = _source_keys(capture)

    terminal = deepcopy(docs.terminal)
    terminal["attempted_count"] += 1
    _expect_rejection(
        lambda: pin_capture._validate_terminal_index(
            binding, source_keys, replace(docs, terminal=terminal)
        ),
        "Pin terminal field attempted_count differs from the authenticated full run",
        "terminal attempted-count cross-link",
    )

    record = deepcopy(docs.record)
    record["artifact_bytes_total"] += 1
    _expect_rejection(
        lambda: pin_capture._validate_terminal_index(
            binding, source_keys, replace(docs, record=record)
        ),
        "Pin terminal artifact total differs from record",
        "record artifact-total cross-link",
    )

    index = deepcopy(docs.index)
    index["artifact_bytes_total"] += 1
    _expect_rejection(
        lambda: pin_capture._validate_terminal_index(
            binding, source_keys, replace(docs, index=index)
        ),
        "Pin index field artifact_bytes_total differs from terminal",
        "index artifact-total cross-link",
    )
    return 3


def check_pin_input_snapshot_duplicate(capture: Any) -> int:
    """Reject a duplicate path after repairing the local snapshot digest."""

    if type(capture) is not pin_capture.PinCapture:
        raise PinChainFalsifierError("snapshot control requires public PinCapture output")
    docs = pin_capture._read_bound_capture_documents(capture._binding, capture._schema)
    preflight = deepcopy(docs.preflight)
    snapshot = preflight.get("input_bindings")
    if type(snapshot) is not list or len(snapshot) < 2:
        raise PinChainFalsifierError("authenticated Pin snapshot lacks enough rows for a duplicate-path control")
    snapshot[1]["path"] = snapshot[0]["path"]
    preflight["input_snapshot_sha256"] = hashlib.sha256(_encode(snapshot)).hexdigest()
    _expect_rejection(
        lambda: pin_capture._validate_input_snapshot(preflight),
        "Pin input snapshot contains a duplicate path",
        "repaired-digest duplicate snapshot path",
    )
    return 1


def check_pin_status_count_maps(capture: Any) -> int:
    """Check closed status-map shape, exact integer values, and row counts.

    The public capture has already authenticated all 105 Pin rows. This control
    rereads only the bounded envelope metadata and calls the narrow production
    counter validator; it does not rematerialize artifacts or graphs.
    """

    if type(capture) is not pin_capture.PinCapture:
        raise PinChainFalsifierError("status-count controls require public PinCapture output")
    binding = capture._binding
    docs = pin_capture._read_bound_capture_documents(binding, capture._schema)
    source_keys = _source_keys(capture)
    rows, commands = pin_capture._validate_terminal_index(binding, source_keys, docs)
    if len(rows) != 105 or len(commands) != 105 or len(capture.rows) != 105:
        raise PinChainFalsifierError("authenticated Pin capture does not have exactly 105 rows")

    parse_statuses = ("accepted", "rejected")
    projection_statuses = ("projected", "unsupported", "resource_limit", "not_attempted")
    if (
        parse_statuses != pin_capture._PIN_PARSE_STATUS_KEYS
        or projection_statuses != pin_capture._PIN_PROJECTION_STATUS_KEYS
    ):
        raise PinChainFalsifierError("Pin production status vocabulary differs from the closed captured schema")

    parse_counts = {status: 0 for status in parse_statuses}
    projection_counts = {status: 0 for status in projection_statuses}
    for row in capture.rows:
        if row.parse_status not in parse_counts or row.projection_status not in projection_counts:
            raise PinChainFalsifierError("authenticated Pin row has a status outside the closed vocabulary")
        parse_counts[row.parse_status] += 1
        projection_counts[row.projection_status] += 1

    index = docs.index
    pin_capture._validate_status_counts(
        index["parse_status_counts"], parse_counts, parse_statuses, len(rows), "parse_status_counts"
    )
    pin_capture._validate_status_counts(
        index["projection_status_counts"],
        projection_counts,
        projection_statuses,
        len(rows),
        "projection_status_counts",
    )

    missing_zero = deepcopy(index["projection_status_counts"])
    if projection_counts["unsupported"] != 0:
        raise PinChainFalsifierError("captured Pin unsupported count is not the intended zero-status control")
    del missing_zero["unsupported"]
    _expect_rejection(
        lambda: pin_capture._validate_status_counts(
            missing_zero, projection_counts, projection_statuses, len(rows), "projection_status_counts"
        ),
        "Pin index projection_status_counts must use the exact closed status keys",
        "omitted zero-count Pin projection status",
    )

    unknown_key = deepcopy(index["projection_status_counts"])
    unknown_key["unrecognized"] = 0
    _expect_rejection(
        lambda: pin_capture._validate_status_counts(
            unknown_key, projection_counts, projection_statuses, len(rows), "projection_status_counts"
        ),
        "Pin index projection_status_counts must use the exact closed status keys",
        "unknown Pin projection status key",
    )

    bool_zero = deepcopy(index["parse_status_counts"])
    if parse_counts["rejected"] != 0:
        raise PinChainFalsifierError("captured Pin rejected count is not the intended bool-as-zero control")
    bool_zero["rejected"] = False
    _expect_rejection(
        lambda: pin_capture._validate_status_counts(
            bool_zero, parse_counts, parse_statuses, len(rows), "parse_status_counts"
        ),
        f"Pin index parse_status_counts.rejected is outside [0, {len(rows)}]",
        "boolean-valued zero Pin parse count",
    )

    float_count = deepcopy(index["parse_status_counts"])
    float_count["accepted"] = float(parse_counts["accepted"])
    _expect_rejection(
        lambda: pin_capture._validate_status_counts(
            float_count, parse_counts, parse_statuses, len(rows), "parse_status_counts"
        ),
        f"Pin index parse_status_counts.accepted is outside [0, {len(rows)}]",
        "float-valued Pin parse count equal to the integer count",
    )

    wrong_count = deepcopy(index["parse_status_counts"])
    wrong_count["accepted"] = parse_counts["accepted"] - 1
    _expect_rejection(
        lambda: pin_capture._validate_status_counts(
            wrong_count, parse_counts, parse_statuses, len(rows), "parse_status_counts"
        ),
        "Pin index parse_status_counts differs from authenticated member rows",
        "well-typed but incorrect Pin parse count",
    )
    return 7


def check_pin_symlink_input_snapshot(capture: Any) -> int:
    """Accept the authenticated historical symlink row and reject malformed metadata.

    The positive case validates only the captured readlink target and recorded
    resolved path. It deliberately does not resolve or stat the historical
    producer path, whose ancestor symlink topology is not part of this snapshot.
    Mutants repair the local snapshot digest to reach the production row guards.
    """

    if type(capture) is not pin_capture.PinCapture:
        raise PinChainFalsifierError("symlink snapshot controls require public PinCapture output")
    docs = pin_capture._read_bound_capture_documents(capture._binding, capture._schema)
    preflight = deepcopy(docs.preflight)
    snapshot = preflight.get("input_bindings")
    if type(snapshot) is not list or len(snapshot) != preflight["input_count"]:
        raise PinChainFalsifierError("authenticated Pin snapshot length differs from its declared input_count")
    expected_row = {
        "bytes": 8,
        "kind": "symlink",
        "path": "/opt/homebrew/opt/llvm/bin/clang",
        "resolved_path": "/opt/homebrew/Cellar/llvm/22.1.8/bin/clang-22",
        "sha256": "4fc980b2e8ca46d1bc8224d3cdb1b0b5e0f64fba66cfba8e18ddb3b44770d66e",
        "target": "clang-22",
    }
    matches = [row for row in snapshot if type(row) is dict and row.get("path") == expected_row["path"]]
    if matches != [expected_row]:
        raise PinChainFalsifierError("historical clang symlink metadata differs from its captured observation")
    if pin_capture._validate_input_snapshot(preflight) != preflight.get("input_bytes_total"):
        raise PinChainFalsifierError("untouched authenticated Pin snapshot total changed")

    position = snapshot.index(expected_row)

    def reject_mutation(field: str, value: Any, fragment: str, label: str, *, repair_target: bool = False) -> None:
        mutated = deepcopy(preflight)
        row = mutated["input_bindings"][position]
        row[field] = value
        if repair_target:
            target_bytes = value.encode("utf-8", "strict")
            row["bytes"] = len(target_bytes)
            row["sha256"] = hashlib.sha256(target_bytes).hexdigest()
        mutated["input_snapshot_sha256"] = hashlib.sha256(_encode(mutated["input_bindings"])).hexdigest()
        _expect_rejection(
            lambda: pin_capture._validate_input_snapshot(mutated),
            fragment,
            label,
        )

    reject_mutation(
        "target",
        "bad\\target",
        f"Pin input snapshot row {position} has an unsafe symlink target",
        "repaired-digest unsafe symlink target",
        repair_target=True,
    )
    reject_mutation(
        "bytes",
        expected_row["bytes"] + 1,
        f"Pin input snapshot row {position} has inconsistent symlink metadata",
        "repaired-digest symlink target byte-count mismatch",
    )
    reject_mutation(
        "sha256",
        "0" * 64,
        f"Pin input snapshot row {position} has inconsistent symlink metadata",
        "repaired-digest symlink target hash mismatch",
    )
    reject_mutation(
        "resolved_path",
        expected_row["resolved_path"] + "/../clang-22",
        f"Pin input snapshot row[{position}].resolved_path contains a noncanonical path component",
        "repaired-digest noncanonical symlink resolved path",
    )
    return 5


def check_pin_index_duplicate_identity(capture: Any) -> int:
    """Reject two authenticated index positions naming one source identity."""

    if type(capture) is not pin_capture.PinCapture:
        raise PinChainFalsifierError("index-row control requires public PinCapture output")
    binding = capture._binding
    docs = pin_capture._read_bound_capture_documents(binding, capture._schema)
    source_keys = _source_keys(capture)
    rows, commands = pin_capture._validate_terminal_index(binding, source_keys, docs)
    if len(rows) != 105 or len(commands) != 105:
        raise PinChainFalsifierError("authenticated Pin index does not have exactly 105 rows")

    duplicate_rows = deepcopy(rows)
    duplicate_rows[1] = deepcopy(duplicate_rows[0])
    duplicate_rows[1]["ordinal"] = 2
    _expect_rejection(
        lambda: pin_capture._authenticate_member_rows(
            binding,
            source_keys,
            sum(key.source_bytes for key in source_keys.values()),
            capture._schema,
            capture._issue_type,
            docs,
            duplicate_rows,
            commands,
        ),
        "Pin index contains a duplicate source identity",
        "same-count duplicate Pin source identity",
    )
    return 1


def check_persisted_pin_ordinals_require_exact_int(capture: Any) -> int:
    """Reject bool-as-int in persisted index, command, and receipt ordinals.

    This targets the production exact-integer guards directly. It does not
    claim a relocated full-envelope replay; the caller first authenticates the
    immutable capture through the public loader.
    """

    if type(capture) is not pin_capture.PinCapture:
        raise PinChainFalsifierError("ordinal controls require public PinCapture output")
    binding = capture._binding
    docs = pin_capture._read_bound_capture_documents(binding, capture._schema)
    source_keys = _source_keys(capture)
    rows, commands = pin_capture._validate_terminal_index(binding, source_keys, docs)
    if len(rows) != 105 or len(commands) != 105:
        raise PinChainFalsifierError("authenticated Pin index does not have exactly 105 rows")

    changed_rows = deepcopy(rows)
    changed_rows[0]["ordinal"] = True
    _expect_rejection(
        lambda: pin_capture._authenticate_member_rows(
            binding,
            source_keys,
            sum(key.source_bytes for key in source_keys.values()),
            capture._schema,
            capture._issue_type,
            docs,
            changed_rows,
            commands,
        ),
        "Pin index member[1].ordinal is outside [1, 1]",
        "bool-valued persisted Pin index ordinal",
    )

    changed_commands = deepcopy(commands)
    changed_commands[0]["ordinal"] = True
    _expect_rejection(
        lambda: pin_capture._authenticate_member_rows(
            binding,
            source_keys,
            sum(key.source_bytes for key in source_keys.values()),
            capture._schema,
            capture._issue_type,
            docs,
            rows,
            changed_commands,
        ),
        "Pin preflight command[1].ordinal is outside [1, 1]",
        "bool-valued persisted Pin command ordinal",
    )

    _expect_rejection(
        lambda: pin_capture._validate_receipt_row(
            {"ordinal": True}, {}, {}, {}, binding
        ),
        f"Pin receipt ordinal is outside [1, {pin_capture.MAX_MEMBERS}]",
        "bool-valued persisted Pin receipt ordinal",
    )
    return 3


def _read_row_copy_inputs(
    capture: Any,
    row_ref: Any,
) -> tuple[Any, bytes, bytes, bytes, dict[str, Any], dict[str, Any], dict[str, Any]]:
    expected = capture._expectations.get(row_ref.key)
    if expected is None or capture.rows_by_key.get(row_ref.key) != row_ref:
        raise PinChainFalsifierError("row control did not receive a public authenticated Pin row")
    if not row_ref.tree_available or expected.artifact_path is None:
        raise PinChainFalsifierError("row control requires an authenticated complete Pin artifact")
    root = capture._binding.run_dir.parent
    receipt_raw = pin_capture._read_beneath(root, expected.receipt_path, pin_capture.MAX_RECEIPT_BYTES, "Pin falsifier receipt")
    stdout_raw = pin_capture._read_beneath(root, expected.stdout_path, pin_capture.MAX_RAW_TOTAL, "Pin falsifier stdout")
    stderr_raw = pin_capture._read_beneath(root, expected.stderr_path, pin_capture.MAX_RAW_TOTAL, "Pin falsifier stderr")
    artifact_raw = pin_capture._read_beneath(root, expected.artifact_path, pin_capture.MAX_ARTIFACT_BYTES_EACH, "Pin falsifier artifact")
    receipt = pin_capture._parse_json(receipt_raw, cap=pin_capture.MAX_RECEIPT_BYTES, label="Pin falsifier receipt")
    stdout = pin_capture._parse_json(stdout_raw, cap=pin_capture.MAX_RAW_TOTAL, label="Pin falsifier stdout")
    artifact = pin_capture._parse_json(artifact_raw, cap=pin_capture.MAX_ARTIFACT_BYTES_EACH, label="Pin falsifier artifact")
    if type(receipt) is not dict or type(receipt.get("member")) is not dict:
        raise PinChainFalsifierError("authenticated row receipt has no member object")
    if type(stdout) is not dict or type(artifact) is not dict:
        raise PinChainFalsifierError("authenticated stdout or artifact is not an object")
    return expected, receipt_raw, stdout_raw, stderr_raw, receipt, stdout, artifact


def _write(path: Path, raw: bytes) -> None:
    destination = path
    destination.parent.mkdir(parents=True, exist_ok=True)
    destination.write_bytes(raw)


def _run_row_copy(
    capture: Any,
    row_ref: Any,
    *,
    mutate: Callable[[dict[str, Any], dict[str, Any], dict[str, Any]], None],
    label: str,
    expected_guard: str,
    keep_expected_row_original: bool = False,
) -> None:
    """Rebind one copied row's local hashes, then exercise the real materializer."""

    values = _read_row_copy_inputs(capture, row_ref)
    expected, _old_receipt_raw, _old_stdout_raw, stderr_raw, receipt, stdout, artifact = values
    row = deepcopy(receipt["member"])
    mutate(artifact, row, stdout)

    artifact_raw = _encode(artifact)
    row["artifact_bytes"] = len(artifact_raw)
    row["artifact_sha256"] = hashlib.sha256(artifact_raw).hexdigest()
    row["terminal_artifact_bytes"] = len(artifact_raw)
    row["terminal_artifact_sha256"] = row["artifact_sha256"]
    stdout["artifact_bytes"] = len(artifact_raw)
    stdout["artifact_sha256"] = row["artifact_sha256"]
    stdout_raw = _encode(stdout)
    row["raw_stdout_bytes"] = len(stdout_raw)
    row["raw_stdout_sha256"] = hashlib.sha256(stdout_raw).hexdigest()
    row["raw_stderr_bytes"] = len(stderr_raw)
    row["raw_stderr_sha256"] = hashlib.sha256(stderr_raw).hexdigest()
    row["raw_output_bytes_observed"] = len(stdout_raw) + len(stderr_raw)
    row["run_raw_result"]["total_output_bytes_observed"] = len(stdout_raw) + len(stderr_raw)
    receipt["member"] = row
    receipt_raw = _encode(receipt)

    with tempfile.TemporaryDirectory(prefix="adamas-pin-row-falsifier-") as temporary:
        root = Path(temporary)
        run_dir = root / "run"
        binding = replace(capture._binding, run_dir=run_dir)
        _write(root / expected.receipt_path, receipt_raw)
        _write(root / expected.stdout_path, stdout_raw)
        _write(root / expected.stderr_path, stderr_raw)
        assert expected.artifact_path is not None
        _write(root / expected.artifact_path, artifact_raw)

        expected_row = dict(expected.row) if keep_expected_row_original else row
        copied_expected = replace(
            expected,
            artifact_bytes=len(artifact_raw),
            artifact_sha256=hashlib.sha256(artifact_raw).hexdigest(),
            receipt_sha256=hashlib.sha256(receipt_raw).hexdigest(),
            row=MappingProxyType(expected_row),
        )
        source = pin_capture._read_absolute_regular(
            binding.repo_root / row_ref.key.path,
            pin_capture.MAX_SOURCE_EACH,
            "Pin falsifier source",
        )
        _expect_rejection(
            lambda: pin_capture._materialize_expectation(
                binding,
                copied_expected,
                source,
                capture._schema,
                capture._effective,
                capture._issue_type,
            ),
            expected_guard,
            label,
        )


def check_pin_row_receipt_raw_and_artifact_crosslinks(capture: Any, row_ref: Any) -> int:
    """Reject repaired one-row receipt, raw terminal, and complete-tree mutations."""

    def receipt_member_mutation(_artifact: dict[str, Any], row: dict[str, Any], stdout: dict[str, Any]) -> None:
        row["logical_path"] = "src/adversarial/receipt_path.cr"
        stdout["source_path"] = row["logical_path"]

    _run_row_copy(
        capture,
        row_ref,
        mutate=receipt_member_mutation,
        label="rehashed one-row receipt disagrees with its authenticated index metadata",
        expected_guard="Pin row receipt bytes no longer match authenticated index metadata",
        keep_expected_row_original=True,
    )

    def raw_terminal_mutation(_artifact: dict[str, Any], _row: dict[str, Any], stdout: dict[str, Any]) -> None:
        stdout["source_path"] = "src/adversarial/raw_terminal_path.cr"

    _run_row_copy(
        capture,
        row_ref,
        mutate=raw_terminal_mutation,
        label="rehashed one-row stdout disagrees with its receipt terminal fields",
        expected_guard="Pin terminal stdout disagrees with its authenticated row receipt",
    )

    def absent_tree_mutation(artifact: dict[str, Any], _row: dict[str, Any], _stdout: dict[str, Any]) -> None:
        artifact["tree"] = None

    _run_row_copy(
        capture,
        row_ref,
        mutate=absent_tree_mutation,
        label="rehashed accepted/projected artifact has no complete tree",
        expected_guard="accepted/projected Pin artifact must contain a nonempty tree",
    )
    return 3
