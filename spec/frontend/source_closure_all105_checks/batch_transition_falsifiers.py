"""Falsify illegal normalization/comparison transitions in the real batch driver."""

from __future__ import annotations

from dataclasses import replace
from typing import Any
import weakref

from tools.candidate.source_closure_ast_comparison import normalize as normalization
from tools.candidate.source_closure_ast_comparison.offline_batch import _run_batch_with
from tools.candidate.source_closure_ast_comparison.batch_rows import BatchError, BatchInputs, CapturedIssue


class BatchTransitionFalsifierError(AssertionError):
    """The production batch state machine accepted an illegal transition."""


def _candidate_ready_count(inputs: Any) -> int:
    return sum(
        pair.candidate.parse_status == "Complete"
        and pair.candidate.projection_status == "Complete"
        for pair in inputs.pairs
    )


def check_forged_complete_without_tree(inputs: Any) -> int:
    """A forged Complete result with no tree must fail before comparator entry."""

    ready_count = _candidate_ready_count(inputs)
    if ready_count == 0:
        raise BatchTransitionFalsifierError("authenticated inputs have no Complete candidate row for the missing-tree control")
    compared: list[tuple[Any, Any]] = []

    def forged_normalizer(*args: Any, **kwargs: Any) -> Any:
        return normalization.NormalizationResult(
            candidate_parse_status="Complete",
            candidate_parse_issue=None,
            candidate_projection_status="Complete",
            candidate_projection_issue=None,
            normalization_status="Complete",
            tree=None,
            issue=None,
            provenance=normalization.NormalizationProvenance(None, None, 0, (), (), (), ()),
        )

    def comparator(left: Any, right: Any) -> Any:
        compared.append((left, right))
        raise BatchTransitionFalsifierError("comparator was called for a missing candidate tree")

    try:
        _run_batch_with(inputs, forged_normalizer, comparator)
    except BatchTransitionFalsifierError:
        raise
    except BatchError as exc:
        if "Complete normalization did not provide a complete tree" not in str(exc):
            raise BatchTransitionFalsifierError(f"missing-tree refusal occurred at the wrong guard: {exc}") from exc
    else:
        raise BatchTransitionFalsifierError("Complete with tree=None reached a published matrix")
    if compared:
        raise BatchTransitionFalsifierError("comparator ran before the missing-tree rejection")
    return 1


def check_truthful_unsupported_is_not_equal(inputs: Any) -> int:
    """Exercise Unsupported, skipped, and Pin-unavailable driver transitions.

    This is a driver transition seam: one authenticated Pin reference is
    replaced with a structurally valid unavailable reference, and its
    materialized tree is withheld. It does not claim capture authentication for
    the injected unavailable state.
    """

    ready_count = _candidate_ready_count(inputs)
    if ready_count == 0:
        raise BatchTransitionFalsifierError("authenticated inputs have no Complete candidate row for the transition control")
    compared: list[tuple[Any, Any]] = []
    materialized_pin_counts: dict[Any, int | None] = {}
    candidate_skipped_with_pin = next(
        (
            pair for pair in inputs.pairs
            if not (
                pair.candidate.parse_status == "Complete"
                and pair.candidate.projection_status == "Complete"
            ) and pair.pin.tree_available
        ),
        None,
    )
    candidate_ready_with_pin = next(
        (
            pair for pair in inputs.pairs
            if pair.candidate.parse_status == "Complete"
            and pair.candidate.projection_status == "Complete"
            and pair.pin.tree_available
        ),
        None,
    )
    if candidate_skipped_with_pin is None:
        raise BatchTransitionFalsifierError("authenticated inputs lack a skipped candidate paired with an available Pin tree")
    if candidate_ready_with_pin is None:
        raise BatchTransitionFalsifierError("authenticated inputs lack a ready candidate paired with an available Pin tree")

    original_pairs = {pair.key: pair for pair in inputs.pairs}
    unavailable_key = candidate_ready_with_pin.key
    previous_materialized: weakref.ReferenceType[Any] | None = None
    materialized_count = 0
    unavailable_reason = CapturedIssue(
        "InjectedPinUnavailable", "$pin", "driver transition falsifier withholds one authenticated Pin graph"
    )
    unavailable_pin = replace(
        candidate_ready_with_pin.pin,
        status="not_attempted",
        artifact_status="not_written",
        parse_status="not_attempted",
        parse_issue=CapturedIssue("PinNotAttempted", "$pin.parse", "test-only unavailable Pin parse"),
        projection_status="not_attempted",
        projection_issue=None,
        artifact_bytes=None,
        artifact_sha256=None,
        receipt_sha256=None,
        tree_available=False,
        unavailable_issue=unavailable_reason,
    )
    transitioned_pairs = tuple(
        replace(pair, pin=unavailable_pin) if pair.key == unavailable_key else pair
        for pair in inputs.pairs
    )

    def materialize(pair: Any) -> Any:
        nonlocal previous_materialized, materialized_count
        if previous_materialized is not None and previous_materialized() is not None:
            raise BatchTransitionFalsifierError(
                "previous MaterializedPair remained live before the next all105 row materialization"
            )
        original_pair = original_pairs[pair.key]
        current = inputs.materialize_pair(original_pair)
        if pair != original_pair:
            current = replace(current, pair=pair, pin_tree=None)
        tree = current.pin_tree
        materialized_pin_counts[pair.key] = len(tree["objects"]) if tree is not None else None
        previous_materialized = weakref.ref(current)
        materialized_count += 1
        return current

    counted_inputs = BatchInputs(transitioned_pairs, materialize)
    normalizer_calls: list[str] = []

    def unsupported_normalizer(*args: Any, **kwargs: Any) -> Any:
        normalizer_calls.append("called")
        return normalization.NormalizationResult(
            candidate_parse_status="Complete",
            candidate_parse_issue=None,
            candidate_projection_status="Complete",
            candidate_projection_issue=None,
            normalization_status="Unsupported",
            tree=None,
            issue=normalization.NormalizationIssue(
                "AdversarialUnsupported", "tree.nodes[a0:0].kind", "test-only unsupported frontier"
            ),
            provenance=normalization.NormalizationProvenance(None, None, 0, (), (), (), ()),
        )

    def comparator(left: Any, right: Any) -> Any:
        compared.append((left, right))
        raise BatchTransitionFalsifierError("comparator was called for an Unsupported normalization")

    result = _run_batch_with(counted_inputs, unsupported_normalizer, comparator)
    ready = [
        row for row in result.rows
        if row.candidate_parse_status == "Complete" and row.candidate_projection_status == "Complete"
    ]
    if len(ready) != ready_count or len(normalizer_calls) != ready_count or any(
        row.normalization_status != "Unsupported" for row in ready
    ):
        raise BatchTransitionFalsifierError("batch did not preserve every injected Unsupported result")
    if any(row.comparison_status != "NotAttempted" for row in ready):
        raise BatchTransitionFalsifierError("Unsupported normalization was given a comparison outcome")
    if result.summary["comparison_equal"] != 0 or len(compared) != 0:
        raise BatchTransitionFalsifierError("Unsupported normalization was silently reported Equal")
    if len(materialized_pin_counts) != 105:
        raise BatchTransitionFalsifierError("Pin-count control did not materialize the full authenticated roster")
    if materialized_count != 105 or (previous_materialized is not None and previous_materialized() is not None):
        raise BatchTransitionFalsifierError("driver did not release each materialized pair before advancing")
    by_key = {row.key: row for row in result.rows}
    for key, expected_count in materialized_pin_counts.items():
        row = by_key[key]
        if row.pin_object_count != expected_count:
            raise BatchTransitionFalsifierError(
                f"Pin object count was lost for {row.key.path}: {row.pin_object_count!r} != {expected_count!r}"
            )
    skipped = by_key[candidate_skipped_with_pin.key]
    if skipped.normalization_status != "NotAttempted" or skipped.comparison_status != "NotAttempted":
        raise BatchTransitionFalsifierError("non-Complete candidate row did not preserve its skipped phases")
    ready_with_pin = by_key[candidate_ready_with_pin.key]
    if (
        ready_with_pin.normalization_status != "Unsupported"
        or ready_with_pin.comparison_status != "NotAttempted"
        or ready_with_pin.pin_tree_available
        or ready_with_pin.pin_object_count is not None
        or ready_with_pin.pin_unavailable_issue != unavailable_reason
    ):
        raise BatchTransitionFalsifierError("Complete candidate with unavailable Pin did not normalize independently")
    return 1
