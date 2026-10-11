"""Immutable, bounded result types for the all-105 source-closure matrix.

This module owns only row identity, phase-status invariants, and canonical
matrix encoding. It deliberately has no filesystem, capture, parser, or
comparison dependencies so the input authenticator can depend on these types
without forming an import cycle.
"""

from __future__ import annotations

from dataclasses import asdict, dataclass, fields, is_dataclass
import hashlib
import json
import re
from typing import Any, Callable, Literal


EXPECTED_MEMBER_COUNT = 105
MAX_MATRIX_BYTES = 1 << 20
_SHA256 = re.compile(r"[0-9a-f]{64}\Z")
CANDIDATE_SCHEMA_ID_V4 = "adamas-v2-candidate-syntax-graph/v4"
CANDIDATE_SCHEMA_ID_V5 = "adamas-v2-candidate-syntax-graph/v5"
NAMED_CALL_ARGUMENTS_SCHEMA = "named-call-arguments-v1"

CandidateCaptureStatus = Literal["Published", "BudgetExceeded", "WriteRejected", "NotAttempted"]
CandidateParseStatus = Literal["Complete", "Unsupported", "Rejected", "BudgetExceeded"]
CandidateProjectionStatus = Literal[
    "NotAttempted", "Complete", "Unsupported", "Rejected", "BudgetExceeded"
]
NormalizationStatus = Literal["Complete", "Unsupported", "NotAttempted", "Rejected"]
ComparisonStatus = Literal["Equal", "Mismatch", "ProjectionUnsupported", "NotAttempted"]


class BatchError(ValueError):
    """A matrix invariant or phase transition was invalid."""


def validate_materialized_candidate_identity(
    candidate_schema_id: Any,
    candidate_schema: Any,
    candidate_capture: Any,
) -> None:
    """Recheck mutable candidate map/capture identity against the selected route."""
    if type(candidate_schema_id) is not str or candidate_schema_id not in {
        CANDIDATE_SCHEMA_ID_V4, CANDIDATE_SCHEMA_ID_V5,
    }:
        raise BatchError("materialized pair has an unknown caller-selected candidate schema")
    version = 4 if candidate_schema_id == CANDIDATE_SCHEMA_ID_V4 else 5
    if (
        type(candidate_schema) is not dict
        or type(candidate_schema.get("schema_id")) is not str
        or candidate_schema.get("schema_id") != candidate_schema_id
        or type(candidate_schema.get("version")) is not int
        or candidate_schema.get("version") != version
    ):
        raise BatchError("materialized candidate schema differs from its caller-selected identity")
    if type(candidate_capture) is not dict:
        raise BatchError("materialized candidate capture must be an object")
    if candidate_schema_id == CANDIDATE_SCHEMA_ID_V5:
        if (
            type(candidate_capture.get("candidate_schema_id")) is not str
            or candidate_capture.get("candidate_schema_id") != candidate_schema_id
            or type(candidate_capture.get("candidate_schema_version")) is not int
            or candidate_capture.get("candidate_schema_version") != version
        ):
            raise BatchError("materialized candidate capture differs from its caller-selected identity")
    elif "candidate_schema_id" in candidate_capture or "candidate_schema_version" in candidate_capture:
        raise BatchError("v4 materialized capture cannot carry v5 identity fields")


def validate_materialized_candidate_authority(
    candidate_schema_id: Any,
    candidate_capture: Any,
    candidate_schema: Any,
    candidate_route: Any,
    candidate_schema_sha256: Any,
    candidate_schema_bytes: Any,
) -> None:
    supplied = (
        candidate_route is not None,
        candidate_schema_sha256 is not None,
        candidate_schema_bytes is not None,
    )
    if any(supplied) and not all(supplied):
        raise BatchError("materialized candidate route authority must be complete or absent")
    if candidate_schema_id == CANDIDATE_SCHEMA_ID_V5 and not all(supplied):
        raise BatchError("v5 materialized pair requires its resolved route and verified raw schema map")
    if not all(supplied):
        return
    expected_route = (
        CANDIDATE_SCHEMA_ID_V4,
        4,
        "tools/candidate/source_closure_candidate_schema_v4.json",
        CANDIDATE_SCHEMA_ID_V4,
        "adamas-v2-verified-source-closure-view/v1",
        "adamas-v2-candidate-syntax-run/v1",
    ) if candidate_schema_id == CANDIDATE_SCHEMA_ID_V4 else (
        CANDIDATE_SCHEMA_ID_V5,
        5,
        "tools/candidate/source_closure_candidate_schema_v5.json",
        CANDIDATE_SCHEMA_ID_V5,
        "adamas-v2-verified-source-closure-view/v2",
        "adamas-v2-candidate-syntax-run/v2",
    )
    try:
        observed_route = tuple(getattr(candidate_route, name) for name in (
            "schema_id", "version", "map_path", "wire_schema", "view_schema", "run_schema",
        ))
    except (AttributeError, TypeError) as exc:
        raise BatchError("materialized candidate route authority is incomplete") from exc
    if len(observed_route) != len(expected_route) or any(
        type(observed) is not type(expected) or observed != expected
        for observed, expected in zip(observed_route, expected_route, strict=True)
    ):
        raise BatchError("materialized candidate route differs from its fixed schema tuple")
    if (
        type(candidate_schema_sha256) is not str
        or _SHA256.fullmatch(candidate_schema_sha256) is None
        or candidate_schema_sha256 != candidate_capture.get("schema_sha256")
        or type(candidate_schema_bytes) is not bytes
        or len(candidate_schema_bytes) > 256 * 1024
        or hashlib.sha256(candidate_schema_bytes).hexdigest() != candidate_schema_sha256
    ):
        raise BatchError("materialized candidate schema bytes differ from their verified digest")
    try:
        def object_pairs(items: list[tuple[str, Any]]) -> dict[str, Any]:
            result: dict[str, Any] = {}
            for key, value in items:
                if key in result:
                    raise ValueError("candidate schema bytes contain a duplicate object key")
                result[key] = value
            return result

        def reject_constant(value: str) -> None:
            raise ValueError(f"candidate schema bytes contain unsupported constant {value}")

        parsed_schema = json.loads(
            candidate_schema_bytes.decode("utf-8", "strict"),
            object_pairs_hook=object_pairs,
            parse_constant=reject_constant,
            parse_float=lambda _value: (_ for _ in ()).throw(
                ValueError("candidate schema bytes cannot contain floating-point values")
            ),
        )
    except (UnicodeDecodeError, json.JSONDecodeError, ValueError, RecursionError) as exc:
        raise BatchError("materialized candidate schema bytes are not a bounded strict JSON map") from exc
    if not _typed_json_equal(parsed_schema, candidate_schema):
        raise BatchError("materialized candidate schema object differs from its verified raw bytes")


def _typed_json_equal(left: Any, right: Any) -> bool:
    """Compare JSON values with exact scalar types and reject cyclic carriers."""
    pending = [(left, right)]
    seen: set[tuple[int, int]] = set()
    while pending:
        actual, expected = pending.pop()
        if type(actual) is not type(expected):
            return False
        if type(actual) is dict:
            pair = (id(actual), id(expected))
            if pair in seen:
                return False
            seen.add(pair)
            if set(actual) != set(expected):
                return False
            pending.extend((actual[key], expected[key]) for key in actual)
        elif type(actual) is list:
            pair = (id(actual), id(expected))
            if pair in seen:
                return False
            seen.add(pair)
            if len(actual) != len(expected):
                return False
            pending.extend(zip(actual, expected, strict=True))
        elif actual != expected:
            return False
    return True


def _is_int(value: Any) -> bool:
    return type(value) is int


def _require_text(value: Any, field: str, *, allow_empty: bool = False) -> str:
    if type(value) is not str or (not allow_empty and not value):
        raise BatchError(f"{field} must be {'text' if allow_empty else 'nonempty text'}")
    return value


def _safe_path(value: Any, field: str) -> str:
    value = _require_text(value, field)
    if value.startswith("/") or "\\" in value or "\x00" in value:
        raise BatchError(f"{field} is not a canonical repository-relative path")
    try:
        value.encode("utf-8", "strict")
    except UnicodeEncodeError as exc:
        raise BatchError(f"{field} is not valid UTF-8 text") from exc
    pieces = value.split("/")
    if any(piece in {"", ".", ".."} for piece in pieces):
        raise BatchError(f"{field} is not a canonical repository-relative path")
    return value


def _optional_issue(value: Any, field: str) -> None:
    if value is not None and type(value) is not CapturedIssue:
        raise BatchError(f"{field} must be a CapturedIssue or null")


@dataclass(frozen=True, slots=True, order=True)
class SourceKey:
    """The only authority for pairing candidate and Pin rows."""

    path: str
    source_bytes: int
    source_sha256: str

    def __post_init__(self) -> None:
        _safe_path(self.path, "source path")
        if not _is_int(self.source_bytes) or self.source_bytes < 0:
            raise BatchError("source byte count must be a nonnegative integer, not bool")
        if type(self.source_sha256) is not str or _SHA256.fullmatch(self.source_sha256) is None:
            raise BatchError("source SHA-256 must be lowercase hexadecimal")


@dataclass(frozen=True, slots=True)
class CapturedIssue:
    """A compact typed diagnostic copied from an authenticated row."""

    code: str
    path: str
    message: str
    details_json: str | None = None

    def __post_init__(self) -> None:
        _require_text(self.code, "issue code")
        _require_text(self.path, "issue path", allow_empty=True)
        _require_text(self.message, "issue message", allow_empty=True)
        if self.details_json is not None:
            if type(self.details_json) is not str:
                raise BatchError("issue details must be canonical JSON text or null")
            try:
                parsed = json.loads(self.details_json)
            except (json.JSONDecodeError, UnicodeError) as exc:
                raise BatchError("issue details are not JSON") from exc
            if _canonical_json(parsed) != self.details_json:
                raise BatchError("issue details are not canonical JSON")


@dataclass(frozen=True, slots=True)
class CandidateRowRef:
    key: SourceKey
    order: int
    capture_status: str
    parse_status: str
    parse_issue: CapturedIssue | None
    projection_status: str
    projection_issue: CapturedIssue | None
    artifact_name: str
    artifact_bytes: int
    artifact_sha256: str

    def __post_init__(self) -> None:
        if type(self.key) is not SourceKey:
            raise BatchError("candidate row has no SourceKey")
        if not _is_int(self.order) or not 0 <= self.order < EXPECTED_MEMBER_COUNT:
            raise BatchError("candidate order is outside the authenticated 105-row range")
        for field in ("capture_status", "parse_status", "projection_status"):
            if type(getattr(self, field)) is not str:
                raise BatchError(f"candidate {field} must be text")
        _optional_issue(self.parse_issue, "candidate parse issue")
        _optional_issue(self.projection_issue, "candidate projection issue")
        if self.capture_status != "Published":
            raise BatchError("all-105 candidate input must come from a complete published run")
        if self.parse_status not in {"Complete", "Unsupported", "Rejected", "BudgetExceeded"}:
            raise BatchError("candidate row has an unknown parse status")
        if self.projection_status not in {
            "NotAttempted", "Complete", "Unsupported", "Rejected", "BudgetExceeded"
        }:
            raise BatchError("candidate row has an unknown projection status")
        if self.parse_status == "Complete":
            if self.parse_issue is not None or self.projection_status == "NotAttempted":
                raise BatchError("complete candidate parse has inconsistent projection metadata")
        elif self.parse_issue is None or self.projection_status != "NotAttempted" or self.projection_issue is not None:
            raise BatchError("incomplete candidate parse must preserve its issue and skip projection")
        if self.projection_status == "Complete" and self.projection_issue is not None:
            raise BatchError("complete candidate projection cannot carry an issue")
        if self.projection_status not in {"Complete", "NotAttempted"} and self.projection_issue is None:
            raise BatchError("incomplete candidate projection must preserve its issue")
        _safe_path(self.artifact_name, "candidate artifact name")
        if not _is_int(self.artifact_bytes) or self.artifact_bytes < 0:
            raise BatchError("candidate artifact byte count must be a nonnegative integer")
        if type(self.artifact_sha256) is not str or _SHA256.fullmatch(self.artifact_sha256) is None:
            raise BatchError("candidate artifact SHA-256 must be lowercase hexadecimal")

    @property
    def expected_member(self) -> dict[str, Any]:
        """Return the captured member binding required by normalize_member."""
        return {
            "order": self.order,
            "path": self.key.path,
            "bytes": self.key.source_bytes,
            "sha256": self.key.source_sha256,
        }


@dataclass(frozen=True, slots=True)
class PinRowRef:
    key: SourceKey
    ordinal: int
    status: str
    artifact_status: str
    parse_status: str
    parse_issue: CapturedIssue | None
    projection_status: str
    projection_issue: CapturedIssue | None
    artifact_bytes: int | None
    artifact_sha256: str | None
    receipt_sha256: str | None
    tree_available: bool
    unavailable_issue: CapturedIssue | None

    def __post_init__(self) -> None:
        if type(self.key) is not SourceKey:
            raise BatchError("Pin row has no SourceKey")
        if not _is_int(self.ordinal) or not 1 <= self.ordinal <= EXPECTED_MEMBER_COUNT:
            raise BatchError("Pin ordinal is outside the authenticated 105-row range")
        for field in ("status", "artifact_status", "parse_status", "projection_status"):
            _require_text(getattr(self, field), f"Pin {field}")
        for field in ("parse_issue", "projection_issue", "unavailable_issue"):
            _optional_issue(getattr(self, field), f"Pin {field}")
        if self.status not in {"captured", "not_attempted"}:
            raise BatchError("Pin row has an unknown terminal status")
        if self.parse_status not in {"accepted", "rejected", "not_attempted"}:
            raise BatchError("Pin row has an unknown parse status")
        if self.projection_status not in {"projected", "unsupported", "resource_limit", "not_attempted"}:
            raise BatchError("Pin row has an unknown projection status")
        if self.artifact_status not in {
            "written", "not_written", "limit_exceeded_not_written", "write_failed_not_admitted"
        }:
            raise BatchError("Pin row has an unknown artifact status")
        if self.parse_status == "accepted" and self.parse_issue is not None:
            raise BatchError("accepted Pin parse cannot carry a parse issue")
        if self.parse_status != "accepted" and self.parse_issue is None:
            raise BatchError("non-accepted Pin parse must retain its typed issue")
        if self.parse_status != "accepted" and self.projection_status != "not_attempted":
            raise BatchError("Pin projection cannot run after an unaccepted parse")
        if self.projection_status == "projected" and self.projection_issue is not None:
            raise BatchError("projected Pin row cannot carry a projection issue")
        if self.projection_status in {"unsupported", "resource_limit"} and self.projection_issue is None:
            raise BatchError("failed Pin projection must retain its typed issue")
        if self.projection_status == "not_attempted" and self.parse_status == "accepted" and self.projection_issue is not None:
            # A separate unavailable issue may explain a skipped projection,
            # but a projection issue may only describe an attempted projection.
            raise BatchError("unattempted Pin projection cannot carry a projection issue")
        if type(self.tree_available) is not bool:
            raise BatchError("Pin tree availability must be a bool")
        expected_tree = (
            self.status == "captured"
            and self.artifact_status == "written"
            and self.parse_status == "accepted"
            and self.projection_status == "projected"
        )
        if self.tree_available != expected_tree:
            raise BatchError("Pin tree availability disagrees with authenticated statuses")
        if self.tree_available:
            if self.artifact_bytes is None or not _is_int(self.artifact_bytes) or self.artifact_bytes < 0:
                raise BatchError("available Pin tree requires an artifact byte count")
            if type(self.artifact_sha256) is not str or _SHA256.fullmatch(self.artifact_sha256) is None:
                raise BatchError("available Pin tree requires an artifact SHA-256")
            if type(self.receipt_sha256) is not str or _SHA256.fullmatch(self.receipt_sha256) is None:
                raise BatchError("available Pin tree requires a row-receipt SHA-256")
            if self.unavailable_issue is not None:
                raise BatchError("available Pin tree cannot carry an unavailable issue")
        else:
            if self.unavailable_issue is None:
                raise BatchError("unavailable Pin tree must preserve its independent reason")
            if self.artifact_bytes is not None and (not _is_int(self.artifact_bytes) or self.artifact_bytes < 0):
                raise BatchError("Pin artifact byte count must be a nonnegative integer or null")
            for value, field in ((self.artifact_sha256, "artifact"), (self.receipt_sha256, "receipt")):
                if value is not None and (type(value) is not str or _SHA256.fullmatch(value) is None):
                    raise BatchError(f"Pin {field} SHA-256 must be lowercase hexadecimal or null")


@dataclass(frozen=True, slots=True)
class AuthenticatedPairRef:
    key: SourceKey
    candidate: CandidateRowRef
    pin: PinRowRef

    def __post_init__(self) -> None:
        if type(self.key) is not SourceKey or type(self.candidate) is not CandidateRowRef or type(self.pin) is not PinRowRef:
            raise BatchError("paired rows do not use authenticated row types")
        if self.key != self.candidate.key or self.key != self.pin.key:
            raise BatchError("paired candidate and Pin rows do not share the exact source key")
        if self.pin.ordinal != self.candidate.order + 1:
            raise BatchError("Pin ordinal does not match candidate order as a capture-consistency check")


@dataclass(frozen=True, slots=True, weakref_slot=True)
class MaterializedPair:
    pair: AuthenticatedPairRef
    source_bytes: bytes
    candidate_artifact_bytes: bytes
    candidate_capture: dict[str, Any]
    candidate_expected_member: dict[str, Any]
    candidate_schema: dict[str, Any]
    pin_schema: dict[str, Any]
    pin_tree: dict[str, Any] | None
    candidate_schema_id: str = CANDIDATE_SCHEMA_ID_V4
    candidate_route: Any = None
    candidate_schema_sha256: str | None = None
    candidate_schema_bytes: bytes | None = None
    named_call_arguments_schema: str | None = None

    def __post_init__(self) -> None:
        validate_materialized_candidate_identity(
            self.candidate_schema_id,
            self.candidate_schema,
            self.candidate_capture,
        )
        validate_materialized_candidate_authority(
            self.candidate_schema_id,
            self.candidate_capture,
            self.candidate_schema,
            self.candidate_route,
            self.candidate_schema_sha256,
            self.candidate_schema_bytes,
        )


PairMaterializer = Callable[[AuthenticatedPairRef], MaterializedPair]


@dataclass(frozen=True, slots=True)
class BatchInputs:
    """Authenticated row metadata plus a one-pair-at-a-time byte accessor."""

    pairs: tuple[AuthenticatedPairRef, ...]
    materialize_pair: PairMaterializer

    def __post_init__(self) -> None:
        if type(self.pairs) is not tuple or len(self.pairs) != EXPECTED_MEMBER_COUNT:
            raise BatchError("batch inputs must contain exactly 105 authenticated pair references")
        if not callable(self.materialize_pair):
            raise BatchError("batch input pair materializer must be callable")
        if any(type(pair) is not AuthenticatedPairRef for pair in self.pairs):
            raise BatchError("batch input collection contains an unauthenticated pair type")
        keys = [pair.key for pair in self.pairs]
        if len(set(keys)) != EXPECTED_MEMBER_COUNT:
            raise BatchError("batch input source keys are not unique")
        orders = [pair.candidate.order for pair in self.pairs]
        ordinals = [pair.pin.ordinal for pair in self.pairs]
        if set(orders) != set(range(EXPECTED_MEMBER_COUNT)):
            raise BatchError("candidate order roster is not exactly 0 through 104")
        if set(ordinals) != set(range(1, EXPECTED_MEMBER_COUNT + 1)):
            raise BatchError("Pin ordinal roster is not exactly 1 through 105")
        if tuple(pair.candidate.order for pair in self.pairs) != tuple(range(EXPECTED_MEMBER_COUNT)):
            raise BatchError("batch pair presentation is not canonical candidate order")


def pair_source_rows(
    candidate_rows: Any,
    pin_rows: Any,
) -> tuple[AuthenticatedPairRef, ...]:
    """Join independently authenticated row refs by SourceKey, never by position.

    The persisted candidate order and Pin ordinal are checked only after the
    source-key bijection has been established. The returned tuple is ordered
    by the candidate's already-authenticated presentation order.
    """
    if type(candidate_rows) not in (tuple, list) or type(pin_rows) not in (tuple, list):
        raise BatchError("authenticated row collections must be bounded lists or tuples")
    if len(candidate_rows) != EXPECTED_MEMBER_COUNT or len(pin_rows) != EXPECTED_MEMBER_COUNT:
        raise BatchError("candidate and Pin row collections must each contain exactly 105 rows")

    candidates: dict[SourceKey, CandidateRowRef] = {}
    pins: dict[SourceKey, PinRowRef] = {}
    candidate_orders: set[int] = set()
    pin_ordinals: set[int] = set()
    for row in candidate_rows:
        if type(row) is not CandidateRowRef:
            raise BatchError("candidate row collection contains an unauthenticated row type")
        if row.key in candidates:
            raise BatchError("candidate source-key roster contains a duplicate")
        if row.order in candidate_orders:
            raise BatchError("candidate order roster contains a duplicate")
        candidates[row.key] = row
        candidate_orders.add(row.order)
    for row in pin_rows:
        if type(row) is not PinRowRef:
            raise BatchError("Pin row collection contains an unauthenticated row type")
        if row.key in pins:
            raise BatchError("Pin source-key roster contains a duplicate")
        if row.ordinal in pin_ordinals:
            raise BatchError("Pin ordinal roster contains a duplicate")
        pins[row.key] = row
        pin_ordinals.add(row.ordinal)

    if set(candidates) != set(pins):
        raise BatchError("candidate and Pin source-key rosters are not an exact bijection")
    if candidate_orders != set(range(EXPECTED_MEMBER_COUNT)):
        raise BatchError("candidate order roster is not exactly 0 through 104")
    if pin_ordinals != set(range(1, EXPECTED_MEMBER_COUNT + 1)):
        raise BatchError("Pin ordinal roster is not exactly 1 through 105")

    pairs: list[AuthenticatedPairRef] = []
    for key, candidate in candidates.items():
        pin = pins[key]
        if pin.ordinal != candidate.order + 1:
            raise BatchError("Pin ordinal does not match candidate order after source-key pairing")
        pairs.append(AuthenticatedPairRef(key, candidate, pin))
    pairs.sort(key=lambda pair: pair.candidate.order)
    return tuple(pairs)


@dataclass(frozen=True, slots=True)
class ProvenanceSummary:
    state: Literal["Generated", "NotGenerated"]
    candidate_node_count: int
    transport_wrapper_count: int
    consumed_source_role_count: int
    unconsumed_candidate_role_count: int
    generated_constructor_node_count: int
    canonical_sha256: str | None

    def __post_init__(self) -> None:
        if type(self.state) is not str or self.state not in {"Generated", "NotGenerated"}:
            raise BatchError("unknown provenance state")
        for field in (
            "candidate_node_count",
            "transport_wrapper_count",
            "consumed_source_role_count",
            "unconsumed_candidate_role_count",
            "generated_constructor_node_count",
        ):
            value = getattr(self, field)
            if not _is_int(value) or value < 0:
                raise BatchError(f"{field} must be a nonnegative integer")
        if self.state == "Generated":
            if type(self.canonical_sha256) is not str or _SHA256.fullmatch(self.canonical_sha256) is None:
                raise BatchError("generated provenance requires a canonical SHA-256")
        elif self.canonical_sha256 is not None or any(
            getattr(self, field) != 0
            for field in (
                "candidate_node_count",
                "transport_wrapper_count",
                "consumed_source_role_count",
                "unconsumed_candidate_role_count",
                "generated_constructor_node_count",
            )
        ):
            raise BatchError("not-generated provenance must not carry generated values")


def not_generated_provenance() -> ProvenanceSummary:
    return ProvenanceSummary("NotGenerated", 0, 0, 0, 0, 0, None)


def summarize_provenance(
    provenance: Any,
    *,
    expected_artifact_sha256: str | None = None,
    expected_source_sha256: str | None = None,
) -> ProvenanceSummary:
    """Hash complete provenance while retaining only bounded counts in rows."""
    if provenance is None:
        return not_generated_provenance()
    params = getattr(type(provenance), "__dataclass_params__", None)
    if not is_dataclass(provenance) or isinstance(provenance, type) or params is None or not params.frozen:
        raise BatchError("normalization provenance must be an immutable record")
    expected_fields = {
        "artifact_sha256",
        "source_sha256",
        "candidate_node_count",
        "transport_wrappers",
        "consumed_source_roles",
        "unconsumed_candidate_roles",
        "generated_constructor_nodes",
    }
    if {field.name for field in fields(provenance)} != expected_fields:
        raise BatchError("normalization provenance has an unsupported record shape")
    artifact_sha256 = getattr(provenance, "artifact_sha256", None)
    source_sha256 = getattr(provenance, "source_sha256", None)
    if artifact_sha256 is None and source_sha256 is None:
        return not_generated_provenance()
    if (
        type(artifact_sha256) is not str
        or _SHA256.fullmatch(artifact_sha256) is None
        or type(source_sha256) is not str
        or _SHA256.fullmatch(source_sha256) is None
    ):
        raise BatchError("normalization provenance has incomplete or invalid source bindings")
    if expected_artifact_sha256 is not None and artifact_sha256 != expected_artifact_sha256:
        raise BatchError("normalization provenance names a different candidate artifact")
    if expected_source_sha256 is not None and source_sha256 != expected_source_sha256:
        raise BatchError("normalization provenance names a different source file")
    candidate_nodes = getattr(provenance, "candidate_node_count", None)
    transport = getattr(provenance, "transport_wrappers", None)
    consumed = getattr(provenance, "consumed_source_roles", None)
    unconsumed = getattr(provenance, "unconsumed_candidate_roles", None)
    generated = getattr(provenance, "generated_constructor_nodes", None)
    sequences = (transport, consumed, unconsumed, generated)
    if not _is_int(candidate_nodes) or candidate_nodes < 0 or any(type(seq) not in (tuple, list) for seq in sequences):
        raise BatchError("normalization provenance has an invalid shape")
    document = _json_value(provenance)
    raw = _canonical_json(document).encode("ascii")
    return ProvenanceSummary(
        "Generated",
        candidate_nodes,
        len(transport),
        len(consumed),
        len(unconsumed),
        len(generated),
        hashlib.sha256(raw).hexdigest(),
    )


@dataclass(frozen=True, slots=True)
class BatchRow:
    key: SourceKey
    candidate_order: int
    candidate_capture_status: str
    candidate_parse_status: str
    candidate_parse_issue: CapturedIssue | None
    candidate_projection_status: str
    candidate_projection_issue: CapturedIssue | None
    candidate_artifact_name: str
    candidate_artifact_bytes: int
    candidate_artifact_sha256: str
    pin_ordinal: int
    pin_status: str
    pin_artifact_status: str
    pin_parse_status: str
    pin_parse_issue: CapturedIssue | None
    pin_projection_status: str
    pin_projection_issue: CapturedIssue | None
    pin_artifact_bytes: int | None
    pin_artifact_sha256: str | None
    pin_receipt_sha256: str | None
    pin_tree_available: bool
    pin_unavailable_issue: CapturedIssue | None
    normalization_status: NormalizationStatus
    normalization_issue: CapturedIssue | None
    comparison_status: ComparisonStatus
    comparison_path: str | None
    comparison_reason: str | None
    comparison_object_pairs: int | None
    pin_object_count: int | None
    provenance: ProvenanceSummary

    def __post_init__(self) -> None:
        if type(self.key) is not SourceKey:
            raise BatchError("matrix row has no source key")
        if (
            not _is_int(self.candidate_order)
            or not 0 <= self.candidate_order < EXPECTED_MEMBER_COUNT
            or not _is_int(self.pin_ordinal)
            or not 1 <= self.pin_ordinal <= EXPECTED_MEMBER_COUNT
            or self.pin_ordinal != self.candidate_order + 1
        ):
            raise BatchError("matrix row capture positions are inconsistent")
        if type(self.candidate_capture_status) is not str or self.candidate_capture_status != "Published":
            raise BatchError("matrix row is not from a published candidate artifact")
        for field in (
            "candidate_parse_status",
            "candidate_projection_status",
            "pin_status",
            "pin_artifact_status",
            "pin_parse_status",
            "pin_projection_status",
        ):
            if type(getattr(self, field)) is not str:
                raise BatchError(f"matrix {field} must be text")
        for field in (
            "candidate_parse_issue",
            "candidate_projection_issue",
            "pin_parse_issue",
            "pin_projection_issue",
            "pin_unavailable_issue",
            "normalization_issue",
        ):
            _optional_issue(getattr(self, field), f"matrix {field}")
        if self.candidate_parse_status not in {"Complete", "Unsupported", "Rejected", "BudgetExceeded"}:
            raise BatchError("matrix row has an unknown candidate parse status")
        if self.candidate_projection_status not in {
            "NotAttempted", "Complete", "Unsupported", "Rejected", "BudgetExceeded"
        }:
            raise BatchError("matrix row has an unknown candidate projection status")
        if self.candidate_parse_status == "Complete":
            if self.candidate_parse_issue is not None or self.candidate_projection_status == "NotAttempted":
                raise BatchError("complete candidate parse has inconsistent projection metadata")
        elif self.candidate_parse_issue is None or self.candidate_projection_status != "NotAttempted" or self.candidate_projection_issue is not None:
            raise BatchError("incomplete candidate parse must preserve its issue and skip projection")
        if self.candidate_projection_status == "Complete" and self.candidate_projection_issue is not None:
            raise BatchError("complete candidate projection cannot carry an issue")
        if self.candidate_projection_status not in {"Complete", "NotAttempted"} and self.candidate_projection_issue is None:
            raise BatchError("incomplete candidate projection must preserve its issue")
        _safe_path(self.candidate_artifact_name, "candidate artifact name")
        if not _is_int(self.candidate_artifact_bytes) or self.candidate_artifact_bytes < 0:
            raise BatchError("candidate artifact byte count is invalid")
        if type(self.candidate_artifact_sha256) is not str or _SHA256.fullmatch(self.candidate_artifact_sha256) is None:
            raise BatchError("candidate artifact SHA-256 is invalid")
        if type(self.normalization_status) is not str or self.normalization_status not in {
            "Complete", "Unsupported", "NotAttempted", "Rejected"
        }:
            raise BatchError("matrix row has an unknown normalization status")
        if type(self.comparison_status) is not str or self.comparison_status not in {
            "Equal", "Mismatch", "ProjectionUnsupported", "NotAttempted"
        }:
            raise BatchError("matrix row has an unknown comparison status")
        candidate_ready = (
            self.candidate_parse_status == "Complete"
            and self.candidate_projection_status == "Complete"
        )
        if candidate_ready and self.normalization_status == "NotAttempted":
            raise BatchError("candidate Complete row did not attempt normalization")
        if not candidate_ready and self.normalization_status != "NotAttempted":
            raise BatchError("non-Complete candidate row cannot claim normalization")
        if type(self.provenance) is not ProvenanceSummary:
            raise BatchError("matrix row provenance must be a ProvenanceSummary")
        if self.normalization_status == "NotAttempted" and self.provenance.state != "NotGenerated":
            raise BatchError("skipped normalization must have NotGenerated provenance")
        if self.normalization_status == "NotAttempted" and self.normalization_issue is not None:
            raise BatchError("skipped normalization cannot carry an attempted normalization issue")
        if self.normalization_status == "Complete":
            if self.normalization_issue is not None:
                raise BatchError("Complete normalization cannot carry a normalization issue")
            if self.provenance.state != "Generated":
                raise BatchError("Complete normalization must preserve generated provenance")
        elif self.normalization_status in {"Unsupported", "Rejected"} and self.normalization_issue is None:
            raise BatchError("normalization refusal must preserve its typed issue")
        if type(self.pin_tree_available) is not bool:
            raise BatchError("Pin tree availability is not a bool")
        expected_pin_tree = (
            self.pin_status == "captured"
            and self.pin_artifact_status == "written"
            and self.pin_parse_status == "accepted"
            and self.pin_projection_status == "projected"
        )
        if self.pin_tree_available != expected_pin_tree:
            raise BatchError("matrix Pin tree availability disagrees with authenticated phase statuses")
        if self.pin_parse_status == "accepted" and self.pin_parse_issue is not None:
            raise BatchError("accepted Pin parse cannot carry a parse issue")
        if self.pin_parse_status != "accepted" and self.pin_parse_issue is None:
            raise BatchError("non-accepted Pin parse must preserve its typed issue")
        if self.pin_projection_status == "projected" and self.pin_projection_issue is not None:
            raise BatchError("projected Pin row cannot carry a projection issue")
        if self.pin_projection_status in {"unsupported", "resource_limit"} and self.pin_projection_issue is None:
            raise BatchError("failed Pin projection must preserve its typed issue")
        if self.pin_projection_status == "not_attempted" and self.pin_parse_status == "accepted" and self.pin_projection_issue is not None:
            raise BatchError("unattempted Pin projection cannot carry a projection issue")
        if self.pin_tree_available:
            if self.pin_status != "captured" or self.pin_artifact_status != "written":
                raise BatchError("available Pin graph lacks a captured written artifact")
            if self.pin_parse_status != "accepted" or self.pin_projection_status != "projected":
                raise BatchError("available Pin graph lacks complete parse/projection statuses")
            if self.pin_unavailable_issue is not None or not _is_int(self.pin_object_count) or self.pin_object_count <= 0:
                raise BatchError("available Pin graph has invalid availability metadata")
        elif self.pin_object_count is not None:
            raise BatchError("unavailable Pin graph cannot carry an object count")
        elif self.pin_unavailable_issue is None:
            raise BatchError("unavailable Pin graph must preserve its independent reason")
        if self.pin_status not in {"captured", "not_attempted"}:
            raise BatchError("matrix row has an unknown Pin capture status")
        if self.pin_artifact_status not in {
            "written", "not_written", "limit_exceeded_not_written", "write_failed_not_admitted"
        }:
            raise BatchError("matrix row has an unknown Pin artifact status")
        if self.pin_parse_status not in {"accepted", "rejected", "not_attempted"}:
            raise BatchError("matrix row has an unknown Pin parse status")
        if self.pin_projection_status not in {"projected", "unsupported", "resource_limit", "not_attempted"}:
            raise BatchError("matrix row has an unknown Pin projection status")
        if self.pin_tree_available:
            if self.pin_artifact_bytes is None or not _is_int(self.pin_artifact_bytes):
                raise BatchError("available Pin graph requires a positive artifact size")
            if self.pin_artifact_bytes <= 0:
                raise BatchError("available Pin graph requires a nonempty artifact")
            for value, field in (
                (self.pin_artifact_sha256, "artifact"),
                (self.pin_receipt_sha256, "receipt"),
            ):
                if type(value) is not str or _SHA256.fullmatch(value) is None:
                    raise BatchError(f"available Pin graph requires a valid {field} SHA-256")
        else:
            if self.pin_artifact_bytes is not None and (not _is_int(self.pin_artifact_bytes) or self.pin_artifact_bytes < 0):
                raise BatchError("unavailable Pin artifact size must be a nonnegative integer or null")
            for value, field in (
                (self.pin_artifact_sha256, "artifact"),
                (self.pin_receipt_sha256, "receipt"),
            ):
                if value is not None and (type(value) is not str or _SHA256.fullmatch(value) is None):
                    raise BatchError(f"unavailable Pin {field} SHA-256 is invalid")
        if self.comparison_status == "NotAttempted":
            if self.comparison_path is not None or self.comparison_reason is not None or self.comparison_object_pairs is not None:
                raise BatchError("NotAttempted comparison cannot carry comparator output")
            if self.normalization_status == "Complete" and self.pin_tree_available:
                raise BatchError("comparison must run when both complete graphs are available")
        elif self.normalization_status != "Complete" or not self.pin_tree_available:
            raise BatchError("comparison requires two complete validated graphs")
        if self.comparison_status != "NotAttempted" and self.comparison_status not in {
            "Equal", "Mismatch", "ProjectionUnsupported"
        }:
            raise BatchError("matrix row has an unknown comparison status")
        if self.comparison_status == "Equal":
            if not _is_int(self.comparison_object_pairs) or self.comparison_object_pairs != self.pin_object_count:
                raise BatchError("Equal must cover every object in the Pin graph")
            if self.comparison_path is not None or self.comparison_reason is not None:
                raise BatchError("Equal cannot carry a mismatch path or reason")
        elif self.comparison_status in {"Mismatch", "ProjectionUnsupported"}:
            if type(self.comparison_path) is not str or not self.comparison_path or type(self.comparison_reason) is not str or not self.comparison_reason:
                raise BatchError("non-Equal comparator result must preserve its path and reason")
            if self.comparison_object_pairs is not None:
                raise BatchError("non-Equal comparator result cannot claim paired-object coverage")


@dataclass(frozen=True, slots=True)
class BatchResult:
    rows: tuple[BatchRow, ...]

    def __post_init__(self) -> None:
        if type(self.rows) is not tuple or len(self.rows) != EXPECTED_MEMBER_COUNT:
            raise BatchError("matrix result must contain exactly 105 rows")
        if any(type(row) is not BatchRow for row in self.rows):
            raise BatchError("matrix result contains an unauthenticated row type")
        keys = [row.key for row in self.rows]
        if len(set(keys)) != EXPECTED_MEMBER_COUNT:
            raise BatchError("matrix result has duplicate source keys")
        orders = [row.candidate_order for row in self.rows]
        if set(orders) != set(range(EXPECTED_MEMBER_COUNT)):
            raise BatchError("matrix result does not cover every candidate order exactly once")
        if orders != sorted(orders):
            raise BatchError("matrix rows are not in canonical candidate order")

    @property
    def summary(self) -> dict[str, int]:
        """Counts are derived from immutable rows, never accepted as inputs."""
        return {
            "row_count": len(self.rows),
            "candidate_complete_attempts": sum(
                row.candidate_parse_status == "Complete"
                and row.candidate_projection_status == "Complete"
                and row.normalization_status != "NotAttempted"
                for row in self.rows
            ),
            "normalization_complete": sum(row.normalization_status == "Complete" for row in self.rows),
            "normalization_unsupported": sum(row.normalization_status == "Unsupported" for row in self.rows),
            "normalization_rejected": sum(row.normalization_status == "Rejected" for row in self.rows),
            "comparison_equal": sum(row.comparison_status == "Equal" for row in self.rows),
            "comparison_mismatch": sum(row.comparison_status == "Mismatch" for row in self.rows),
            "comparison_projection_unsupported": sum(
                row.comparison_status == "ProjectionUnsupported" for row in self.rows
            ),
            "comparison_not_attempted": sum(row.comparison_status == "NotAttempted" for row in self.rows),
        }


def _json_value(value: Any) -> Any:
    if value is None or type(value) in (str, bool, int):
        return value
    if type(value) is float:
        raise BatchError("floating-point values are not admitted in matrix provenance")
    if is_dataclass(value) and not isinstance(value, type):
        return _json_value(asdict(value))
    if type(value) in (tuple, list):
        return [_json_value(item) for item in value]
    if type(value) is dict:
        if any(type(key) is not str for key in value):
            raise BatchError("provenance object keys must be text")
        return {key: _json_value(item) for key, item in value.items()}
    raise BatchError(f"provenance contains unsupported value type {type(value).__name__}")


def _canonical_json(value: Any) -> str:
    return json.dumps(value, ensure_ascii=True, allow_nan=False, sort_keys=True, separators=(",", ":"))


def _issue_json(issue: CapturedIssue | None) -> dict[str, Any] | None:
    if issue is None:
        return None
    return {
        "code": issue.code,
        "path": issue.path,
        "message": issue.message,
        "details": None if issue.details_json is None else json.loads(issue.details_json),
    }


def _row_json(row: BatchRow) -> dict[str, Any]:
    return {
        "source": {
            "path": row.key.path,
            "bytes": row.key.source_bytes,
            "sha256": row.key.source_sha256,
        },
        "candidate": {
            "order": row.candidate_order,
            "capture_status": row.candidate_capture_status,
            "parse_status": row.candidate_parse_status,
            "parse_issue": _issue_json(row.candidate_parse_issue),
            "projection_status": row.candidate_projection_status,
            "projection_issue": _issue_json(row.candidate_projection_issue),
            "artifact": row.candidate_artifact_name,
            "artifact_bytes": row.candidate_artifact_bytes,
            "artifact_sha256": row.candidate_artifact_sha256,
        },
        "pin": {
            "ordinal": row.pin_ordinal,
            "status": row.pin_status,
            "artifact_status": row.pin_artifact_status,
            "parse_status": row.pin_parse_status,
            "parse_issue": _issue_json(row.pin_parse_issue),
            "projection_status": row.pin_projection_status,
            "projection_issue": _issue_json(row.pin_projection_issue),
            "artifact_bytes": row.pin_artifact_bytes,
            "artifact_sha256": row.pin_artifact_sha256,
            "receipt_sha256": row.pin_receipt_sha256,
            "tree_available": row.pin_tree_available,
            "unavailable_issue": _issue_json(row.pin_unavailable_issue),
        },
        "normalization": {
            "status": row.normalization_status,
            "issue": _issue_json(row.normalization_issue),
            "provenance": asdict(row.provenance),
        },
        "comparison": {
            "status": row.comparison_status,
            "path": row.comparison_path,
            "reason": row.comparison_reason,
            "object_pairs": row.comparison_object_pairs,
            "pin_object_count": row.pin_object_count,
        },
    }


def encode_result(result: BatchResult) -> bytes:
    """Return deterministic matrix bytes, rejecting output above the 1 MiB cap."""
    if type(result) is not BatchResult:
        raise BatchError("matrix encoder requires a validated BatchResult")
    document = {
        "schema": "adamas-source-closure-all105-matrix-v1",
        "member_count": len(result.rows),
        "summary": result.summary,
        "rows": [_row_json(row) for row in result.rows],
    }
    raw = (_canonical_json(document) + "\n").encode("ascii")
    if len(raw) > MAX_MATRIX_BYTES:
        raise BatchError("canonical matrix exceeds the 1 MiB output bound")
    return raw
