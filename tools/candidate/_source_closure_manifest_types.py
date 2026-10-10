"""Immutable data types and fixed limits for the source-closure verifier."""
from __future__ import annotations
from dataclasses import dataclass
import re
from typing import Any

SCHEMA_V1 = "adamas-v2-static-literal-local-require-closure/v1"
SCHEMA_V2 = "adamas-v2-static-literal-local-require-closure/v2"
SCHEMA = SCHEMA_V2
MAX_MANIFEST_BYTES = 1024 * 1024
MAX_HISTORICAL_MEMBERS = 128
MAX_MEMBERS = 256
MAX_SOURCE_BYTES_EACH = 64 * 1024
MAX_SOURCE_BYTES_TOTAL = 2 * 1024 * 1024
MAX_EDGES = 2048
MAX_VERIFIED_VIEW_BYTES = 128 * 1024
MAX_JSON_DEPTH = 32
MAX_SCANNER_BYTES = 1024 * 1024
MAX_ORACLE_MANIFEST_BYTES = 64 * 1024
MAX_PINNED_SOURCE_BYTES = 64 * 1024
_HEX_40 = re.compile(r"[0-9a-f]{40}\Z")
_HEX_64 = re.compile(r"[0-9a-f]{64}\Z")
_SCOPE_EDGE_ORDER = "global DFS discovery order; each edge also records its owner-local zero-based directive ordinal and source line"
_SCOPE_EXTERNAL_HANDLING = (
    "bare require edges remain external; exact matching source/src/<literal>.cr under pinned Crystal 1.21.1 is fingerprinted but not recursively traversed"
)
_SCOPE_FAILURE_POLICY = (
    "fail closed on HEAD drift, source drift, symlinks, cap overflow, local escape, missing local file, or ambiguous require syntax; unresolved inputs remain explicit in the manifest"
)
_SCOPE_ROOT_ROLE = "current core/library require aggregator; not an executable general compiler driver or BootstrapManifest"
_SCOPE_WALK = (
    "depth-first, first-seen, following only literal require directives admitted by compare_source_closure._header_requires; local paths resolved by _canonical_source_path and confined to nonsymlink src files"
)
_SCOPE_EXCLUSIONS = (
    "not a Crystal parse or compiler result",
    "not Pin parser acceptance per source, nor S0 typechecking/build of the whole source closure",
    "not a full macro-expanded or generated-source closure",
    "not recursive stdlib closure",
    "not a CRYSTAL_PATH/build-flag/target conditional resolution proof",
    "not a native link, C/FFI, runtime, SDK, or system framework closure",
    "non-header, dynamic, interpolated, heredoc, percent-literal, or otherwise ambiguous require forms are unresolved rather than inferred",
)
_SCOPE_LIMITS_V1 = {
    "edges": MAX_EDGES,
    "members": MAX_HISTORICAL_MEMBERS,
    "source_bytes_each": MAX_SOURCE_BYTES_EACH,
    "source_bytes_total": MAX_SOURCE_BYTES_TOTAL,
}
_SCOPE_LIMITS_V2 = {
    "edges": MAX_EDGES,
    "members": MAX_MEMBERS,
    "source_bytes_each": MAX_SOURCE_BYTES_EACH,
    "source_bytes_total": MAX_SOURCE_BYTES_TOTAL,
}
_SCOPE_LIMITS_BY_SCHEMA = {
    SCHEMA_V1: (MAX_HISTORICAL_MEMBERS, _SCOPE_LIMITS_V1),
    SCHEMA_V2: (MAX_MEMBERS, _SCOPE_LIMITS_V2),
}
_SCOPE_LIMITS = _SCOPE_LIMITS_V2
_EXPECTED_PINNED_SOURCE_BASIS = "exact literal path under pinned Crystal source/src with .cr suffix"
_RESOLUTION_STATUS = "pinned_crystal_stdlib"

class ManifestError(ValueError):
    """The frozen manifest or one of its bound inputs is invalid or stale."""

@dataclass(frozen=True, slots=True)
class SourceMember:
    order: int
    path: str
    bytes: int
    sha256: str

@dataclass(frozen=True, slots=True)
class PinnedSource:
    bytes: int
    path: str
    resolution_basis: str
    sha256: str

@dataclass(frozen=True, slots=True)
class SourceEdge:
    classification: str
    line: int
    literal: str
    ordinal: int
    owner: str
    walk_order: int
    target: str | None = None
    resolution_status: str | None = None
    pinned_source: PinnedSource | None = None

@dataclass(frozen=True, slots=True)
class SourceCounts:
    cycle_back_edges: int
    external_edges: int
    external_names: int
    local_edges: int
    members: int
    source_bytes: int
    unresolved_inputs: int

@dataclass(frozen=True, slots=True)
class VerifiedSourceClosure:
    schema: str
    root: str
    head: str
    pin: tuple[str, str, str]
    members: tuple[SourceMember, ...]
    edges: tuple[SourceEdge, ...]
    counts: SourceCounts
    closure_sha256: str
    manifest_sha256: str

    def verified_view(self) -> dict[str, Any]:
        """Return a new, caller-owned compact view; no internal objects escape."""
        member_rows = [
            {"order": row.order, "path": row.path, "bytes": row.bytes, "sha256": row.sha256}
            for row in self.members
        ]
        edge_rows: list[dict[str, Any]] = []
        for edge in self.edges:
            row: dict[str, Any] = {
                "classification": edge.classification,
                "line": edge.line,
                "literal": edge.literal,
                "ordinal": edge.ordinal,
                "owner": edge.owner,
            }
            if edge.classification == "local":
                row["target"] = edge.target
            else:
                assert edge.pinned_source is not None
                row["resolution_status"] = edge.resolution_status
                row["pinned_source"] = {
                    "bytes": edge.pinned_source.bytes,
                    "path": edge.pinned_source.path,
                    "resolution_basis": edge.pinned_source.resolution_basis,
                    "sha256": edge.pinned_source.sha256,
                }
            row["walk_order"] = edge.walk_order
            edge_rows.append(row)
        return {
            "schema": self.schema,
            "root": self.root,
            "head": self.head,
            "pin": {"version": self.pin[0], "commit": self.pin[1], "tree": self.pin[2]},
            "members": member_rows,
            "edges": edge_rows,
            "counts": {
                "cycle_back_edges": self.counts.cycle_back_edges,
                "external_edges": self.counts.external_edges,
                "external_names": self.counts.external_names,
                "local_edges": self.counts.local_edges,
                "members": self.counts.members,
                "source_bytes": self.counts.source_bytes,
                "unresolved_inputs": self.counts.unresolved_inputs,
            },
            "closure_sha256": self.closure_sha256,
            "manifest_sha256": self.manifest_sha256,
        }

@dataclass(frozen=True, slots=True)
class _InputFingerprint:
    relative_path: str
    byte_count: int
    sha256: str
    maximum: int
