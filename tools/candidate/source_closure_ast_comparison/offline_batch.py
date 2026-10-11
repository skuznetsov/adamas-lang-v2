"""Run one bounded candidate/Pin source-closure comparison matrix.

Input authentication and file access belong to ``batch_inputs`` and
``pin_capture``. This module consumes authenticated references, materializes
one pair at a time, and retains only compact status/provenance rows.
"""

from __future__ import annotations

import importlib.util
import json
from pathlib import Path
import sys
from typing import Any, Callable

from .compare import Equal, Mismatch, ProjectionUnsupported, compare_graphs
from .normalize import normalize_member


_ROWS_MODULE_NAME = "_adamas_source_closure_batch_rows"
_ROWS_PACKAGE_NAME = "tools.candidate.source_closure_ast_comparison.batch_rows"
_MODULE_DIR = Path(__file__).resolve().parent
_ROWS_PATH = _MODULE_DIR / "batch_rows.py"


def _bind_rows_names(module: Any) -> Any:
    """Keep explicit-file and package imports on one module identity."""
    module_file = getattr(module, "__file__", None)
    if module_file is None or Path(module_file).resolve() != _ROWS_PATH:
        raise RuntimeError("batch_rows module identity points at an unexpected file")

    for name in (_ROWS_MODULE_NAME, _ROWS_PACKAGE_NAME):
        existing = sys.modules.get(name)
        if existing is not None and existing is not module:
            raise RuntimeError("batch_rows has two loaded module identities")
    sys.modules[_ROWS_MODULE_NAME] = module
    sys.modules[_ROWS_PACKAGE_NAME] = module

    package_name, _, child_name = _ROWS_PACKAGE_NAME.rpartition(".")
    package = sys.modules.get(package_name)
    if package is not None:
        child = getattr(package, child_name, None)
        if child is not None and child is not module:
            raise RuntimeError("batch_rows package attribute has a different module identity")
        setattr(package, child_name, module)
    return module


def _load_rows_module() -> Any:
    """Reuse either established name, but never allow a split class identity."""
    package_module = sys.modules.get(_ROWS_PACKAGE_NAME)
    fixed_module = sys.modules.get(_ROWS_MODULE_NAME)
    if package_module is not None and fixed_module is not None and package_module is not fixed_module:
        raise RuntimeError("batch_rows has two loaded module identities")
    existing = package_module if package_module is not None else fixed_module
    if existing is not None:
        return _bind_rows_names(existing)

    spec = importlib.util.spec_from_file_location(_ROWS_MODULE_NAME, _ROWS_PATH)
    if spec is None or spec.loader is None:
        raise RuntimeError("could not load the fixed batch_rows module")
    module = importlib.util.module_from_spec(spec)
    sys.modules[_ROWS_MODULE_NAME] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(_ROWS_MODULE_NAME, None)
        raise
    return _bind_rows_names(module)


_rows = _load_rows_module()


def _normalization_issue(value: Any) -> Any:
    if value is None:
        return None
    code = getattr(value, "code", None)
    path = getattr(value, "path", None)
    reason = getattr(value, "reason", None)
    if type(code) is not str or type(path) is not str or type(reason) is not str:
        raise _rows.BatchError("normalizer returned a malformed typed issue")
    details = getattr(value, "details", None)
    details_json = None
    if details is not None:
        try:
            details_json = json.dumps(
                details,
                ensure_ascii=True,
                allow_nan=False,
                sort_keys=True,
                separators=(",", ":"),
            )
        except (TypeError, ValueError) as exc:
            raise _rows.BatchError("normalizer issue details are not JSON values") from exc
    return _rows.CapturedIssue(code, path, reason, details_json)


def _authenticated_materialized_pair(
    pair: Any,
    materialized: Any,
) -> tuple[bytes, dict[str, Any] | None]:
    if type(materialized) is not _rows.MaterializedPair or materialized.pair != pair:
        raise _rows.BatchError("pair materializer returned the wrong authenticated row")
    source_bytes = materialized.source_bytes
    candidate_bytes = materialized.candidate_artifact_bytes
    if type(source_bytes) is not bytes or len(source_bytes) != pair.key.source_bytes:
        raise _rows.BatchError("materialized source bytes disagree with the authenticated key")
    import hashlib

    if hashlib.sha256(source_bytes).hexdigest() != pair.key.source_sha256:
        raise _rows.BatchError("materialized source digest disagrees with the authenticated key")
    if type(candidate_bytes) is not bytes or len(candidate_bytes) != pair.candidate.artifact_bytes:
        raise _rows.BatchError("materialized candidate artifact size changed")
    if hashlib.sha256(candidate_bytes).hexdigest() != pair.candidate.artifact_sha256:
        raise _rows.BatchError("materialized candidate artifact digest changed")
    if materialized.candidate_expected_member != pair.candidate.expected_member:
        raise _rows.BatchError("normalizer member binding differs from the authenticated candidate row")
    for value, field in (
        (materialized.candidate_capture, "candidate capture"),
        (materialized.candidate_schema, "candidate schema"),
        (materialized.pin_schema, "Pin schema"),
    ):
        if type(value) is not dict:
            raise _rows.BatchError(f"materialized {field} must be a validated object")
    _rows.validate_materialized_candidate_identity(
        materialized.candidate_schema_id,
        materialized.candidate_schema,
        materialized.candidate_capture,
    )
    _rows.validate_materialized_candidate_authority(
        materialized.candidate_schema_id,
        materialized.candidate_capture,
        materialized.candidate_schema,
        materialized.candidate_route,
        materialized.candidate_schema_sha256,
        materialized.candidate_schema_bytes,
    )
    pin_tree = materialized.pin_tree
    if pair.pin.tree_available:
        if type(pin_tree) is not dict:
            raise _rows.BatchError("authenticated available Pin row has no materialized tree")
        objects = pin_tree.get("objects")
        if type(objects) is not list or not objects:
            raise _rows.BatchError("materialized Pin graph is empty or malformed")
    elif pin_tree is not None:
        raise _rows.BatchError("unavailable Pin row cannot provide a tree")
    return candidate_bytes, pin_tree


def _process_pair(
    inputs: Any,
    pair: Any,
    normalize: Callable[..., Any],
    compare: Callable[[Any, Any], Any],
) -> Any:
    """Materialize and dispose one pair inside this frame."""
    materialized = inputs.materialize_pair(pair)
    candidate_artifact_bytes, pin_tree = _authenticated_materialized_pair(pair, materialized)

    candidate_ready = (
        pair.candidate.parse_status == "Complete"
        and pair.candidate.projection_status == "Complete"
    )
    normalization_status = "NotAttempted"
    normalization_issue = None
    comparison_status = "NotAttempted"
    comparison_path = None
    comparison_reason = None
    comparison_object_pairs = None
    pin_object_count = len(pin_tree["objects"]) if pin_tree is not None else None
    provenance = _rows.not_generated_provenance()

    if candidate_ready:
        result = normalize(
            candidate_artifact_bytes,
            expected_artifact_sha256=pair.candidate.artifact_sha256,
            expected_member=materialized.candidate_expected_member,
            capture=materialized.candidate_capture,
            candidate_schema=materialized.candidate_schema,
            source_bytes=materialized.source_bytes,
            pin_schema=materialized.pin_schema,
            candidate_schema_id=materialized.candidate_schema_id,
            named_call_arguments_schema=materialized.named_call_arguments_schema,
            candidate_route=materialized.candidate_route,
            candidate_schema_sha256=materialized.candidate_schema_sha256,
            candidate_schema_bytes=materialized.candidate_schema_bytes,
        )
        for field, expected in (
            ("candidate_parse_status", pair.candidate.parse_status),
            ("candidate_projection_status", pair.candidate.projection_status),
        ):
            if getattr(result, field, None) != expected:
                raise _rows.BatchError(f"normalizer {field} differs from the authenticated row")
        if getattr(result, "candidate_parse_issue", None) is not None:
            raise _rows.BatchError("complete authenticated parse acquired a normalizer parse issue")
        if getattr(result, "candidate_projection_issue", None) is not None:
            raise _rows.BatchError("complete authenticated projection acquired a normalizer issue")

        normalization_status = getattr(result, "normalization_status", None)
        if type(normalization_status) is not str or normalization_status not in {
            "Complete", "Unsupported", "Rejected"
        }:
            raise _rows.BatchError("normalizer returned an invalid status for a complete candidate")
        normalization_issue = _normalization_issue(getattr(result, "issue", None))
        tree = getattr(result, "tree", None)
        if normalization_status == "Complete":
            if type(tree) is not dict:
                raise _rows.BatchError("Complete normalization did not provide a complete tree")
            if normalization_issue is not None:
                raise _rows.BatchError("Complete normalization also returned an issue")
        elif tree is not None:
            raise _rows.BatchError("non-Complete normalization exposed a partial tree")
        provenance = _rows.summarize_provenance(
            getattr(result, "provenance", None),
            expected_artifact_sha256=pair.candidate.artifact_sha256,
            expected_source_sha256=pair.key.source_sha256,
        )
        if normalization_status == "Complete" and provenance.state != "Generated":
            raise _rows.BatchError("Complete normalization lacks digest-bound provenance")

        if normalization_status == "Complete" and pin_tree is not None:
            comparison = compare(tree, pin_tree)
            if type(comparison) is Equal:
                comparison_status = "Equal"
                comparison_object_pairs = comparison.object_pairs
                if type(comparison_object_pairs) is not int or comparison_object_pairs != pin_object_count:
                    raise _rows.BatchError("comparator Equal did not pair the complete Pin graph")
            elif type(comparison) is Mismatch:
                comparison_status = "Mismatch"
                comparison_path = comparison.path
                comparison_reason = comparison.reason
            elif type(comparison) is ProjectionUnsupported:
                comparison_status = "ProjectionUnsupported"
                comparison_path = comparison.path
                comparison_reason = comparison.reason
            else:
                raise _rows.BatchError("comparator returned an unknown result type")

    return _rows.BatchRow(
        key=pair.key,
        candidate_order=pair.candidate.order,
        candidate_capture_status=pair.candidate.capture_status,
        candidate_parse_status=pair.candidate.parse_status,
        candidate_parse_issue=pair.candidate.parse_issue,
        candidate_projection_status=pair.candidate.projection_status,
        candidate_projection_issue=pair.candidate.projection_issue,
        candidate_artifact_name=pair.candidate.artifact_name,
        candidate_artifact_bytes=pair.candidate.artifact_bytes,
        candidate_artifact_sha256=pair.candidate.artifact_sha256,
        pin_ordinal=pair.pin.ordinal,
        pin_status=pair.pin.status,
        pin_artifact_status=pair.pin.artifact_status,
        pin_parse_status=pair.pin.parse_status,
        pin_parse_issue=pair.pin.parse_issue,
        pin_projection_status=pair.pin.projection_status,
        pin_projection_issue=pair.pin.projection_issue,
        pin_artifact_bytes=pair.pin.artifact_bytes,
        pin_artifact_sha256=pair.pin.artifact_sha256,
        pin_receipt_sha256=pair.pin.receipt_sha256,
        pin_tree_available=pair.pin.tree_available,
        pin_unavailable_issue=pair.pin.unavailable_issue,
        normalization_status=normalization_status,
        normalization_issue=normalization_issue,
        comparison_status=comparison_status,
        comparison_path=comparison_path,
        comparison_reason=comparison_reason,
        comparison_object_pairs=comparison_object_pairs,
        pin_object_count=pin_object_count,
        provenance=provenance,
    )


def _run_batch_with(
    inputs: Any,
    normalize: Callable[..., Any],
    compare: Callable[[Any, Any], Any],
) -> Any:
    """Dependency-injected seam used by offline no-tree falsifiers."""
    if type(inputs) is not _rows.BatchInputs:
        raise _rows.BatchError("offline batch requires authenticated BatchInputs")
    if not callable(normalize) or not callable(compare):
        raise _rows.BatchError("normalizer and comparator dependencies must be callable")
    rows = tuple(_process_pair(inputs, pair, normalize, compare) for pair in inputs.pairs)
    result = _rows.BatchResult(rows)
    _rows.encode_result(result)
    return result


def run_batch(inputs: Any) -> Any:
    """Normalize and compare the authenticated 105-row capture pair set."""
    return _run_batch_with(inputs, normalize_member, compare_graphs)


__all__ = ["run_batch"]
