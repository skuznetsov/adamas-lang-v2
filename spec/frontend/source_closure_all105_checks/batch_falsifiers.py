"""Falsifiers for all-105 row identity and batch phase transitions.

These controls consume row references produced by the authenticated production
loaders. They never synthesize capture truth or replace the graph comparator.
"""

from __future__ import annotations

from dataclasses import replace
from typing import Sequence

from tools.candidate.source_closure_ast_comparison.batch_rows import (
    AuthenticatedPairRef,
    BatchError,
    CandidateRowRef,
    PinRowRef,
    SourceKey,
    pair_source_rows,
)


class BatchFalsifierError(AssertionError):
    """An all-105 pairing or transition control failed to discriminate."""


def _must_reject(action, label: str) -> None:
    try:
        action()
    except BatchError:
        return
    raise BatchFalsifierError(f"production pairing accepted {label}")


def check_authenticated_pairing(
    candidate_rows: Sequence[CandidateRowRef],
    pin_rows: Sequence[PinRowRef],
    expected_pairs: Sequence[AuthenticatedPairRef],
) -> int:
    """Check join-by-source behavior and persisted ordinal validation.

    The caller must pass row refs returned by the production capture
    authenticators. Reordering enumerations is intentionally independent of
    the capture's immutable per-row order/ordinal fields.
    """

    candidates = tuple(candidate_rows)
    pins = tuple(pin_rows)
    expected = tuple(expected_pairs)
    if len(candidates) != 105 or len(pins) != 105 or len(expected) != 105:
        raise BatchFalsifierError("pairing controls require the authenticated 105-row roster")

    canonical = pair_source_rows(candidates, pins)
    reversed_enumeration = pair_source_rows(tuple(reversed(candidates)), tuple(reversed(pins)))
    if canonical != expected or reversed_enumeration != expected:
        raise BatchFalsifierError("row pairing depends on enumeration instead of source keys")

    duplicate_candidate = candidates[:-1] + (candidates[0],)
    _must_reject(
        lambda: pair_source_rows(duplicate_candidate, pins),
        "a 105-entry candidate roster with one duplicate and one missing source key",
    )

    duplicate_pin = pins[:-1] + (pins[0],)
    _must_reject(
        lambda: pair_source_rows(candidates, duplicate_pin),
        "a 105-entry Pin roster with one duplicate and one missing source key",
    )

    wrong_ordinal = replace(pins[0], ordinal=pins[0].ordinal + 1)
    _must_reject(
        lambda: pair_source_rows(candidates, (wrong_ordinal,) + pins[1:]),
        "a persisted Pin ordinal inconsistent with its source-matched candidate order",
    )

    # A changed byte digest or logical path must fail source-key bijection even
    # if the ordinal still happens to align.
    first = candidates[0]
    changed_key = SourceKey(first.key.path, first.key.source_bytes, "0" * 64)
    changed_candidate = replace(first, key=changed_key)
    _must_reject(
        lambda: pair_source_rows((changed_candidate,) + candidates[1:], pins),
        "a candidate source digest that differs from the authenticated Pin key",
    )

    return 5
