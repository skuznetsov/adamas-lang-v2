#!/usr/bin/env python3
"""Validate a frozen literal local-require inventory without Crystal or Git.

The caller independently binds the manifest digest, closure digest, HEAD, and
pinned Crystal identity. The verifier replays a bounded static literal-header
inventory; it does not establish parser acceptance or a complete build/runtime
closure. Sibling helpers load from explicit nonsymlink files without ambient
``sys.path`` lookup.
"""
from __future__ import annotations
import hashlib
import os
from pathlib import Path
import stat
import sys
import types
from typing import Any

_HELPER_PREFIX = "_adamas_source_closure_manifest_"
_HELPER_FILES = (
    ("types", "_source_closure_manifest_types.py"),
    ("io", "_source_closure_manifest_io.py"),
    ("metadata", "_source_closure_manifest_metadata.py"),
    ("graph", "_source_closure_manifest_graph.py"),
)
_HELPER_BYTE_CAP = 256 * 1024


def _load_sibling_helper(suffix: str, filename: str) -> types.ModuleType:
    if filename not in {item[1] for item in _HELPER_FILES} or "/" in filename or "\\" in filename:
        raise ImportError("unreviewed source-closure helper path")
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    directory = getattr(os, "O_DIRECTORY", 0)
    nonblocking = getattr(os, "O_NONBLOCK", 0)
    if not (nofollow and directory and nonblocking):
        raise ImportError("platform lacks required no-follow/nonblocking helper loading")
    facade_path = Path(__file__)
    if not facade_path.is_absolute() or facade_path.is_symlink():
        raise ImportError("source-closure facade must be an absolute nonsymlink file")
    parent_fd = helper_fd = -1
    try:
        parent_fd = os.open(facade_path.parent, os.O_RDONLY | directory | nofollow)
        helper_fd = os.open(
            filename, os.O_RDONLY | nofollow | nonblocking | getattr(os, "O_CLOEXEC", 0), dir_fd=parent_fd
        )
        before = os.fstat(helper_fd)
        if not stat.S_ISREG(before.st_mode) or before.st_size < 0 or before.st_size > _HELPER_BYTE_CAP:
            raise ImportError("source-closure helper is not a bounded regular file")
        chunks: list[bytes] = []
        total = 0
        while True:
            chunk = os.read(helper_fd, min(65536, _HELPER_BYTE_CAP + 1 - total))
            if not chunk:
                break
            total += len(chunk)
            if total > _HELPER_BYTE_CAP:
                raise ImportError("source-closure helper exceeded its byte cap")
            chunks.append(chunk)
        after = os.fstat(helper_fd)
        before_key = (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns, before.st_ctime_ns)
        after_key = (after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns, after.st_ctime_ns)
        if before_key != after_key or total != before.st_size:
            raise ImportError("source-closure helper changed during loading")
        helper_bytes = b"".join(chunks)
        helper_digest = hashlib.sha256(helper_bytes).hexdigest()
        helper_path = facade_path.parent / filename
        module_name = _HELPER_PREFIX + suffix
        existing = sys.modules.get(module_name)
        if existing is not None:
            if getattr(existing, "__file__", None) != str(helper_path):
                raise ImportError("source-closure helper path changed during interpreter lifetime")
            if getattr(existing, "_source_sha256", None) != helper_digest:
                raise ImportError("source-closure helper bytes changed during interpreter lifetime")
            return existing
        helper_source = helper_bytes.decode("utf-8", "strict")
        helper_code = compile(helper_source, str(helper_path), "exec", dont_inherit=True)
    except (OSError, UnicodeDecodeError, SyntaxError) as exc:
        raise ImportError(f"cannot load source-closure helper {filename}: {exc}") from exc
    finally:
        if helper_fd >= 0:
            os.close(helper_fd)
        if parent_fd >= 0:
            os.close(parent_fd)
    module = types.ModuleType(module_name)
    module.__file__ = str(helper_path)
    module._source_sha256 = helper_digest
    module.__package__ = ""
    sys.modules[module_name] = module
    try:
        exec(helper_code, module.__dict__)
    except BaseException:
        sys.modules.pop(module_name, None)
        raise
    return module


_HELPERS = {suffix: _load_sibling_helper(suffix, filename) for suffix, filename in _HELPER_FILES}
_TYPES = _HELPERS["types"]
_IO = _HELPERS["io"]
_METADATA = _HELPERS["metadata"]
_GRAPH = _HELPERS["graph"]
ManifestError = _TYPES.ManifestError
SourceMember = _TYPES.SourceMember
PinnedSource = _TYPES.PinnedSource
SourceEdge = _TYPES.SourceEdge
SourceCounts = _TYPES.SourceCounts
VerifiedSourceClosure = _TYPES.VerifiedSourceClosure
SCHEMA = _TYPES.SCHEMA
SCHEMA_V1 = _TYPES.SCHEMA_V1
SCHEMA_V2 = _TYPES.SCHEMA_V2
MAX_MEMBERS = _TYPES.MAX_MEMBERS
MAX_HISTORICAL_MEMBERS = _TYPES.MAX_HISTORICAL_MEMBERS
MAX_MANIFEST_BYTES = _TYPES.MAX_MANIFEST_BYTES
MAX_VERIFIED_VIEW_BYTES = _TYPES.MAX_VERIFIED_VIEW_BYTES
MAX_SCANNER_BYTES = _TYPES.MAX_SCANNER_BYTES
MAX_ORACLE_MANIFEST_BYTES = _TYPES.MAX_ORACLE_MANIFEST_BYTES
read_regular_beneath = _IO.read_regular_beneath

# Keep the validated implementation readable while its data/I/O/schema/graph
# responsibilities remain in the explicit sibling modules above.
_sha256 = _IO._sha256
_canonical_json = _IO._canonical_json
_parse_json = _IO._parse_json
_digest = _IO._digest
_string = _IO._string
_boolean = _IO._boolean
_integer = _IO._integer
_fingerprint = _IO._fingerprint
_verify_snapshot_inputs = _IO._verify_snapshot_inputs
_read_absolute_regular = _IO._read_absolute_regular
_expect_keys = _METADATA._expect_keys
_validate_manifest_metadata = _METADATA._validate_manifest_metadata
_verify_prior_delta = _METADATA._verify_prior_delta
_scanner_module = _GRAPH._scanner_module
_source_walk = _GRAPH._source_walk


def verify_manifest_bytes(
    raw: bytes,
    *,
    expected_manifest_sha256: str,
    expected_closure_sha256: str,
    repo_root: Path,
    expected_head: str,
    expected_pin: tuple[str, str, str],
) -> VerifiedSourceClosure:
    """Verify bounded bytes against caller-bound identities and current files."""
    if type(raw) is not bytes or len(raw) > MAX_MANIFEST_BYTES:
        raise ManifestError(f"manifest must be bytes no larger than {MAX_MANIFEST_BYTES}")
    expected_manifest_sha256 = _digest(expected_manifest_sha256, "expected manifest digest")
    expected_closure_sha256 = _digest(expected_closure_sha256, "expected closure digest")
    expected_head = _digest(expected_head, "expected HEAD", length=40)
    if type(expected_pin) is not tuple or len(expected_pin) != 3:
        raise ManifestError("expected Pin identity must be an immutable version/commit/tree tuple")
    pin = tuple(_string(item, "expected Pin identity") for item in expected_pin)
    if _sha256(raw) != expected_manifest_sha256:
        raise ManifestError("manifest raw bytes differ from caller-bound manifest digest")
    if not isinstance(repo_root, Path) or not repo_root.is_absolute():
        raise ManifestError("repository root must be an absolute Path")
    try:
        canonical_root = repo_root.resolve(strict=True)
    except OSError as exc:
        raise ManifestError(f"repository root does not exist: {exc}") from exc
    if canonical_root != repo_root or not repo_root.is_dir():
        raise ManifestError("repository root must be canonical and a directory")

    document = _parse_json(raw, cap=MAX_MANIFEST_BYTES, label="source closure manifest")
    if type(document) is not dict:
        raise ManifestError("manifest root must be a JSON object")
    (
        profile_schema,
        member_cap,
        root_relative,
        pin_prefix,
        scanner_path,
        oracle_manifest_path,
        expected_members,
        expected_edges,
        counts,
        scanner_sha,
        oracle_manifest_sha,
        fingerprints,
    ) = _validate_manifest_metadata(document, root=repo_root, expected_head=expected_head, expected_pin=pin)
    _verify_prior_delta(document, counts)

    scanner_bytes = read_regular_beneath(repo_root, scanner_path, MAX_SCANNER_BYTES)
    if len(scanner_bytes) != document["scanner"]["bytes"] or _sha256(scanner_bytes) != scanner_sha:
        raise ManifestError("literal-header scanner source differs from its bound identity")
    scanner = _scanner_module(scanner_bytes, scanner_path)

    oracle_bytes = read_regular_beneath(repo_root, oracle_manifest_path, MAX_ORACLE_MANIFEST_BYTES)
    if len(oracle_bytes) != document["pinned_crystal"]["manifest_bytes"] or _sha256(oracle_bytes) != oracle_manifest_sha:
        raise ManifestError("oracle manifest bytes differ from their bound identity")
    oracle_document = _parse_json(oracle_bytes, cap=MAX_ORACLE_MANIFEST_BYTES, label="oracle manifest")
    _expect_keys(oracle_document, {"schema", "oracle", "toolchain", "limits"}, "oracle manifest")
    if type(oracle_document["schema"]) is not int or oracle_document["schema"] != 1:
        raise ManifestError("oracle manifest schema is unsupported")
    oracle_id = _expect_keys(
        oracle_document["oracle"],
        {"version", "commit", "tree", "commit_date", "signature_verified", "archive_url", "archive_sha256", "archive_bytes", "source_version", "makefile_sha256"},
        "oracle manifest identity",
    )
    toolchain = _expect_keys(
        oracle_document["toolchain"],
        {"os", "architecture", "target", "sdkroot", "developer_dir", "seed_crystal", "seed_sha256", "seed_version", "crystal_library_path", "llvm_config", "llvm_config_sha256", "llvm_version"},
        "oracle manifest toolchain",
    )
    for key, value in toolchain.items():
        if key in {"seed_sha256", "llvm_config_sha256"}:
            _digest(value, f"oracle manifest toolchain.{key}")
        else:
            _string(value, f"oracle manifest toolchain.{key}")
    oracle_limits = _expect_keys(
        oracle_document["limits"],
        {"jobs", "threads", "wall_seconds", "term_grace_seconds", "log_bytes", "tree_bytes", "sample_interval_seconds", "sampled_group_rss_bytes", "rss_measurement"},
        "oracle manifest limits",
    )
    for key in ("jobs", "threads", "wall_seconds", "term_grace_seconds", "log_bytes", "tree_bytes", "sampled_group_rss_bytes"):
        _integer(oracle_limits[key], f"oracle manifest limits.{key}")
    if type(oracle_limits["sample_interval_seconds"]) not in (int, float) or type(oracle_limits["sample_interval_seconds"]) is bool:
        raise ManifestError("oracle manifest sample interval is malformed")
    _string(oracle_limits["rss_measurement"], "oracle manifest limits.rss_measurement")
    oracle_id = oracle_document["oracle"]
    actual_pin = (oracle_id.get("version"), oracle_id.get("commit"), oracle_id.get("tree"))
    if actual_pin != pin or _boolean(oracle_id.get("signature_verified"), "oracle signature_verified") is not True:
        raise ManifestError("oracle record differs from caller-bound Pin identity or lacks its recorded signature flag")
    fingerprints.append(_fingerprint(oracle_manifest_path, oracle_bytes, MAX_ORACLE_MANIFEST_BYTES))
    fingerprints.append(_fingerprint(scanner_path, scanner_bytes, MAX_SCANNER_BYTES))

    walked_members, walked_edges, source_total, external_name_count, _, external_names = _source_walk(
        root=repo_root,
        root_relative=root_relative,
        pin_prefix=pin_prefix,
        expected_members=expected_members,
        expected_edges=expected_edges,
        member_cap=member_cap,
        scanner=scanner,
        fingerprints=fingerprints,
    )
    observed_counts = {
        "cycle_back_edges": 0,
        "external_edges": sum(edge["classification"] == "external" for edge in walked_edges),
        "external_names": external_name_count,
        "local_edges": sum(edge["classification"] == "local" for edge in walked_edges),
        "members": len(walked_members),
        "source_bytes": source_total,
        "unresolved_inputs": 0,
    }
    if observed_counts != counts:
        raise ManifestError("observed literal header walk differs from manifest counts")
    _verify_prior_delta(document, observed_counts)
    closure_record = {
        "root": root_relative,
        "members": walked_members,
        "edges": walked_edges,
        "counts": observed_counts,
    }
    closure_sha = _sha256(_canonical_json(closure_record))
    if closure_sha != expected_closure_sha256:
        raise ManifestError("replayed closure fingerprint differs from caller-bound digest")
    if set(edge["literal"] for edge in walked_edges if edge["classification"] == "external") != external_names:
        raise ManifestError("external require name accounting changed during traversal")

    _verify_snapshot_inputs(repo_root, pin_prefix, fingerprints)
    if len(raw) > MAX_MANIFEST_BYTES:
        raise ManifestError("manifest exceeded its cap during validation")

    members = tuple(SourceMember(row["order"], row["path"], row["bytes"], row["sha256"]) for row in walked_members)
    edges: list[SourceEdge] = []
    for row in walked_edges:
        if row["classification"] == "local":
            edges.append(SourceEdge(
                "local", row["line"], row["literal"], row["ordinal"], row["owner"], row["walk_order"],
                target=row["target"],
            ))
        else:
            pinned_row = row["pinned_source"]
            edges.append(SourceEdge(
                "external", row["line"], row["literal"], row["ordinal"], row["owner"], row["walk_order"],
                resolution_status=row["resolution_status"],
                pinned_source=PinnedSource(
                    pinned_row["bytes"], pinned_row["path"], pinned_row["resolution_basis"], pinned_row["sha256"]
                ),
            ))
    frozen_counts = SourceCounts(**observed_counts)
    verified = VerifiedSourceClosure(
        profile_schema,
        root_relative,
        expected_head,
        pin,
        members,
        tuple(edges),
        frozen_counts,
        closure_sha,
        expected_manifest_sha256,
    )
    view_bytes = _canonical_json(verified.verified_view())
    if len(view_bytes) > MAX_VERIFIED_VIEW_BYTES:
        raise ManifestError(f"verified view exceeds {MAX_VERIFIED_VIEW_BYTES} byte cap")
    return verified

def load_verified_manifest(
    path: Path,
    repo_root: Path,
    *,
    expected_manifest_sha256: str,
    expected_closure_sha256: str,
    expected_head: str,
    expected_pin: tuple[str, str, str],
) -> VerifiedSourceClosure:
    """Bounded no-follow manifest read, validation, and manifest drift recheck."""
    if not isinstance(path, Path) or not path.is_absolute():
        raise ManifestError("manifest path must be an absolute Path")
    raw = _read_absolute_regular(path, MAX_MANIFEST_BYTES, "source closure manifest")
    expected_manifest_sha256 = _digest(expected_manifest_sha256, "expected manifest digest")
    if _sha256(raw) != expected_manifest_sha256:
        raise ManifestError("manifest bytes differ from caller-bound manifest digest")
    verified = verify_manifest_bytes(
        raw,
        expected_manifest_sha256=expected_manifest_sha256,
        expected_closure_sha256=expected_closure_sha256,
        repo_root=repo_root,
        expected_head=expected_head,
        expected_pin=expected_pin,
    )
    after = _read_absolute_regular(path, MAX_MANIFEST_BYTES, "source closure manifest")
    if after != raw:
        raise ManifestError("manifest changed while validation was in progress")
    return verified
