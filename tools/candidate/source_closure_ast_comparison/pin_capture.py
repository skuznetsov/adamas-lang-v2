"""Offline authentication for the immutable Pin full-AST capture.

This module validates the capture envelope, receipt chain, raw child streams,
artifact bindings, parser profile, and Pin graph. It never runs Crystal and
retains only bounded metadata; callers materialize one member tree at a time.
"""
from __future__ import annotations

from dataclasses import dataclass
import hashlib
import importlib.util
import json
import math
import os
import copy
from pathlib import Path
import re
import stat
import sys
from types import MappingProxyType, ModuleType
from typing import Any, Mapping, Sequence


CAPTURE_SCHEMA = "adamas-pin-full-ast-capture-preflight-v1"
RELEASE_SCHEMA = "adamas-pin-full-ast-capture-release-v1"
PRECHILD_SCHEMA = "adamas-pin-full-ast-capture-prechild-v1"
TERMINAL_SCHEMA = "adamas-pin-full-ast-capture-terminal-v1"
RECORD_SCHEMA = "adamas-pin-full-ast-capture-record-v1"
INDEX_SCHEMA = "adamas-pin-full-ast-capture-index-v1"
RECEIPT_SCHEMA = "adamas-pin-full-ast-member-receipt-v1"
ARTIFACT_SCHEMA = "adamas-pin-full-ast-result-v1"
_PIN_PARSE_STATUS_KEYS = ("accepted", "rejected")
_PIN_PROJECTION_STATUS_KEYS = ("projected", "unsupported", "resource_limit", "not_attempted")
MAX_JSON_DEPTH = 64
MAX_PLAN_BYTES = 2 * 1024 * 1024
MAX_PRECHILD_BYTES = 8 * 1024 * 1024
MAX_TERMINAL_BYTES = 64 * 1024
MAX_RECORD_BYTES = 8 * 1024 * 1024
MAX_INDEX_BYTES = 4 * 1024 * 1024
MAX_RECEIPT_BYTES = 64 * 1024
MAX_ARTIFACT_BYTES_EACH = 16 * 1024 * 1024
MAX_ARTIFACT_BYTES_RUN = 256 * 1024 * 1024
MAX_RAW_TOTAL = 1024 * 1024
MAX_SOURCE_EACH = 64 * 1024
MAX_SOURCE_TOTAL = 2 * 1024 * 1024
MAX_MEMBERS = 128
MAX_CAPTURE_INPUTS = 4096
MAX_CAPTURE_INPUT_BYTES_EACH = 64 * 1024 * 1024
MAX_CAPTURE_INPUT_BYTES_TOTAL = 512 * 1024 * 1024
HEX64 = re.compile(r"[0-9a-f]{64}\Z")
HEX40 = re.compile(r"[0-9a-f]{40}\Z")


class PinCaptureError(ValueError):
    """The caller-bound Pin capture envelope or one of its rows is invalid."""


def _sha256(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def _canonical_json(value: Any) -> bytes:
    try:
        return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    except (TypeError, ValueError, UnicodeEncodeError) as exc:
        raise PinCaptureError(f"value is not canonical JSON data: {exc}") from exc


def _pairs(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise PinCaptureError(f"duplicate JSON object key {key!r}")
        result[key] = value
    return result


def _scan_depth(raw: bytes, label: str) -> None:
    depth = 0
    in_string = False
    escaped = False
    for byte in raw:
        if in_string:
            if escaped:
                escaped = False
            elif byte == 0x5C:
                escaped = True
            elif byte == 0x22:
                in_string = False
        elif byte == 0x22:
            in_string = True
        elif byte in (0x7B, 0x5B):
            depth += 1
            if depth > MAX_JSON_DEPTH:
                raise PinCaptureError(f"{label} exceeds JSON depth {MAX_JSON_DEPTH}")
        elif byte in (0x7D, 0x5D):
            depth -= 1
            if depth < 0:
                raise PinCaptureError(f"{label} has unbalanced JSON containers")
    if in_string or depth != 0:
        raise PinCaptureError(f"{label} has incomplete JSON text")


def _parse_json(raw: bytes, *, cap: int, label: str) -> Any:
    if type(raw) is not bytes or len(raw) > cap:
        raise PinCaptureError(f"{label} exceeds its {cap}-byte cap")
    _scan_depth(raw, label)
    try:
        return json.loads(
            raw.decode("utf-8", "strict"),
            object_pairs_hook=_pairs,
            parse_constant=lambda value: (_ for _ in ()).throw(PinCaptureError(f"invalid JSON constant {value}")),
        )
    except PinCaptureError:
        raise
    except (UnicodeDecodeError, json.JSONDecodeError, RecursionError, ValueError) as exc:
        raise PinCaptureError(f"{label} is not strict UTF-8 JSON: {exc}") from exc


def _expect(value: Any, keys: set[str], label: str) -> dict[str, Any]:
    if type(value) is not dict or set(value) != keys:
        missing = sorted(keys - set(value) if type(value) is dict else keys)
        extra = sorted(set(value) - keys) if type(value) is dict else []
        raise PinCaptureError(f"{label} fields differ (missing={missing}, extra={extra})")
    return value


def _text(value: Any, label: str, *, empty: bool = False) -> str:
    if type(value) is not str or (not empty and not value):
        raise PinCaptureError(f"{label} must be {'possibly empty ' if empty else 'non-empty '}text")
    try:
        value.encode("utf-8", "strict")
    except UnicodeEncodeError as exc:
        raise PinCaptureError(f"{label} is invalid Unicode text") from exc
    return value


def _int(value: Any, label: str, minimum: int = 0, maximum: int = 2**63 - 1) -> int:
    if type(value) is not int or not minimum <= value <= maximum:
        raise PinCaptureError(f"{label} is outside [{minimum}, {maximum}]")
    return value


def _bool(value: Any, label: str) -> bool:
    if type(value) is not bool:
        raise PinCaptureError(f"{label} must be boolean")
    return value


def _digest(value: Any, label: str, *, length: int = 64) -> str:
    pattern = HEX64 if length == 64 else HEX40
    if type(value) is not str or pattern.fullmatch(value) is None:
        raise PinCaptureError(f"{label} is not a lowercase SHA-256/commit digest")
    return value


def _validate_run_raw_numbers(value: Mapping[str, Any], label: str, *, receipt: bool = False) -> None:
    if receipt:
        _expect(value, {
            "child_timeout_seconds", "elapsed_seconds", "exit_code", "output_limit_exceeded",
            "timed_out", "total_output_bytes_observed", "whole_timeout",
        }, label)
    else:
        _expect(value, {
            "child_timeout_seconds", "elapsed_seconds", "exit_code", "launch_error", "launch_skipped",
            "output_limit_exceeded", "timed_out", "whole_timeout",
        }, label)
    _int(value["child_timeout_seconds"], f"{label}.child_timeout_seconds", 1, 115)
    elapsed = value["elapsed_seconds"]
    if type(elapsed) not in (int, float) or type(elapsed) is bool or not math.isfinite(elapsed) or elapsed < 0 or elapsed > 120:
        raise PinCaptureError(f"{label}.elapsed_seconds is outside the bounded run interval")
    if type(value["exit_code"]) is not int:
        raise PinCaptureError(f"{label}.exit_code must be an exact integer")
    for field in ("output_limit_exceeded", "timed_out", "whole_timeout"):
        _bool(value[field], f"{label}.{field}")
    if receipt:
        _int(value["total_output_bytes_observed"], f"{label}.total_output_bytes_observed", 0, MAX_RAW_TOTAL)
    else:
        if value["launch_error"] is not None or value["launch_skipped"] is not None:
            raise PinCaptureError(f"{label} records a failed or skipped launch")


def _validate_status_counts(value: Any, expected: Mapping[str, int], statuses: tuple[str, ...],
                            member_count: int, label: str) -> None:
    """Validate the exact closed status-count map emitted by the Pin index."""
    member_count = _int(member_count, f"Pin index {label} member count", 0, MAX_MEMBERS)
    if type(value) is not dict or set(value) != set(statuses):
        raise PinCaptureError(f"Pin index {label} must use the exact closed status keys")
    counts = {
        status: _int(value[status], f"Pin index {label}.{status}", 0, member_count)
        for status in statuses
    }
    if counts != expected:
        raise PinCaptureError(f"Pin index {label} differs from authenticated member rows")


def _read_absolute_regular(path: Path, cap: int, label: str) -> bytes:
    """Open every path component without following links and read one stable file."""
    if not isinstance(path, Path) or not path.is_absolute() or Path(os.path.normpath(str(path))) != path:
        raise PinCaptureError(f"{label} path must be canonical and absolute")
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    directory = getattr(os, "O_DIRECTORY", 0)
    nonblocking = getattr(os, "O_NONBLOCK", 0)
    if not (nofollow and directory and nonblocking) or type(cap) is not int or cap <= 0:
        raise PinCaptureError("platform lacks bounded no-follow file primitives")
    fd = -1
    try:
        fd = os.open("/", os.O_RDONLY | directory | nofollow | getattr(os, "O_CLOEXEC", 0))
        for component in path.parts[1:-1]:
            if component in {"", ".", ".."}:
                raise PinCaptureError(f"{label} path has an unsafe component")
            next_fd = os.open(component, os.O_RDONLY | directory | nofollow | getattr(os, "O_CLOEXEC", 0), dir_fd=fd)
            os.close(fd)
            fd = next_fd
        name = path.name
        if name in {"", ".", ".."}:
            raise PinCaptureError(f"{label} path has an unsafe basename")
        file_fd = os.open(name, os.O_RDONLY | nofollow | nonblocking | getattr(os, "O_CLOEXEC", 0), dir_fd=fd)
        try:
            before = os.fstat(file_fd)
            if not stat.S_ISREG(before.st_mode) or before.st_size < 0 or before.st_size > cap:
                raise PinCaptureError(f"{label} is not a regular file within its cap")
            chunks: list[bytes] = []
            size = 0
            while True:
                part = os.read(file_fd, min(65536, cap + 1 - size))
                if not part:
                    break
                size += len(part)
                if size > cap:
                    raise PinCaptureError(f"{label} exceeded its cap while reading")
                chunks.append(part)
            after = os.fstat(file_fd)
            identity = lambda row: (row.st_dev, row.st_ino, row.st_size, row.st_mtime_ns, row.st_ctime_ns)
            if identity(before) != identity(after) or size != before.st_size:
                raise PinCaptureError(f"{label} changed while being read")
            return b"".join(chunks)
        finally:
            os.close(file_fd)
    except PinCaptureError:
        raise
    except OSError as exc:
        raise PinCaptureError(f"cannot read {label} without following links: {exc}") from exc
    finally:
        if fd >= 0:
            os.close(fd)


def _read_beneath(root: Path, relative: str, cap: int, label: str) -> bytes:
    if type(relative) is not str or relative.startswith("/") or "\\" in relative or "\x00" in relative:
        raise PinCaptureError(f"{label} path is not a normalized relative path")
    parts = relative.split("/")
    if any(part in {"", ".", ".."} for part in parts):
        raise PinCaptureError(f"{label} path contains an unsafe component")
    if not root.is_absolute() or Path(os.path.normpath(str(root))) != root:
        raise PinCaptureError("capture root must be a canonical absolute path")
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    directory = getattr(os, "O_DIRECTORY", 0)
    nonblocking = getattr(os, "O_NONBLOCK", 0)
    if not (nofollow and directory and nonblocking):
        raise PinCaptureError("platform lacks bounded no-follow file primitives")
    fd = -1
    try:
        fd = os.open("/", os.O_RDONLY | directory | nofollow | getattr(os, "O_CLOEXEC", 0))
        for component in root.parts[1:] + tuple(parts[:-1]):
            if component in {"", ".", ".."}:
                raise PinCaptureError(f"{label} parent has an unsafe component")
            next_fd = os.open(component, os.O_RDONLY | directory | nofollow | getattr(os, "O_CLOEXEC", 0), dir_fd=fd)
            os.close(fd)
            fd = next_fd
        file_fd = os.open(parts[-1], os.O_RDONLY | nofollow | nonblocking | getattr(os, "O_CLOEXEC", 0), dir_fd=fd)
        try:
            before = os.fstat(file_fd)
            if not stat.S_ISREG(before.st_mode) or before.st_size < 0 or before.st_size > cap:
                raise PinCaptureError(f"{label} is not a regular file within its cap")
            chunks: list[bytes] = []
            size = 0
            while True:
                part = os.read(file_fd, min(65536, cap + 1 - size))
                if not part:
                    break
                size += len(part)
                if size > cap:
                    raise PinCaptureError(f"{label} exceeded its cap while reading")
                chunks.append(part)
            after = os.fstat(file_fd)
            identity = lambda row: (row.st_dev, row.st_ino, row.st_size, row.st_mtime_ns, row.st_ctime_ns)
            if identity(before) != identity(after) or size != before.st_size:
                raise PinCaptureError(f"{label} changed while being read")
            return b"".join(chunks)
        finally:
            os.close(file_fd)
    except PinCaptureError:
        raise
    except OSError as exc:
        raise PinCaptureError(f"cannot read {label} beneath capture root: {exc}") from exc
    finally:
        if fd >= 0:
            os.close(fd)


def _load_fixed(name: str, path: Path) -> ModuleType:
    if name == "_adamas_source_closure_batch_rows":
        package_name = "tools.candidate.source_closure_ast_comparison.batch_rows"
        expected_path = path.resolve()
        fixed = sys.modules.get(name)
        packaged = sys.modules.get(package_name)
        for candidate in (fixed, packaged):
            if candidate is not None and Path(getattr(candidate, "__file__", "")).resolve() != expected_path:
                raise PinCaptureError("batch_rows module name is already bound to a different file")
        if fixed is not None and packaged is not None and fixed is not packaged:
            raise PinCaptureError("batch_rows has two loaded module identities")
        module = fixed if fixed is not None else packaged
        if module is None:
            spec = importlib.util.spec_from_file_location(package_name, path)
            if spec is None or spec.loader is None:
                raise PinCaptureError(f"cannot load fixed helper {path}")
            module = importlib.util.module_from_spec(spec)
            sys.modules[package_name] = module
            try:
                spec.loader.exec_module(module)
            except BaseException:
                sys.modules.pop(package_name, None)
                raise
        parent_name, _, child_name = package_name.rpartition(".")
        parent = sys.modules.get(parent_name)
        if parent is not None:
            child = getattr(parent, child_name, None)
            if child is not None and child is not module:
                raise PinCaptureError("batch_rows package attribute has a different module identity")
        sys.modules[name] = module
        sys.modules[package_name] = module
        if parent is not None:
            setattr(parent, child_name, module)
        return module
    existing = sys.modules.get(name)
    if existing is not None:
        if Path(getattr(existing, "__file__", "")).resolve() != path.resolve():
            raise PinCaptureError(f"fixed module {name} is already bound to a different file")
        return existing
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise PinCaptureError(f"cannot load fixed helper {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(name, None)
        raise
    return module


@dataclass(frozen=True, slots=True)
class PinCaptureBinding:
    repo_root: Path
    run_dir: Path
    preflight_sha256: str
    release_sha256: str
    prechild_sha256: str
    terminal_sha256: str
    record_sha256: str
    index_sha256: str
    producer_head: str
    manifest_sha256: str
    closure_sha256: str
    pin: tuple[str, str, str]
    pin_schema_path: Path
    pin_schema_sha256: str


@dataclass(frozen=True, slots=True)
class PinMaterialized:
    tree: dict[str, Any] | None
    unavailable_issue: Any | None


@dataclass(frozen=True, slots=True)
class _PinExpectation:
    key: Any
    ordinal: int
    artifact_status: str
    parse_status: str
    projection_status: str
    artifact_bytes: int
    artifact_sha256: str | None
    receipt_sha256: str
    receipt_path: str
    stdout_path: str
    stderr_path: str
    artifact_path: str | None
    row: Mapping[str, Any]


def _schema_bytes(binding: PinCaptureBinding, schema: dict[str, Any]) -> bytes:
    raw = _read_absolute_regular(binding.pin_schema_path, 1024 * 1024, "Pin schema")
    if _sha256(raw) != binding.pin_schema_sha256:
        raise PinCaptureError("Pin schema bytes differ from caller-bound digest")
    parsed = _parse_json(raw, cap=1024 * 1024, label="Pin schema")
    if parsed != schema:
        raise PinCaptureError("supplied Pin schema differs from the caller-bound schema bytes")
    return raw


def _issue(issue_type: type, code: str, path: str, message: str, details: Any = None) -> Any:
    encoded = None if details is None else _canonical_json(details).decode("utf-8")
    return issue_type(code=code, path=path, message=message, details_json=encoded)


def _source_identity(row: Mapping[str, Any]) -> tuple[str, int, str]:
    return (row["path"], row["bytes"], row["sha256"])


def _absolute_lexical_path(value: Any, label: str) -> str:
    path = _text(value, label)
    if "\\" in path or "\x00" in path or not path.startswith("/"):
        raise PinCaptureError(f"{label} must be a canonical absolute POSIX path")
    if os.path.normpath(path) != path or any(part in {"", ".", ".."} for part in path.split("/")[1:]):
        raise PinCaptureError(f"{label} contains a noncanonical path component")
    return path


def _validate_input_snapshot(preflight: Mapping[str, Any]) -> int:
    count = _int(preflight["input_count"], "Pin input snapshot count", 1, MAX_CAPTURE_INPUTS)
    total_expected = _int(preflight["input_bytes_total"], "Pin input snapshot byte total", 0, MAX_CAPTURE_INPUT_BYTES_TOTAL)
    snapshot = preflight["input_bindings"]
    if type(snapshot) is not list or len(snapshot) != count:
        raise PinCaptureError("Pin preflight input snapshot roster is malformed")
    if _sha256(_canonical_json(snapshot)) != _digest(preflight["input_snapshot_sha256"], "Pin input snapshot digest"):
        raise PinCaptureError("Pin preflight input snapshot digest is inconsistent")

    seen_paths: set[str] = set()
    observed_total = 0
    for position, value in enumerate(snapshot):
        if type(value) is not dict:
            raise PinCaptureError(f"Pin preflight input snapshot row {position} is malformed")
        kind = value.get("kind")
        if kind == "regular":
            row = _expect(value, {"bytes", "kind", "path", "sha256"}, f"Pin input snapshot row[{position}]")
        elif kind == "symlink":
            row = _expect(
                value,
                {"bytes", "kind", "path", "resolved_path", "sha256", "target"},
                f"Pin input snapshot row[{position}]",
            )
        else:
            raise PinCaptureError(f"Pin input snapshot row {position} has an unknown file kind")

        path = _absolute_lexical_path(row["path"], f"Pin input snapshot row[{position}].path")
        if path in seen_paths:
            raise PinCaptureError("Pin input snapshot contains a duplicate path")
        seen_paths.add(path)
        byte_count = _int(row["bytes"], f"Pin input snapshot row[{position}].bytes", 0, MAX_CAPTURE_INPUT_BYTES_EACH)
        digest = _digest(row["sha256"], f"Pin input snapshot row[{position}].sha256")
        if kind == "symlink":
            target = _text(row["target"], f"Pin input snapshot row[{position}].target")
            if "\\" in target or "\x00" in target:
                raise PinCaptureError(f"Pin input snapshot row {position} has an unsafe symlink target")
            target_bytes = target.encode("utf-8", "strict")
            _absolute_lexical_path(
                row["resolved_path"], f"Pin input snapshot row[{position}].resolved_path"
            )
            # The producer records the direct readlink() target and separately
            # records Path.resolve(strict=True). Ancestor symlinks can make
            # the latter differ from a lexical join, and that historical
            # topology is not derivable from this row. The retained fields are
            # authenticated by the caller-bound preflight and snapshot digests;
            # this layer validates recorded path syntax and target bytes only.
            if byte_count != len(target_bytes) or digest != _sha256(target_bytes):
                raise PinCaptureError(f"Pin input snapshot row {position} has inconsistent symlink metadata")
        observed_total += byte_count
        if observed_total > MAX_CAPTURE_INPUT_BYTES_TOTAL:
            raise PinCaptureError("Pin input snapshot exceeds the aggregate bounded metadata limit")

    if observed_total != total_expected:
        raise PinCaptureError("Pin input snapshot byte total is inconsistent")
    return observed_total


def _require_source_rows(rows: Sequence[Any]) -> tuple[dict[tuple[str, int, str], Any], int]:
    if type(rows) not in (tuple, list) or not 1 <= len(rows) <= MAX_MEMBERS:
        raise PinCaptureError("caller source rows must be a bounded tuple/list")
    result: dict[tuple[str, int, str], Any] = {}
    total = 0
    for row in rows:
        path = getattr(row, "path", None)
        size = getattr(row, "source_bytes", None)
        digest = getattr(row, "source_sha256", None)
        if (
            type(path) is not str or not path.startswith("src/") or not path.endswith(".cr")
            or "\\" in path or "\x00" in path
            or any(part in {"", ".", ".."} for part in path.split("/"))
        ):
            raise PinCaptureError("caller source key has a noncanonical source path")
        _int(size, "caller source byte count", 0, MAX_SOURCE_EACH)
        _digest(digest, "caller source digest")
        key = (path, size, digest)
        if key in result:
            raise PinCaptureError("caller source keys contain a duplicate")
        result[key] = row
        total += size
        if total > MAX_SOURCE_TOTAL:
            raise PinCaptureError("caller source rows exceed the aggregate source cap")
    return result, total


class PinCapture:
    """Authenticated immutable metadata plus one-pair-at-a-time materialization."""

    __slots__ = ("rows", "rows_by_key", "_binding", "_schema", "_effective", "_expectations", "_issue_type")

    def __init__(self, binding: PinCaptureBinding, rows: Mapping[Any, Any], schema: dict[str, Any], effective: Any,
                 expectations: Mapping[Any, _PinExpectation], issue_type: type):
        self.rows = tuple(rows.values())
        self.rows_by_key = MappingProxyType(dict(rows))
        self._binding = binding
        self._schema = copy.deepcopy(schema)
        self._effective = copy.deepcopy(effective)
        self._expectations = MappingProxyType(dict(expectations))
        self._issue_type = issue_type

    def materialize(self, row_ref: Any, source_bytes: bytes) -> PinMaterialized:
        key = getattr(row_ref, "key", None)
        expected = self._expectations.get(key)
        if expected is None or self.rows_by_key.get(key) != row_ref:
            raise PinCaptureError("Pin row reference is not part of this authenticated capture")
        if type(source_bytes) is not bytes or len(source_bytes) != key.source_bytes or _sha256(source_bytes) != key.source_sha256:
            raise PinCaptureError("per-pair source bytes differ from the authenticated source key")
        result = _materialize_expectation(self._binding, expected, source_bytes, self._schema, self._effective, self._issue_type)
        if (result.tree is not None) != row_ref.tree_available or result.unavailable_issue != row_ref.unavailable_issue:
            raise PinCaptureError("Pin row availability or typed issue changed after capture authentication")
        return result


def _materialize_expectation(binding: PinCaptureBinding, expected: _PinExpectation, source_bytes: bytes,
                             schema: dict[str, Any], effective: Any, issue_type: type) -> PinMaterialized:
    key = expected.key
    receipt_raw = _read_beneath(binding.run_dir.parent, expected.receipt_path, MAX_RECEIPT_BYTES, "Pin row receipt")
    if _sha256(receipt_raw) != expected.receipt_sha256:
        raise PinCaptureError("Pin row receipt changed after authentication")
    receipt = _parse_json(receipt_raw, cap=MAX_RECEIPT_BYTES, label="Pin row receipt")
    _expect(receipt, {"member", "plan_sha256", "schema"}, "Pin row receipt")
    if receipt["schema"] != RECEIPT_SCHEMA or receipt["plan_sha256"] != binding.preflight_sha256:
        raise PinCaptureError("Pin row receipt schema/plan link changed")
    row = _expect(receipt["member"], {
        "argv", "artifact_bytes", "artifact_path", "artifact_schema", "artifact_sha256", "artifact_status",
        "child_launched", "diagnostic", "elapsed_seconds", "launch_attempted", "logical_path", "ordinal",
        "parse_status", "projection_status", "raw_capture_complete", "raw_output_bytes_observed",
        "raw_stderr_bytes", "raw_stderr_sha256", "raw_stdout_bytes", "raw_stdout_sha256", "run_raw_result",
        "schema_map_sha256", "source_bytes", "source_sha256", "source_stable_during_child", "status",
        "stderr_path", "stdout_path", "terminal_artifact_bytes", "terminal_artifact_sha256",
        "terminal_diagnostic", "terminal_source_binding_match", "terminal_source_bytes", "terminal_source_sha256",
    }, "Pin row receipt member")
    if row != dict(expected.row):
        raise PinCaptureError("Pin row receipt bytes no longer match authenticated index metadata")
    stdout = _read_beneath(binding.run_dir.parent, expected.stdout_path, MAX_RAW_TOTAL, "Pin stdout")
    stderr = _read_beneath(binding.run_dir.parent, expected.stderr_path, MAX_RAW_TOTAL, "Pin stderr")
    if len(stdout) != row["raw_stdout_bytes"] or _sha256(stdout) != row["raw_stdout_sha256"]:
        raise PinCaptureError("Pin stdout differs from the row receipt")
    if len(stderr) != row["raw_stderr_bytes"] or _sha256(stderr) != row["raw_stderr_sha256"]:
        raise PinCaptureError("Pin stderr differs from the row receipt")
    terminal_stdout = _parse_json(stdout, cap=MAX_RAW_TOTAL, label="Pin terminal stdout")
    terminal_stdout = _expect(terminal_stdout, {
        "schema", "source_path", "source_bytes", "source_sha256", "parse_status", "projection_status",
        "artifact_status", "artifact_path", "artifact_bytes", "artifact_sha256",
    }, "Pin terminal stdout")
    if terminal_stdout != _stdout_record(row):
        raise PinCaptureError("Pin terminal stdout disagrees with its authenticated row receipt")
    if expected.artifact_path is None:
        if expected.artifact_status == "written":
            raise PinCaptureError("written Pin row has no artifact path")
        return PinMaterialized(None, _unavailable_issue(expected, issue_type))
    artifact_raw = _read_beneath(binding.run_dir.parent, expected.artifact_path, MAX_ARTIFACT_BYTES_EACH, "Pin artifact")
    if len(artifact_raw) != expected.artifact_bytes or _sha256(artifact_raw) != expected.artifact_sha256:
        raise PinCaptureError("Pin artifact changed after capture authentication")
    tree = _validate_artifact_document(binding, expected, artifact_raw, schema, effective)
    if tree is not None:
        return PinMaterialized(tree, None)
    artifact = _parse_json(artifact_raw, cap=MAX_ARTIFACT_BYTES_EACH, label="Pin AST artifact")
    diagnostic = artifact["diagnostic"]
    unavailable = _unavailable_issue(expected, issue_type, diagnostic)
    if unavailable is None:
        raise PinCaptureError("non-complete Pin row has no captured typed issue")
    return PinMaterialized(None, unavailable)


def _stdout_record(row: Mapping[str, Any]) -> dict[str, Any]:
    return {
        "schema": "adamas-pin-full-ast-terminal-v1",
        "source_path": row["logical_path"],
        "source_bytes": row["source_bytes"],
        "source_sha256": row["source_sha256"],
        "parse_status": row["parse_status"],
        "projection_status": row["projection_status"],
        "artifact_status": row["artifact_status"],
        "artifact_path": row["artifact_path"],
        "artifact_bytes": row["artifact_bytes"],
        "artifact_sha256": row["artifact_sha256"],
    }


def _unavailable_issue(expected: _PinExpectation, issue_type: type, diagnostic: Any = None) -> Any:
    if diagnostic is None:
        return None
    return _issue(
        issue_type,
        diagnostic["kind"],
        expected.key.path,
        diagnostic["message"],
        {k: diagnostic[k] for k in ("line", "column", "size")},
    )


def _pin_checker(repo_root: Path) -> ModuleType:
    module = _load_fixed("_adamas_source_closure_pin_wire", repo_root / "tools/oracle/check_source_closure_full_ast_pin.py")
    return module


@dataclass(frozen=True, slots=True)
class _PinEnvelopeDocuments:
    capture_root: Path
    version: str
    commit: str
    tree: str
    effective: Any
    preflight: dict[str, Any]
    release: dict[str, Any]
    prechild: dict[str, Any]
    terminal: dict[str, Any]
    record: dict[str, Any]
    index: dict[str, Any]


def _read_bound_capture_documents(binding: PinCaptureBinding, schema: dict[str, Any]) -> _PinEnvelopeDocuments:
    capture_root = binding.run_dir.parent
    if binding.run_dir.name != "run" or capture_root.name == "":
        raise PinCaptureError("Pin run directory must be the capture's canonical run child")
    if not binding.repo_root.is_absolute() or Path(os.path.normpath(str(binding.repo_root))) != binding.repo_root:
        raise PinCaptureError("repository root must be canonical and absolute")
    if type(binding.pin) is not tuple or len(binding.pin) != 3:
        raise PinCaptureError("Pin identity must be an immutable version/commit/tree tuple")
    version, commit, tree = binding.pin
    _text(version, "Pin version")
    _digest(commit, "Pin commit", length=40)
    _digest(tree, "Pin tree", length=40)
    _digest(binding.producer_head, "Pin producer HEAD", length=40)
    _digest(binding.manifest_sha256, "Pin manifest digest")
    _digest(binding.closure_sha256, "Pin closure digest")
    for name in ("preflight_sha256", "release_sha256", "prechild_sha256", "terminal_sha256", "record_sha256", "index_sha256", "pin_schema_sha256"):
        _digest(getattr(binding, name), f"caller-bound {name}")
    _schema_bytes(binding, schema)
    checker = _pin_checker(binding.repo_root)
    effective = checker.effective_fields(schema)
    preflight_raw = _read_beneath(capture_root, "preflight.json", MAX_PLAN_BYTES, "Pin preflight")
    release_raw = _read_beneath(capture_root, "release.json", 64 * 1024, "Pin release")
    prechild_raw = _read_beneath(binding.run_dir, "prechild.json", MAX_PRECHILD_BYTES, "Pin prechild")
    terminal_raw = _read_beneath(binding.run_dir, "terminal.json", MAX_TERMINAL_BYTES, "Pin terminal")
    record_raw = _read_beneath(binding.run_dir, "record.json", MAX_RECORD_BYTES, "Pin record")
    index_raw = _read_beneath(binding.run_dir, "index.json", MAX_INDEX_BYTES, "Pin index")
    caller_hashes = {
        "preflight": (preflight_raw, binding.preflight_sha256),
        "release": (release_raw, binding.release_sha256),
        "prechild": (prechild_raw, binding.prechild_sha256),
        "terminal": (terminal_raw, binding.terminal_sha256),
        "record": (record_raw, binding.record_sha256),
        "index": (index_raw, binding.index_sha256),
    }
    for label, (raw, expected_hash) in caller_hashes.items():
        if _sha256(raw) != expected_hash:
            raise PinCaptureError(f"Pin {label} bytes differ from caller-bound digest")
    preflight = _parse_json(preflight_raw, cap=MAX_PLAN_BYTES, label="Pin preflight")
    release = _parse_json(release_raw, cap=64 * 1024, label="Pin release")
    prechild = _parse_json(prechild_raw, cap=MAX_PRECHILD_BYTES, label="Pin prechild")
    terminal = _parse_json(terminal_raw, cap=MAX_TERMINAL_BYTES, label="Pin terminal")
    record = _parse_json(record_raw, cap=MAX_RECORD_BYTES, label="Pin record")
    index = _parse_json(index_raw, cap=MAX_INDEX_BYTES, label="Pin index")
    return _PinEnvelopeDocuments(capture_root, version, commit, tree, effective, preflight, release, prechild,
                                 terminal, record, index)


def _validate_preflight_lineage(binding: PinCaptureBinding, source_keys: Mapping[tuple[str, int, str], Any],
                                source_bytes_total: int, docs: _PinEnvelopeDocuments) -> None:
    capture_root = docs.capture_root
    version, commit, tree = docs.version, docs.commit, docs.tree
    preflight, release, prechild = docs.preflight, docs.release, docs.prechild
    _expect(preflight, {
        "binary", "bounds", "build_evidence", "claim_boundary", "commands", "crystal_environment",
        "input_bindings", "input_bytes_total", "input_count", "input_snapshot_sha256", "lineage",
        "observer", "output_destinations", "paths", "pin", "plan_path", "private_directories",
        "purpose", "python", "python_caller_env", "repository", "runner", "runner_source",
        "schema", "source_roster", "status",
    }, "Pin preflight")
    if preflight["schema"] != CAPTURE_SCHEMA or preflight["status"] != "prepared_no_child":
        raise PinCaptureError("Pin preflight schema/status is unsupported")
    repository = _expect(preflight["repository"], {"git_head_metadata", "head_before", "root"}, "Pin repository binding")
    if repository != {"git_head_metadata": [str(binding.repo_root / ".git/HEAD")], "head_before": binding.producer_head, "root": str(binding.repo_root)}:
        raise PinCaptureError("Pin preflight producer repository binding differs")
    pin_doc = _expect(preflight["pin"], {
        "commit", "crystal_binary", "parser_acceptance", "source_files_bytes", "source_files_count",
        "source_files_sha256", "source_root", "source_symlink_directories", "source_symlink_directory_count",
        "tree", "version",
    }, "Pin preflight identity")
    if {k: pin_doc[k] for k in ("version", "commit", "tree")} != {"version": version, "commit": commit, "tree": tree}:
        raise PinCaptureError("Pin preflight Pin identity differs from caller-bound tuple")
    bounds = _expect(preflight["bounds"], {
        "child_seconds_max", "combined_raw_stdout_stderr_bytes", "index_bytes_max", "manifest_bytes_max",
        "post_reserve_seconds", "prechild_bytes_max", "projection_artifact_bytes_each",
        "projection_artifact_bytes_run", "record_bytes_max", "source_bytes_each", "source_bytes_total",
        "source_members", "whole_run_seconds",
    }, "Pin capture limits")
    expected_bounds = {
        "child_seconds_max": 115, "combined_raw_stdout_stderr_bytes": MAX_RAW_TOTAL,
        "index_bytes_max": MAX_INDEX_BYTES, "manifest_bytes_max": 1024 * 1024,
        "post_reserve_seconds": 5, "prechild_bytes_max": MAX_PRECHILD_BYTES,
        "projection_artifact_bytes_each": MAX_ARTIFACT_BYTES_EACH, "projection_artifact_bytes_run": MAX_ARTIFACT_BYTES_RUN,
        "record_bytes_max": MAX_RECORD_BYTES, "source_bytes_each": MAX_SOURCE_EACH,
        "source_bytes_total": MAX_SOURCE_TOTAL, "source_members": MAX_MEMBERS, "whole_run_seconds": 120,
    }
    if bounds != expected_bounds:
        raise PinCaptureError("Pin capture bounds differ from the reviewed limits")
    roster = _expect(preflight["source_roster"], {
        "limits", "manifest_closure_sha256", "manifest_path", "manifest_raw_sha256", "manifest_schema",
        "member_count", "members", "source_bytes_max", "source_bytes_total",
    }, "Pin historical source roster")
    roster_limits = _expect(
        roster["limits"],
        {"member_bytes_max", "members_max", "source_bytes_total_max"},
        "Pin historical source roster limits",
    )
    if roster_limits != {
        "member_bytes_max": MAX_SOURCE_EACH,
        "members_max": MAX_MEMBERS,
        "source_bytes_total_max": MAX_SOURCE_TOTAL,
    }:
        raise PinCaptureError("Pin historical source roster limits differ from the candidate source contract")
    if (
        roster["manifest_closure_sha256"] != binding.closure_sha256
        or roster["manifest_raw_sha256"] != binding.manifest_sha256
        or roster["member_count"] != len(source_keys)
        or roster["manifest_schema"] != "adamas-v2-static-literal-local-require-closure/v1"
    ):
        raise PinCaptureError("Pin source roster is not bound to its historical capture identity")
    roster_members = roster["members"]
    if type(roster_members) is not list or len(roster_members) != len(source_keys):
        raise PinCaptureError("Pin source roster has the wrong member count")
    historical_source_keys: list[tuple[str, int, str]] = []
    for order, source in enumerate(roster_members):
        source = _expect(source, {"bytes", "order", "path", "sha256"}, f"Pin source roster[{order}]")
        if _int(source["order"], "Pin source roster order", 0, MAX_MEMBERS - 1) != order:
            raise PinCaptureError("Pin source roster order is not contiguous")
        path = _text(source["path"], "Pin source path")
        if (
            not path.startswith("src/") or not path.endswith(".cr") or "\\" in path or "\x00" in path
            or any(part in {"", ".", ".."} for part in path.split("/"))
        ):
            raise PinCaptureError("Pin source roster path is not canonical")
        key = (path, _int(source["bytes"], "Pin source bytes", 0, MAX_SOURCE_EACH), _digest(source["sha256"], "Pin source SHA-256"))
        historical_source_keys.append(key)
    if set(historical_source_keys) != set(source_keys) or len(set(historical_source_keys)) != len(historical_source_keys):
        raise PinCaptureError("Pin historical source roster does not bijectively match caller source identities")
    historical_total = sum(key[1] for key in historical_source_keys)
    if (
        historical_total != source_bytes_total
        or _int(roster["source_bytes_max"], "Pin source roster maximum bytes", 0, MAX_SOURCE_EACH)
        != max(key[1] for key in historical_source_keys)
        or _int(roster["source_bytes_total"], "Pin source roster total bytes", 0, MAX_SOURCE_TOTAL)
        != historical_total
    ):
        raise PinCaptureError("Pin historical source byte total differs from caller source set")
    pin_ref = preflight["lineage"]
    pin_ref = _expect(pin_ref, {
        "build02_preflight_path", "build02_preflight_sha256", "build02_release_path", "build02_release_sha256",
        "build02_terminal_path", "build02_terminal_sha256", "manifest04_closure_sha256", "manifest04_path",
        "manifest04_raw_sha256", "prior_build01",
    }, "Pin capture lineage metadata")
    historical_manifest_path = _absolute_lexical_path(roster["manifest_path"], "Pin historical manifest path")
    if (
        pin_ref["manifest04_raw_sha256"] != binding.manifest_sha256
        or pin_ref["manifest04_closure_sha256"] != binding.closure_sha256
        or _absolute_lexical_path(pin_ref["manifest04_path"], "Pin lineage manifest04 path") != historical_manifest_path
    ):
        raise PinCaptureError("Pin capture is not bound to the historical manifest closure")
    paths = _expect(preflight["paths"], {
        "artifacts_dir", "index", "post_publication_failure", "prechild", "preflight_failure", "raw_dir",
        "record", "rows_dir", "run_dir", "terminal",
    }, "Pin capture paths")
    if paths != {
        "artifacts_dir": str(capture_root / "artifacts"), "index": str(binding.run_dir / "index.json"),
        "post_publication_failure": str(binding.run_dir / "post-publication-failure.json"),
        "prechild": str(binding.run_dir / "prechild.json"), "preflight_failure": str(binding.run_dir / "preflight-failure.json"),
        "raw_dir": str(capture_root / "raw"), "record": str(binding.run_dir / "record.json"),
        "rows_dir": str(capture_root / "rows"), "run_dir": str(binding.run_dir), "terminal": str(binding.run_dir / "terminal.json"),
    }:
        raise PinCaptureError("Pin preflight output paths do not match the supplied capture root")
    source_snapshot = preflight["input_bindings"]
    snapshot_bytes = _validate_input_snapshot(preflight)

    _expect(release, {
        "child_launched", "cwd", "input_bytes_total", "input_count", "input_snapshot_sha256", "launch_argv",
        "member_count", "output_destination_count", "preflight_bytes", "preflight_path", "preflight_sha256",
        "runner_bytes", "runner_path", "runner_sha256", "schema", "status",
    }, "Pin release")
    if (
        release["schema"] != RELEASE_SCHEMA or release["status"] != "prepared_no_child_review_required"
        or release["child_launched"] is not False or release["preflight_sha256"] != binding.preflight_sha256
        or release["preflight_path"] != str(capture_root / "preflight.json")
        or release["input_snapshot_sha256"] != preflight["input_snapshot_sha256"]
        or release["input_count"] != preflight["input_count"] or release["input_bytes_total"] != preflight["input_bytes_total"]
        or release["member_count"] != len(source_keys)
    ):
        raise PinCaptureError("Pin release does not bind the authenticated preflight")

    prechild = _expect(prechild, {
        "child_timeout_max_seconds", "combined_raw_output_cap_bytes", "crystal_environment", "cwd", "head_before",
        "input_bytes_total", "input_count", "input_snapshot_sha256", "inputs", "manifest_closure_sha256",
        "manifest_path", "manifest_raw_sha256", "member_artifact_cap_bytes", "member_count", "members",
        "plan_sha256", "post_reserve_seconds", "python_caller_env", "run_artifact_cap_bytes", "schema",
        "source_bytes_total", "status_policy", "whole_run_seconds",
    }, "Pin prechild")
    if (
        prechild["schema"] != PRECHILD_SCHEMA
        or prechild["status_policy"] != "parse_status and projection_status are recorded independently; no candidate parity is evaluated"
        or prechild["plan_sha256"] != binding.preflight_sha256 or prechild["head_before"] != binding.producer_head
        or prechild["manifest_raw_sha256"] != binding.manifest_sha256 or prechild["manifest_closure_sha256"] != binding.closure_sha256
        or prechild["member_count"] != len(source_keys) or prechild["input_count"] != preflight["input_count"]
        or prechild["input_bytes_total"] != preflight["input_bytes_total"]
        or prechild["input_snapshot_sha256"] != preflight["input_snapshot_sha256"]
        or prechild["inputs"] != source_snapshot or prechild["members"] != preflight["commands"]
        or prechild["manifest_path"] != historical_manifest_path or prechild["cwd"] != str(binding.repo_root)
        or prechild["whole_run_seconds"] != 120 or prechild["child_timeout_max_seconds"] != 115
        or prechild["post_reserve_seconds"] != 5 or prechild["combined_raw_output_cap_bytes"] != MAX_RAW_TOTAL
        or prechild["member_artifact_cap_bytes"] != MAX_ARTIFACT_BYTES_EACH
        or prechild["run_artifact_cap_bytes"] != MAX_ARTIFACT_BYTES_RUN
        or prechild["source_bytes_total"] != source_bytes_total
    ):
        raise PinCaptureError("Pin prechild limits, source roster, or historical binding differs")
    if preflight["input_count"] != len(source_snapshot) or preflight["input_bytes_total"] != snapshot_bytes:
        raise PinCaptureError("Pin preflight snapshot count or total is inconsistent")


def _validate_terminal_index(binding: PinCaptureBinding, source_keys: Mapping[tuple[str, int, str], Any],
                             docs: _PinEnvelopeDocuments) -> tuple[list[Any], list[Any]]:
    capture_root = docs.capture_root
    preflight, prechild = docs.preflight, docs.prechild
    record, terminal, index = docs.record, docs.terminal, docs.index
    _expect(record, {
        "artifact_bytes_total", "attempted_count", "child_launched_count", "child_timeout_max_seconds",
        "combined_raw_cap_bytes", "completed_artifact_count", "elapsed_before_record_seconds", "head_after",
        "head_before", "index_sha256", "input_count", "input_snapshot_sha256", "inputs_stable", "member_count",
        "plan_sha256", "post_reserve_seconds", "prechild_sha256", "raw_bytes_captured", "raw_bytes_observed",
        "schema", "status", "stop_reason", "unattempted_ordinals", "whole_run_seconds",
    }, "Pin record")
    _expect(terminal, {
        "artifact_bytes_total", "attempted_count", "child_launched_count", "completed_artifact_count",
        "elapsed_before_terminal_seconds", "head_after", "head_before", "index_sha256", "inputs_stable",
        "member_count", "plan_sha256", "prechild_sha256", "raw_bytes_captured", "raw_bytes_observed",
        "record_sha256", "schema", "status", "stop_reason", "success", "unattempted_ordinals",
        "within_deadline_before_terminal",
    }, "Pin terminal")
    if record["schema"] != RECORD_SCHEMA or terminal["schema"] != TERMINAL_SCHEMA:
        raise PinCaptureError("Pin record or terminal schema is unsupported")
    expected_record = {
        "head_before": binding.producer_head, "head_after": binding.producer_head,
        "plan_sha256": binding.preflight_sha256, "prechild_sha256": binding.prechild_sha256,
        "index_sha256": binding.index_sha256, "member_count": len(source_keys),
        "input_count": preflight["input_count"], "input_snapshot_sha256": preflight["input_snapshot_sha256"],
        "attempted_count": len(source_keys), "child_launched_count": len(source_keys),
        "completed_artifact_count": len(source_keys), "inputs_stable": True,
        "status": "all_members_captured", "stop_reason": None, "unattempted_ordinals": [],
    }
    for name, expected in expected_record.items():
        if record.get(name) != expected:
            raise PinCaptureError(f"Pin record field {name} differs from the authenticated full run")
    expected_terminal = {
        name: value for name, value in expected_record.items()
        if name not in {"input_count", "input_snapshot_sha256"}
    }
    for name, expected in expected_terminal.items():
        if terminal.get(name) != expected:
            raise PinCaptureError(f"Pin terminal field {name} differs from the authenticated full run")
    if (
        record["input_count"] != preflight["input_count"]
        or record["input_snapshot_sha256"] != preflight["input_snapshot_sha256"]
        or preflight["input_count"] != prechild["input_count"]
        or preflight["input_snapshot_sha256"] != prechild["input_snapshot_sha256"]
    ):
        raise PinCaptureError("Pin record input snapshot differs from preflight/prechild")
    if (
        record["whole_run_seconds"] != 120 or record["child_timeout_max_seconds"] != 115
        or record["post_reserve_seconds"] != 5 or record["combined_raw_cap_bytes"] != MAX_RAW_TOTAL
        or terminal["success"] is not True or terminal["within_deadline_before_terminal"] is not True
        or terminal["record_sha256"] != binding.record_sha256
    ):
        raise PinCaptureError("Pin record/terminal run policy or success binding differs")
    if terminal["raw_bytes_captured"] != record["raw_bytes_captured"] or terminal["raw_bytes_observed"] != record["raw_bytes_observed"]:
        raise PinCaptureError("Pin terminal raw byte totals differ from record")
    if terminal["artifact_bytes_total"] != record["artifact_bytes_total"]:
        raise PinCaptureError("Pin terminal artifact total differs from record")

    _expect(index, {
        "artifact_bytes_total", "attempted_count", "child_launched_count", "claim_boundary", "completed_artifact_count",
        "head_after", "head_before", "input_count", "input_snapshot_sha256", "inputs_stable", "manifest_closure_sha256",
        "manifest_raw_sha256", "member_count", "members", "parse_status_counts", "plan_sha256",
        "projection_status_counts", "raw_bytes_captured", "raw_bytes_observed", "schema", "stop_reason",
        "unattempted_ordinals",
    }, "Pin index")
    if index["schema"] != INDEX_SCHEMA:
        raise PinCaptureError("Pin index schema is unsupported")
    terminal_index_fields = (
        "artifact_bytes_total", "attempted_count", "child_launched_count", "completed_artifact_count",
        "head_after", "head_before", "inputs_stable", "member_count", "plan_sha256",
        "raw_bytes_captured", "raw_bytes_observed", "stop_reason", "unattempted_ordinals",
    )
    for field in terminal_index_fields:
        if index[field] != terminal[field]:
            raise PinCaptureError(f"Pin index field {field} differs from terminal")
    if (
        index["input_count"] != preflight["input_count"]
        or index["input_snapshot_sha256"] != preflight["input_snapshot_sha256"]
        or preflight["input_count"] != prechild["input_count"]
        or preflight["input_snapshot_sha256"] != prechild["input_snapshot_sha256"]
    ):
        raise PinCaptureError("Pin index input snapshot differs from preflight/prechild")
    if index["plan_sha256"] != binding.preflight_sha256 or index["manifest_raw_sha256"] != binding.manifest_sha256 or index["manifest_closure_sha256"] != binding.closure_sha256:
        raise PinCaptureError("Pin index historical manifest or preflight link differs")
    if index["claim_boundary"] != "Pin syntax-only parse/projection observations; no candidate parser parity, typechecking, compiler build, or runtime execution claim":
        raise PinCaptureError("Pin index claim boundary changed")
    command_rows = preflight["commands"]
    rows = index["members"]
    if type(command_rows) is not list or type(rows) is not list or len(rows) != len(source_keys) or len(command_rows) != len(rows):
        raise PinCaptureError("Pin index does not contain the exact bounded member count")

    # The capture envelope must contain only the declared row artifacts/receipts/streams.
    _require_names(capture_root / "artifacts", {f"{i:03d}-pin-full-ast.json" for i in range(1, len(rows) + 1)})
    _require_names(capture_root / "rows", {f"{i:03d}-member.json" for i in range(1, len(rows) + 1)})
    _require_names(capture_root / "raw", {f"{i:03d}-{kind}.raw" for i in range(1, len(rows) + 1) for kind in ("stdout", "stderr")})
    _require_names(binding.run_dir, {"prechild.json", "terminal.json", "record.json", "index.json"})
    return rows, command_rows


def _authenticate_member_rows(binding: PinCaptureBinding, source_keys: Mapping[tuple[str, int, str], Any],
                              source_bytes_total: int, schema: dict[str, Any], issue_type: type,
                              docs: _PinEnvelopeDocuments, rows: list[Any], command_rows: list[Any]) -> PinCapture:
    capture_root = docs.capture_root
    version, commit, tree = docs.version, docs.commit, docs.tree
    effective = docs.effective
    preflight, prechild = docs.preflight, docs.prechild
    record, terminal, index = docs.record, docs.terminal, docs.index
    # The capture index emits the full closed status vocabulary, including
    # zero-count statuses. Preserve that wire shape when recomputing counts.
    parse_counts: dict[str, int] = {status: 0 for status in _PIN_PARSE_STATUS_KEYS}
    projection_counts: dict[str, int] = {
        status: 0 for status in _PIN_PROJECTION_STATUS_KEYS
    }
    expectations: dict[Any, _PinExpectation] = {}
    row_refs: dict[Any, Any] = {}
    raw_total = 0
    artifact_total = 0
    from_rows = _load_fixed("_adamas_source_closure_batch_rows", binding.repo_root / "tools/candidate/source_closure_ast_comparison/batch_rows.py")
    for ordinal, (row_value, command_value) in enumerate(zip(rows, command_rows, strict=True), start=1):
        row = _expect(row_value, {
            "artifact_bytes", "artifact_schema", "artifact_sha256", "artifact_status", "child_launched",
            "launch_attempted", "logical_path", "ordinal", "parse_status", "pin", "projection_status",
            "row_receipt_sha256", "run_raw_result", "schema_map_sha256", "source_bytes", "source_sha256",
            "status", "stderr_sha256", "stdout_sha256", "terminal_artifact_bytes", "terminal_artifact_sha256",
            "terminal_source_binding_match", "terminal_source_bytes", "terminal_source_sha256",
        }, f"Pin index member[{ordinal}]")
        command = _expect(command_value, {
            "argv", "artifact_path", "expected_source_bytes", "expected_source_sha256", "logical_path", "ordinal",
            "pin_commit", "pin_tree", "pin_version", "row_receipt_path", "schema_map_sha256", "source_binding",
            "source_path", "stderr_path", "stdout_path",
        }, f"Pin preflight command[{ordinal}]")
        if (
            _int(row["ordinal"], f"Pin index member[{ordinal}].ordinal", ordinal, ordinal) != ordinal
            or _int(command["ordinal"], f"Pin preflight command[{ordinal}].ordinal", ordinal, ordinal) != ordinal
        ):
            raise PinCaptureError("Pin index/preflight ordinals are not contiguous")
        key_tuple = (row["logical_path"], row["source_bytes"], row["source_sha256"])
        if key_tuple not in source_keys:
            raise PinCaptureError("Pin index source identity is outside caller's verified manifest")
        key = source_keys[key_tuple]
        if key in row_refs:
            raise PinCaptureError("Pin index contains a duplicate source identity")
        if (
            type(row["source_bytes"]) is not int or not 0 <= row["source_bytes"] <= MAX_SOURCE_EACH
            or _digest(row["source_sha256"], "Pin row source SHA-256") != key.source_sha256
            or row["logical_path"] != key.path or row["source_bytes"] != key.source_bytes
            or row["status"] != "captured" or row["artifact_status"] != "written"
            or row["launch_attempted"] is not True or row["child_launched"] is not True
            or row["pin"] != {"version": version, "commit": commit, "tree": tree}
            or row["schema_map_sha256"] != binding.pin_schema_sha256
            or row["artifact_schema"] != ARTIFACT_SCHEMA
            or row["terminal_source_binding_match"] is not True
            or row["terminal_source_bytes"] != key.source_bytes or row["terminal_source_sha256"] != key.source_sha256
        ):
            raise PinCaptureError("Pin index row status/profile/source binding is not admitted")
        parse_status = _text(row["parse_status"], "Pin parse status")
        projection_status = _text(row["projection_status"], "Pin projection status")
        if parse_status not in _PIN_PARSE_STATUS_KEYS or projection_status not in _PIN_PROJECTION_STATUS_KEYS:
            raise PinCaptureError("Pin index has an unknown parse or projection status")
        if parse_status == "rejected" and projection_status != "not_attempted":
            raise PinCaptureError("Pin projection cannot run after parse rejection")
        parse_counts[parse_status] = parse_counts.get(parse_status, 0) + 1
        projection_counts[projection_status] = projection_counts.get(projection_status, 0) + 1
        artifact_name = f"{ordinal:03d}-pin-full-ast.json"
        receipt_name = f"{ordinal:03d}-member.json"
        stdout_name = f"{ordinal:03d}-stdout.raw"
        stderr_name = f"{ordinal:03d}-stderr.raw"
        artifact_rel = f"artifacts/{artifact_name}"
        receipt_rel = f"rows/{receipt_name}"
        stdout_rel = f"raw/{stdout_name}"
        stderr_rel = f"raw/{stderr_name}"
        expected_paths = {
            "artifact_path": str(capture_root / artifact_rel), "row_receipt_path": str(capture_root / receipt_rel),
            "stdout_path": str(capture_root / stdout_rel), "stderr_path": str(capture_root / stderr_rel),
            "source_path": str(binding.repo_root / key.path),
        }
        source_binding = _expect(command["source_binding"], {"bytes", "kind", "path", "sha256"}, "Pin command source binding")
        if (
            command["logical_path"] != key.path or command["expected_source_bytes"] != key.source_bytes
            or command["expected_source_sha256"] != key.source_sha256 or command["schema_map_sha256"] != binding.pin_schema_sha256
            or command["pin_version"] != version or command["pin_commit"] != commit or command["pin_tree"] != tree
            or source_binding != {"bytes": key.source_bytes, "kind": "regular", "path": str(binding.repo_root / key.path), "sha256": key.source_sha256}
            or any(command[name] != expected for name, expected in expected_paths.items())
        ):
            raise PinCaptureError("Pin preflight command row does not bind its source and deterministic outputs")
        expected_argv = [
            preflight["binary"]["path"], str(binding.repo_root / key.path), key.path, str(key.source_bytes),
            key.source_sha256, str(capture_root / artifact_rel),
        ]
        if command["argv"] != expected_argv:
            raise PinCaptureError("Pin command argv differs from the authenticated source and artifact binding")
        run_result = _expect(row["run_raw_result"], {
            "child_timeout_seconds", "elapsed_seconds", "exit_code", "launch_error", "launch_skipped",
            "output_limit_exceeded", "timed_out", "whole_timeout",
        }, "Pin run_raw result")
        if (
            run_result["exit_code"] != 0 or run_result["launch_error"] is not None or run_result["launch_skipped"] is not None
            or run_result["output_limit_exceeded"] is not False or run_result["timed_out"] is not False
            or run_result["whole_timeout"] is not False
        ):
            raise PinCaptureError("Pin member did not complete within its recorded process bounds")
        _validate_run_raw_numbers(run_result, "Pin index run_raw result")
        artifact_bytes = _int(row["artifact_bytes"], "Pin artifact byte count", 1, MAX_ARTIFACT_BYTES_EACH)
        artifact_digest = _digest(row["artifact_sha256"], "Pin artifact digest")
        receipt_digest = _digest(row["row_receipt_sha256"], "Pin row receipt digest")
        if (
            row["terminal_artifact_bytes"] != artifact_bytes or row["terminal_artifact_sha256"] != artifact_digest
            or _int(row["terminal_source_bytes"], "terminal source byte count") != key.source_bytes
            or row["terminal_source_sha256"] != key.source_sha256
        ):
            raise PinCaptureError("Pin terminal row binding differs from artifact/source row")
        artifact_total += artifact_bytes
        if artifact_total > MAX_ARTIFACT_BYTES_RUN:
            raise PinCaptureError("Pin artifacts exceed the aggregate run cap")
        receipt_raw = _read_beneath(capture_root, receipt_rel, MAX_RECEIPT_BYTES, "Pin row receipt")
        if _sha256(receipt_raw) != receipt_digest:
            raise PinCaptureError("Pin row receipt digest differs from authenticated index")
        receipt = _parse_json(receipt_raw, cap=MAX_RECEIPT_BYTES, label="Pin row receipt")
        _expect(receipt, {"member", "plan_sha256", "schema"}, "Pin row receipt")
        if receipt["schema"] != RECEIPT_SCHEMA or receipt["plan_sha256"] != binding.preflight_sha256:
            raise PinCaptureError("Pin row receipt schema/plan binding differs")
        receipt_member = _expect(receipt["member"], {
            "argv", "artifact_bytes", "artifact_path", "artifact_schema", "artifact_sha256", "artifact_status",
            "child_launched", "diagnostic", "elapsed_seconds", "launch_attempted", "logical_path", "ordinal",
            "parse_status", "projection_status", "raw_capture_complete", "raw_output_bytes_observed",
            "raw_stderr_bytes", "raw_stderr_sha256", "raw_stdout_bytes", "raw_stdout_sha256", "run_raw_result",
            "schema_map_sha256", "source_bytes", "source_sha256", "source_stable_during_child", "status",
            "stderr_path", "stdout_path", "terminal_artifact_bytes", "terminal_artifact_sha256",
            "terminal_diagnostic", "terminal_source_binding_match", "terminal_source_bytes", "terminal_source_sha256",
        }, "Pin receipt member")
        _validate_receipt_row(receipt_member, row, command, expected_paths, binding)
        stdout = _read_beneath(capture_root, stdout_rel, MAX_RAW_TOTAL, "Pin stdout")
        stderr = _read_beneath(capture_root, stderr_rel, MAX_RAW_TOTAL, "Pin stderr")
        raw_total += len(stdout) + len(stderr)
        if raw_total > MAX_RAW_TOTAL:
            raise PinCaptureError("Pin combined stdout/stderr exceeds the aggregate raw-output cap")
        if (
            len(stdout) != receipt_member["raw_stdout_bytes"] or _sha256(stdout) != receipt_member["raw_stdout_sha256"]
            or len(stderr) != receipt_member["raw_stderr_bytes"] or _sha256(stderr) != receipt_member["raw_stderr_sha256"]
        ):
            raise PinCaptureError("Pin row raw stream bytes differ from row receipt")
        terminal_line = _parse_json(stdout, cap=MAX_RAW_TOTAL, label="Pin child stdout terminal")
        _expect(terminal_line, {
            "schema", "source_path", "source_bytes", "source_sha256", "parse_status", "projection_status",
            "artifact_status", "artifact_path", "artifact_bytes", "artifact_sha256",
        }, "Pin child stdout terminal")
        if terminal_line != _stdout_record(receipt_member):
            raise PinCaptureError("Pin child stdout terminal disagrees with row receipt")
        expectation = _PinExpectation(
            key=key,
            ordinal=ordinal,
            artifact_status=row["artifact_status"],
            parse_status=parse_status,
            projection_status=projection_status,
            artifact_bytes=artifact_bytes,
            artifact_sha256=artifact_digest,
            receipt_sha256=receipt_digest,
            receipt_path=receipt_rel,
            stdout_path=stdout_rel,
            stderr_path=stderr_rel,
            artifact_path=artifact_rel,
            row=MappingProxyType(dict(receipt_member)),
        )
        # Validate the artifact envelope and graph now, then drop the graph before the next row.
        artifact_tree = _validate_artifact_envelope(binding, expectation, schema, effective, issue_type)
        if artifact_tree is not None:
            del artifact_tree
        unavailable = _unavailable_issue(expectation, issue_type, receipt_member["diagnostic"])
        parse_issue = unavailable if parse_status != "accepted" else None
        projection_issue = unavailable if parse_status == "accepted" and projection_status != "projected" else None
        unavailable_issue = unavailable if parse_status != "accepted" or projection_status != "projected" else None
        tree_available = parse_status == "accepted" and projection_status == "projected"
        row_ref = from_rows.PinRowRef(
            key=key, ordinal=ordinal, status=row["status"], artifact_status=row["artifact_status"],
            parse_status=parse_status, parse_issue=parse_issue, projection_status=projection_status,
            projection_issue=projection_issue, artifact_bytes=artifact_bytes, artifact_sha256=artifact_digest,
            receipt_sha256=receipt_digest, tree_available=tree_available,
            unavailable_issue=None if tree_available else unavailable_issue,
        )
        expectations[key] = expectation
        row_refs[key] = row_ref
    row_source_keys = {
        (key.path, key.source_bytes, key.source_sha256)
        for key in row_refs
    }
    if (
        len(row_source_keys) != len(row_refs)
        or len(row_refs) != len(rows)
        or row_source_keys != set(source_keys)
    ):
        raise PinCaptureError("Pin capture rows are not a bijection over the caller source keys")
    _validate_status_counts(index["parse_status_counts"], parse_counts, _PIN_PARSE_STATUS_KEYS,
                            len(rows), "parse_status_counts")
    _validate_status_counts(index["projection_status_counts"], projection_counts, _PIN_PROJECTION_STATUS_KEYS,
                            len(rows), "projection_status_counts")
    if artifact_total != index["artifact_bytes_total"] or artifact_total != record["artifact_bytes_total"] or artifact_total != terminal["artifact_bytes_total"]:
        raise PinCaptureError("Pin artifact total differs across capture envelope")
    if raw_total != terminal["raw_bytes_captured"] or raw_total != terminal["raw_bytes_observed"]:
        raise PinCaptureError("Pin raw stream total differs from terminal receipt")
    return PinCapture(binding, row_refs, schema, effective, expectations, issue_type)


def _validate_envelope(binding: PinCaptureBinding, source_keys: Mapping[tuple[str, int, str], Any],
                       source_bytes_total: int, schema: dict[str, Any], issue_type: type) -> PinCapture:
    docs = _read_bound_capture_documents(binding, schema)
    _validate_preflight_lineage(binding, source_keys, source_bytes_total, docs)
    rows, command_rows = _validate_terminal_index(binding, source_keys, docs)
    return _authenticate_member_rows(binding, source_keys, source_bytes_total, schema, issue_type,
                                     docs, rows, command_rows)

def _validate_receipt_row(receipt: dict[str, Any], index: Mapping[str, Any], command: Mapping[str, Any],
                          paths: Mapping[str, str], binding: PinCaptureBinding) -> None:
    _int(receipt["ordinal"], "Pin receipt ordinal", 1, MAX_MEMBERS)
    _int(index["ordinal"], "Pin index ordinal", 1, MAX_MEMBERS)
    _int(command["ordinal"], "Pin preflight command ordinal", 1, MAX_MEMBERS)
    copy_fields = (
        "artifact_bytes", "artifact_schema", "artifact_sha256", "artifact_status", "child_launched",
        "launch_attempted", "logical_path", "ordinal", "parse_status", "projection_status",
        "schema_map_sha256", "source_bytes", "source_sha256", "status", "terminal_artifact_bytes",
        "terminal_artifact_sha256", "terminal_source_binding_match", "terminal_source_bytes", "terminal_source_sha256",
    )
    for field in copy_fields:
        if receipt[field] != index[field]:
            raise PinCaptureError(f"Pin row receipt {field} differs from index row")
    index_run = _expect(index["run_raw_result"], {
        "child_timeout_seconds", "elapsed_seconds", "exit_code", "launch_error", "launch_skipped",
        "output_limit_exceeded", "timed_out", "whole_timeout",
    }, "Pin index run_raw result")
    receipt_run = _expect(receipt["run_raw_result"], {
        "child_timeout_seconds", "elapsed_seconds", "exit_code", "output_limit_exceeded",
        "timed_out", "total_output_bytes_observed", "whole_timeout",
    }, "Pin receipt run_raw result")
    _validate_run_raw_numbers(index_run, "Pin index run_raw result")
    _validate_run_raw_numbers(receipt_run, "Pin receipt run_raw result", receipt=True)
    for field in (
        "child_timeout_seconds", "elapsed_seconds", "exit_code", "output_limit_exceeded", "timed_out", "whole_timeout"
    ):
        if receipt_run[field] != index_run[field]:
            raise PinCaptureError(f"Pin receipt run_raw_result.{field} differs from the index")
    if (
        receipt["argv"] != command["argv"] or receipt["artifact_path"] != paths["artifact_path"]
        or receipt["stdout_path"] != paths["stdout_path"] or receipt["stderr_path"] != paths["stderr_path"]
        or receipt["artifact_status"] != "written" or receipt["status"] != "captured"
        or receipt["launch_attempted"] is not True or receipt["child_launched"] is not True
        or receipt["source_stable_during_child"] is not True or receipt["raw_capture_complete"] is not True
        or receipt["terminal_diagnostic"] != receipt["diagnostic"]
    ):
        raise PinCaptureError("Pin row receipt does not prove a stable complete child capture")
    raw_stdout = _int(receipt["raw_stdout_bytes"], "Pin stdout byte count", 1, MAX_RAW_TOTAL)
    raw_stderr = _int(receipt["raw_stderr_bytes"], "Pin stderr byte count", 0, MAX_RAW_TOTAL)
    if receipt["raw_output_bytes_observed"] != raw_stdout + raw_stderr or receipt_run["total_output_bytes_observed"] != raw_stdout + raw_stderr:
        raise PinCaptureError("Pin row raw output byte counts are inconsistent")
    _digest(receipt["raw_stdout_sha256"], "Pin stdout digest")
    _digest(receipt["raw_stderr_sha256"], "Pin stderr digest")
    if receipt_run["exit_code"] != 0 or receipt_run["timed_out"] is not False or receipt_run["whole_timeout"] is not False or receipt_run["output_limit_exceeded"] is not False:
        raise PinCaptureError("Pin row receipt records an unsuccessful child")
    if receipt["schema_map_sha256"] != binding.pin_schema_sha256:
        raise PinCaptureError("Pin row receipt schema-map digest differs")


def _validate_artifact_document(binding: PinCaptureBinding, expected: _PinExpectation, raw: bytes,
                                schema: dict[str, Any], effective: Any) -> dict[str, Any] | None:
    """Apply one artifact/profile/tree policy to both auth and materialization."""
    key = expected.key
    if type(raw) is not bytes or len(raw) != expected.artifact_bytes or _sha256(raw) != expected.artifact_sha256:
        raise PinCaptureError("Pin artifact length or digest differs from its authenticated row")
    artifact = _parse_json(raw, cap=MAX_ARTIFACT_BYTES_EACH, label="Pin AST artifact")
    _expect(artifact, {
        "schema", "pin", "schema_map_sha256", "source", "parser_configuration", "parse_status",
        "projection_status", "diagnostic", "tree",
    }, "Pin AST artifact")
    expected_pin = {"version": binding.pin[0], "commit": binding.pin[1], "tree": binding.pin[2]}
    source = _expect(artifact["source"], {"path", "bytes", "sha256"}, "Pin artifact source")
    _text(source["path"], "Pin artifact source path")
    _int(source["bytes"], "Pin artifact source byte count", 0, MAX_SOURCE_EACH)
    _digest(source["sha256"], "Pin artifact source digest")
    profile = _expect(artifact["parser_configuration"], {
        "constructor", "filename", "parse", "wants_doc", "typechecking", "macro_expansion",
    }, "Pin parser configuration")
    expected_profile = {
        "constructor": "Crystal::Parser.new(source, nil, [Set(String).new])", "filename": key.path,
        "parse": "parser.parse", "wants_doc": False, "typechecking": False, "macro_expansion": False,
    }
    for field in ("wants_doc", "typechecking", "macro_expansion"):
        if type(profile[field]) is not bool or profile[field] is not False:
            raise PinCaptureError(f"Pin parser configuration {field} must be the exact false boolean")
    if (
        artifact["schema"] != ARTIFACT_SCHEMA or artifact["pin"] != expected_pin
        or artifact["schema_map_sha256"] != binding.pin_schema_sha256
        or source != {"path": key.path, "bytes": key.source_bytes, "sha256": key.source_sha256}
        or artifact["parse_status"] != expected.parse_status or artifact["projection_status"] != expected.projection_status
        or profile != expected_profile
    ):
        raise PinCaptureError("Pin artifact source/profile/schema/status differs from its authenticated receipt")
    diagnostic = artifact["diagnostic"]
    if diagnostic is not None:
        _expect(diagnostic, {"kind", "message", "line", "column", "size"}, "Pin diagnostic")
        _text(diagnostic["kind"], "Pin diagnostic kind")
        _text(diagnostic["message"], "Pin diagnostic message", empty=True)
        for field in ("line", "column", "size"):
            if diagnostic[field] is not None:
                _int(diagnostic[field], f"Pin diagnostic {field}")
    if diagnostic != expected.row["diagnostic"] or diagnostic != expected.row["terminal_diagnostic"]:
        raise PinCaptureError("Pin artifact diagnostic differs from receipt/terminal")
    complete = expected.parse_status == "accepted" and expected.projection_status == "projected"
    tree_value = artifact["tree"]
    if complete:
        if diagnostic is not None or type(tree_value) is not dict or not tree_value.get("objects"):
            raise PinCaptureError("accepted/projected Pin artifact must contain a nonempty tree and no diagnostic")
        try:
            checker = _pin_checker(binding.repo_root)
            # validate_ref in this fixed checker uses the schema module global;
            # bind it explicitly so authentication does not depend on compare.py
            # having initialized the checker first.
            checker.SCHEMA = schema
            checker.validate_wire(tree_value, schema, effective)
        except Exception as exc:
            raise PinCaptureError(f"Pin AST graph failed existing graph validator: {exc}") from exc
        return tree_value
    if tree_value is not None or diagnostic is None:
        raise PinCaptureError("non-complete Pin artifact must have a typed diagnostic and no tree")
    return None


def _validate_artifact_envelope(binding: PinCaptureBinding, expected: _PinExpectation,
                                schema: dict[str, Any], effective: Any, issue_type: type) -> dict[str, Any] | None:
    """Read one bounded artifact and apply the shared authenticated policy."""
    if expected.artifact_path is None:
        if expected.artifact_status == "written":
            raise PinCaptureError("written Pin row has no artifact path")
        return None
    raw = _read_beneath(binding.run_dir.parent, expected.artifact_path, MAX_ARTIFACT_BYTES_EACH, "Pin artifact")
    tree = _validate_artifact_document(binding, expected, raw, schema, effective)
    return tree


def _require_names(path: Path, expected: set[str]) -> None:
    # Use a no-follow directory fd so an attacker cannot replace the roster with a symlink.
    if not path.is_absolute() or Path(os.path.normpath(str(path))) != path:
        raise PinCaptureError("Pin capture subdirectory path is not canonical")
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    directory = getattr(os, "O_DIRECTORY", 0)
    if not (nofollow and directory):
        raise PinCaptureError("platform lacks no-follow directory opens")
    fd = -1
    try:
        fd = os.open("/", os.O_RDONLY | directory | nofollow | getattr(os, "O_CLOEXEC", 0))
        for component in path.parts[1:]:
            if component in {"", ".", ".."}:
                raise PinCaptureError("Pin capture directory has an unsafe component")
            next_fd = os.open(component, os.O_RDONLY | directory | nofollow | getattr(os, "O_CLOEXEC", 0), dir_fd=fd)
            os.close(fd)
            fd = next_fd
        actual = set(os.listdir(fd))
        if actual != expected:
            raise PinCaptureError(f"Pin capture directory roster differs (missing={sorted(expected-actual)[:3]}, extra={sorted(actual-expected)[:3]})")
    except PinCaptureError:
        raise
    except OSError as exc:
        raise PinCaptureError(f"cannot inspect Pin capture directory without following links: {exc}") from exc
    finally:
        if fd >= 0:
            os.close(fd)


def authenticate_pin_capture(binding: PinCaptureBinding, source_rows: Sequence[Any], pin_schema: dict[str, Any]) -> PinCapture:
    """Authenticate one caller-bound Pin run against source keys and schema."""
    source_keys, total = _require_source_rows(source_rows)
    rows_module = _load_fixed("_adamas_source_closure_batch_rows", binding.repo_root / "tools/candidate/source_closure_ast_comparison/batch_rows.py")
    issue_type = rows_module.CapturedIssue
    return _validate_envelope(binding, source_keys, total, pin_schema, issue_type)
