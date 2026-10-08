"""Exercise caller-bound refusal paths on one authenticated candidate pair."""

from __future__ import annotations

from copy import deepcopy
from typing import Any, Callable

from tools.candidate.source_closure_ast_comparison.normalize import normalize_member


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
