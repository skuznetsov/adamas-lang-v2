"""Authenticate the bounded candidate/Pin source-closure matrix inputs.

This module owns source-manifest lineage, candidate capture identity, row-key
pairing, and the one-pair materializer. Pin envelope and receipt policy lives
only in :mod:`pin_capture`; candidate artifact and run policy lives only in the
candidate wire validator. No candidate or Pin AST graph is retained here.
"""

from __future__ import annotations

from dataclasses import dataclass
import copy
import hashlib
import importlib.util
import json
import math
import os
from pathlib import Path
import re
import stat
import sys
from types import ModuleType
from typing import Any


EXPECTED_MEMBER_COUNT = 105
MAX_LINEAGE_BYTES = 64 * 1024
MAX_CANDIDATE_RECORD_BYTES = 8 * 1024 * 1024
MAX_CANDIDATE_ARTIFACT_BYTES = 16 * 1024 * 1024
MAX_CANDIDATE_SCHEMA_BYTES = 256 * 1024
MAX_SOURCE_BYTES_EACH = 64 * 1024
MAX_SOURCE_BYTES_TOTAL = 2 * 1024 * 1024
LINEAGE_V1_SCHEMA = "adamas-v2-source-closure-all105-lineage/v1"
LINEAGE_V2_SCHEMA = "adamas-v2-source-closure-all105-lineage/v2"
_HEX64 = re.compile(r"[0-9a-f]{64}\Z")
_HEX40 = re.compile(r"[0-9a-f]{40}\Z")

_ROWS_ALIAS = "_adamas_source_closure_batch_rows"
_ROWS_PACKAGE = "tools.candidate.source_closure_ast_comparison.batch_rows"
_PIN_ALIAS = "_adamas_source_closure_pin_capture"
_PIN_PACKAGE = "tools.candidate.source_closure_ast_comparison.pin_capture"


class BatchInputError(ValueError):
    """A source, capture, envelope, or pairing binding is not authenticated."""


@dataclass(frozen=True, slots=True)
class BatchInputBinding:
    """Caller-bound identities for the current roster and both observations."""

    repo_root: Path
    current_manifest_path: Path
    current_manifest_sha256: str
    current_closure_sha256: str
    current_head: str
    lineage_receipt_path: Path
    lineage_sha256: str
    historical_manifest_path: Path
    historical_manifest_sha256: str
    historical_closure_sha256: str
    historical_head: str
    candidate_run_dir: Path
    candidate_view_sha256: str
    candidate_index_sha256: str
    candidate_record_sha256: str
    pin: tuple[str, str, str]
    pin_capture_binding: Any
    candidate_schema_id: str = "adamas-v2-candidate-syntax-graph/v4"
    named_call_arguments_schema: str | None = None


def _sha256(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def _digest(value: Any, label: str, *, length: int = 64) -> str:
    pattern = _HEX64 if length == 64 else _HEX40
    if type(value) is not str or pattern.fullmatch(value) is None:
        raise BatchInputError(f"{label} is not lowercase hexadecimal SHA-256/commit text")
    return value


def _strict_bool(value: Any, expected: bool, label: str) -> None:
    if type(value) is not bool or value is not expected:
        raise BatchInputError(f"{label} must be the exact boolean {expected}")


def _expect_object(value: Any, keys: set[str], label: str) -> dict[str, Any]:
    if type(value) is not dict or set(value) != keys:
        missing = sorted(keys - set(value)) if type(value) is dict else sorted(keys)
        extra = sorted(set(value) - keys) if type(value) is dict else []
        raise BatchInputError(f"{label} fields differ (missing={missing}, extra={extra})")
    return value


def _canonical_details(value: Any) -> str:
    try:
        return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False, allow_nan=False)
    except (TypeError, ValueError, UnicodeEncodeError) as exc:
        raise BatchInputError(f"captured issue details are not canonical JSON data: {exc}") from exc


def _canonical_absolute(path: Any, label: str) -> Path:
    if not isinstance(path, Path) or not path.is_absolute() or Path(os.path.normpath(str(path))) != path:
        raise BatchInputError(f"{label} must be a canonical absolute Path")
    return path


def _read_absolute_regular(path: Path, cap: int, label: str) -> bytes:
    """Read one stable bounded regular file without following any path link."""
    _canonical_absolute(path, label)
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    directory = getattr(os, "O_DIRECTORY", 0)
    nonblocking = getattr(os, "O_NONBLOCK", 0)
    if not (nofollow and directory and nonblocking) or type(cap) is not int or cap <= 0:
        raise BatchInputError("platform lacks bounded no-follow file primitives")
    fd = file_fd = -1
    try:
        fd = os.open("/", os.O_RDONLY | directory | nofollow | getattr(os, "O_CLOEXEC", 0))
        for component in path.parts[1:-1]:
            if component in {"", ".", ".."}:
                raise BatchInputError(f"{label} path has an unsafe component")
            next_fd = os.open(
                component,
                os.O_RDONLY | directory | nofollow | getattr(os, "O_CLOEXEC", 0),
                dir_fd=fd,
            )
            os.close(fd)
            fd = next_fd
        if path.name in {"", ".", ".."}:
            raise BatchInputError(f"{label} path has an unsafe basename")
        file_fd = os.open(
            path.name,
            os.O_RDONLY | nofollow | nonblocking | getattr(os, "O_CLOEXEC", 0),
            dir_fd=fd,
        )
        before = os.fstat(file_fd)
        if not stat.S_ISREG(before.st_mode) or before.st_size < 0 or before.st_size > cap:
            raise BatchInputError(f"{label} is not a bounded regular nonsymlink file")
        chunks: list[bytes] = []
        total = 0
        while True:
            part = os.read(file_fd, min(65536, cap + 1 - total))
            if not part:
                break
            total += len(part)
            if total > cap:
                raise BatchInputError(f"{label} exceeded its byte cap")
            chunks.append(part)
        after = os.fstat(file_fd)
        identity = lambda row: (row.st_dev, row.st_ino, row.st_size, row.st_mtime_ns, row.st_ctime_ns)
        if identity(before) != identity(after) or total != before.st_size:
            raise BatchInputError(f"{label} changed while it was read")
        return b"".join(chunks)
    except BatchInputError:
        raise
    except OSError as exc:
        raise BatchInputError(f"cannot read {label} without following links: {exc}") from exc
    finally:
        if file_fd >= 0:
            os.close(file_fd)
        if fd >= 0:
            os.close(fd)


def _read_beneath(root: Path, relative: str, cap: int, label: str) -> bytes:
    if type(relative) is not str or relative.startswith("/") or "\\" in relative or "\x00" in relative:
        raise BatchInputError(f"{label} path is not a normalized relative path")
    components = relative.split("/")
    if any(component in {"", ".", ".."} for component in components):
        raise BatchInputError(f"{label} path contains an unsafe component")
    _canonical_absolute(root, "repository/source root")
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    directory = getattr(os, "O_DIRECTORY", 0)
    nonblocking = getattr(os, "O_NONBLOCK", 0)
    if not (nofollow and directory and nonblocking) or type(cap) is not int or cap <= 0:
        raise BatchInputError("platform lacks bounded no-follow file primitives")
    fd = file_fd = -1
    try:
        fd = os.open("/", os.O_RDONLY | directory | nofollow | getattr(os, "O_CLOEXEC", 0))
        for component in root.parts[1:] + tuple(components[:-1]):
            if component in {"", ".", ".."}:
                raise BatchInputError(f"{label} parent has an unsafe component")
            next_fd = os.open(
                component,
                os.O_RDONLY | directory | nofollow | getattr(os, "O_CLOEXEC", 0),
                dir_fd=fd,
            )
            os.close(fd)
            fd = next_fd
        file_fd = os.open(
            components[-1],
            os.O_RDONLY | nofollow | nonblocking | getattr(os, "O_CLOEXEC", 0),
            dir_fd=fd,
        )
        before = os.fstat(file_fd)
        if not stat.S_ISREG(before.st_mode) or before.st_size < 0 or before.st_size > cap:
            raise BatchInputError(f"{label} is not a bounded regular nonsymlink file")
        chunks: list[bytes] = []
        total = 0
        while True:
            part = os.read(file_fd, min(65536, cap + 1 - total))
            if not part:
                break
            total += len(part)
            if total > cap:
                raise BatchInputError(f"{label} exceeded its byte cap")
            chunks.append(part)
        after = os.fstat(file_fd)
        identity = lambda row: (row.st_dev, row.st_ino, row.st_size, row.st_mtime_ns, row.st_ctime_ns)
        if identity(before) != identity(after) or total != before.st_size:
            raise BatchInputError(f"{label} changed while it was read")
        return b"".join(chunks)
    except BatchInputError:
        raise
    except OSError as exc:
        raise BatchInputError(f"cannot read {label} beneath its root: {exc}") from exc
    finally:
        if file_fd >= 0:
            os.close(file_fd)
        if fd >= 0:
            os.close(fd)


def _bind_module_names(module: ModuleType, alias: str, package_name: str, path: Path) -> ModuleType:
    expected_path = path.resolve(strict=True)
    actual_path = getattr(module, "__file__", None)
    if type(actual_path) is not str or Path(actual_path).resolve(strict=True) != expected_path:
        raise BatchInputError(f"fixed module {alias} points at a different file")
    for name in (alias, package_name):
        existing = sys.modules.get(name)
        if existing is not None and existing is not module:
            raise BatchInputError(f"fixed module {alias} has two loaded identities")
    parent_name, _, child_name = package_name.rpartition(".")
    parent = sys.modules.get(parent_name)
    if parent is not None:
        child = getattr(parent, child_name, None)
        if child is not None and child is not module:
            raise BatchInputError(f"fixed package attribute {package_name} has a different identity")
    sys.modules[alias] = module
    sys.modules[package_name] = module
    if parent is not None:
        setattr(parent, child_name, module)
    return module


def _load_module(alias: str, path: Path, *, package_name: str | None = None) -> ModuleType:
    _canonical_absolute(path, f"fixed module {alias}")
    if path.is_symlink() or path.resolve(strict=True) != path:
        raise BatchInputError(f"fixed module {alias} path is symlinked or noncanonical")
    names = (alias,) if package_name is None else (alias, package_name)
    loaded = [sys.modules.get(name) for name in names if sys.modules.get(name) is not None]
    if loaded and any(module is not loaded[0] for module in loaded[1:]):
        raise BatchInputError(f"fixed module {alias} has two loaded identities")
    if loaded:
        module = loaded[0]
        if package_name is not None:
            return _bind_module_names(module, alias, package_name, path)
        actual = getattr(module, "__file__", None)
        if type(actual) is not str or Path(actual).resolve(strict=True) != path:
            raise BatchInputError(f"fixed module {alias} is already bound to a different file")
        return module

    load_name = package_name or alias
    spec = importlib.util.spec_from_file_location(load_name, path)
    if spec is None or spec.loader is None:
        raise BatchInputError(f"cannot load fixed module {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[load_name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(load_name, None)
        raise
    if package_name is not None:
        return _bind_module_names(module, alias, package_name, path)
    sys.modules[alias] = module
    return module


def _fixed_modules(repo_root: Path, candidate_schema_id: str) -> tuple[ModuleType, ModuleType, ModuleType, ModuleType, ModuleType, ModuleType, Any]:
    source_root = repo_root / "tools/candidate"
    comparison_root = source_root / "source_closure_ast_comparison"
    rows = _load_module(_ROWS_ALIAS, comparison_root / "batch_rows.py", package_name=_ROWS_PACKAGE)
    manifest = _load_module("_adamas_source_closure_manifest", source_root / "source_closure_manifest.py")
    route_module = _load_module(
        "_adamas_source_closure_candidate_schema_route",
        source_root / "source_closure_candidate_schema_route.py",
    )
    route = route_module.select_candidate_schema(candidate_schema_id)
    if candidate_schema_id == "adamas-v2-candidate-syntax-graph/v4":
        schema_alias = "_adamas_source_closure_candidate_schema"
        schema_path = source_root / "source_closure_candidate_schema.py"
    else:
        schema_alias = "_adamas_source_closure_candidate_schema_v5"
        schema_path = source_root / "source_closure_candidate_schema_v5.py"
    candidate_schema = _load_module(schema_alias, schema_path)
    candidate_wire = _load_module("_adamas_source_closure_candidate_wire", source_root / "source_closure_candidate_tree/wire.py")
    pin_capture = _load_module(_PIN_ALIAS, comparison_root / "pin_capture.py", package_name=_PIN_PACKAGE)
    return rows, manifest, candidate_schema, candidate_wire, pin_capture, route_module, route


def _parse_json(wire: ModuleType, raw: bytes, cap: int, label: str) -> Any:
    return wire.parse_json(raw, cap=cap, label=label)


def _typed_json_equal(left: Any, right: Any) -> bool:
    """Compare parsed JSON without Python's bool/int equality overlap."""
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


def _manifest_keys(rows: ModuleType, verified: Any, label: str) -> tuple[Any, ...]:
    members = getattr(verified, "members", None)
    if type(members) is not tuple or len(members) != EXPECTED_MEMBER_COUNT:
        raise BatchInputError(f"{label} manifest must contain exactly 105 members")
    result: list[Any] = []
    seen: set[Any] = set()
    total = 0
    for order, member in enumerate(members):
        if type(member.order) is not int or member.order != order:
            raise BatchInputError(f"{label} manifest member order is not contiguous")
        key = rows.SourceKey(member.path, member.bytes, member.sha256)
        if key in seen:
            raise BatchInputError(f"{label} manifest contains a duplicate source identity")
        seen.add(key)
        total += key.source_bytes
        if total > MAX_SOURCE_BYTES_TOTAL:
            raise BatchInputError(f"{label} manifest exceeds aggregate source byte cap")
        result.append(key)
    return tuple(result)


def _validate_lineage(binding: BatchInputBinding, raw: bytes, wire: ModuleType,
                      current_verified: Any, historical_verified: Any,
                      candidate_index_sha256: str, pin_binding: Any) -> None:
    document = _parse_json(wire, raw, MAX_LINEAGE_BYTES, "lineage receipt")
    if type(document) is not dict:
        raise BatchInputError("lineage receipt must be an object")
    schema = document.get("schema")
    common_keys = {
        "authenticated_indexes", "pin", "repository", "schema", "scope_boundary",
        "source_identity_bijection", "status",
    }
    if schema == LINEAGE_V1_SCHEMA:
        root = _expect_object(
            document,
            common_keys | {"manifest04", "manifest06"},
            "lineage receipt",
        )
        historical_key, current_key = "manifest04", "manifest06"
        historical_label, current_label = "manifest04", "manifest06"
    elif schema == LINEAGE_V2_SCHEMA:
        root = _expect_object(
            document,
            common_keys | {"historical_manifest", "current_manifest"},
            "lineage receipt",
        )
        historical_key, current_key = "historical_manifest", "current_manifest"
        historical_label, current_label = "historical manifest", "current manifest"
    else:
        raise BatchInputError("lineage receipt schema/status is unsupported")
    if root["status"] != "source_rows_replayed_and_bijectively_bound":
        raise BatchInputError("lineage receipt schema/status is unsupported")

    historical_manifest = _expect_object(
        root[historical_key],
        {"closure_sha256", "path", "sha256"},
        f"lineage {historical_label}",
    )
    current_manifest = _expect_object(
        root[current_key],
        {"bytes", "closure_sha256", "path", "sha256"},
        f"lineage {current_label}",
    )
    if type(current_manifest["bytes"]) is not int or current_manifest["bytes"] <= 0:
        raise BatchInputError(f"lineage {current_label} byte count must be an exact positive integer")
    current_manifest_raw = _read_absolute_regular(
        binding.current_manifest_path, 1024 * 1024, "current manifest"
    )
    if current_manifest["bytes"] != len(current_manifest_raw):
        raise BatchInputError(f"lineage {current_label} byte count differs from the authenticated manifest")

    expected_historical = {
        "closure_sha256": binding.historical_closure_sha256,
        "path": str(binding.historical_manifest_path),
        "sha256": binding.historical_manifest_sha256,
    }
    expected_current = {
        "bytes": len(current_manifest_raw),
        "closure_sha256": binding.current_closure_sha256,
        "path": str(binding.current_manifest_path),
        "sha256": binding.current_manifest_sha256,
    }
    if historical_manifest != expected_historical or current_manifest != expected_current:
        raise BatchInputError("lineage receipt manifest bindings differ from caller-bound identities")
    pin_doc = _expect_object(root["pin"], {"commit", "tree", "version"}, "lineage Pin identity")
    if pin_doc != {"commit": binding.pin[1], "tree": binding.pin[2], "version": binding.pin[0]}:
        raise BatchInputError("lineage receipt Pin identity differs from caller binding")
    repository = _expect_object(root["repository"], {"current_validation_head", "producer_observation_head", "root"}, "lineage repository")
    if repository != {
        "current_validation_head": binding.current_head,
        "producer_observation_head": binding.historical_head,
        "root": str(binding.repo_root),
    }:
        raise BatchInputError("lineage receipt repository/HEAD identity differs from caller binding")
    indexes = _expect_object(root["authenticated_indexes"], {
        "candidate_index_sha256", "candidate_record_sha256", "pin_index_sha256", "pin_record_sha256",
    }, "lineage authenticated indexes")
    if indexes != {
        "candidate_index_sha256": candidate_index_sha256,
        "candidate_record_sha256": binding.candidate_record_sha256,
        "pin_index_sha256": pin_binding.index_sha256,
        "pin_record_sha256": pin_binding.record_sha256,
    }:
        raise BatchInputError("lineage receipt does not bind the supplied historical indexes and records")
    bijection = _expect_object(root["source_identity_bijection"], {
        "candidate_index_rows", "candidate_order_crosscheck", "key", "manifest_members",
        "pin_index_rows", "pin_ordinal_crosscheck",
    }, "lineage source identity bijection")
    for field in ("candidate_index_rows", "manifest_members", "pin_index_rows"):
        if type(bijection[field]) is not int or bijection[field] != EXPECTED_MEMBER_COUNT:
            raise BatchInputError(f"lineage {field} is not the exact 105-row count")
    if bijection != {
        "candidate_index_rows": EXPECTED_MEMBER_COUNT,
        "candidate_order_crosscheck": "passed after source identity pairing",
        "key": "(source path, exact source byte count, source SHA-256)",
        "manifest_members": EXPECTED_MEMBER_COUNT,
        "pin_index_rows": EXPECTED_MEMBER_COUNT,
        "pin_ordinal_crosscheck": "passed after source identity pairing",
    }:
        raise BatchInputError("lineage receipt source-identity bijection declaration changed")
    if (
        current_verified.closure_sha256 != binding.current_closure_sha256
        or historical_verified.closure_sha256 != binding.historical_closure_sha256
        or binding.current_closure_sha256 != binding.historical_closure_sha256
    ):
        raise BatchInputError("current and historical source closures differ")


def _validate_candidate_record(binding: BatchInputBinding, raw: bytes, wire: ModuleType,
                               index_sha256: str) -> None:
    record = _parse_json(wire, raw, MAX_CANDIDATE_RECORD_BYTES, "candidate full-run record")
    record = _expect_object(record, {
        "combined_raw_bytes", "combined_raw_output_cap_bytes", "head_after", "head_before", "input_count",
        "input_snapshot_sha256", "inputs_stable", "outer_tmpdir_states", "outer_tmpdirs_stable",
        "preflight_sha256", "profile", "results", "run_dir", "schema", "status", "whole_deadline_met",
    }, "candidate full-run record")
    if type(record["schema"]) is not int or record["schema"] != 1 or record["status"] != "FullCaptureValidated":
        raise BatchInputError("candidate full-run record schema/status is unsupported")
    if record["head_before"] != binding.historical_head or record["head_after"] != binding.historical_head:
        raise BatchInputError("candidate full-run record HEAD differs from its historical capture")
    if record["run_dir"] != str(binding.candidate_run_dir):
        raise BatchInputError("candidate full-run record names a different run directory")
    if type(record["input_count"]) is not int or not 1 <= record["input_count"] <= 4096:
        raise BatchInputError("candidate historical input count is malformed")
    _digest(record["input_snapshot_sha256"], "candidate input snapshot digest")
    _digest(record["preflight_sha256"], "candidate preflight digest")
    _strict_bool(record["inputs_stable"], True, "candidate inputs_stable")
    _strict_bool(record["outer_tmpdirs_stable"], True, "candidate outer_tmpdirs_stable")
    _strict_bool(record["whole_deadline_met"], True, "candidate whole_deadline_met")
    if type(record["combined_raw_output_cap_bytes"]) is not int or record["combined_raw_output_cap_bytes"] != 1024 * 1024:
        raise BatchInputError("candidate full-run record raw-output cap differs")
    if type(record["combined_raw_bytes"]) is not int or not 0 <= record["combined_raw_bytes"] <= record["combined_raw_output_cap_bytes"]:
        raise BatchInputError("candidate full-run record raw-output count is malformed")
    if record["profile"] != "candidate-source-closure-tree-full-record-v1" or type(record["outer_tmpdir_states"]) is not dict:
        raise BatchInputError("candidate full-run record profile or temp-state evidence is malformed")
    results = _expect_object(record["results"], {
        "candidate_capture", "capture_summary", "prepare_verified_view", "wire_validation",
    }, "candidate full-run results")
    for name in ("candidate_capture", "prepare_verified_view"):
        result = _expect_object(results[name], {
            "child_timeout_seconds", "elapsed_seconds", "exit_code", "output_limit_exceeded", "stderr_bytes",
            "stderr_sha256", "stdout_bytes", "stdout_sha256", "timed_out", "total_output_bytes_observed", "whole_timeout",
        }, f"candidate process result {name}")
        if type(result["exit_code"]) is not int or result["exit_code"] != 0:
            raise BatchInputError(f"candidate process {name} did not exit successfully")
        if type(result["child_timeout_seconds"]) is not int or not 1 <= result["child_timeout_seconds"] <= 115:
            raise BatchInputError(f"candidate process {name} timeout is outside its bound")
        elapsed = result["elapsed_seconds"]
        if type(elapsed) not in (int, float) or type(elapsed) is bool or not math.isfinite(elapsed) or not 0 <= elapsed <= 120:
            raise BatchInputError(f"candidate process {name} elapsed time is malformed")
        for field in ("output_limit_exceeded", "timed_out", "whole_timeout"):
            _strict_bool(result[field], False, f"candidate process {name}.{field}")
        for field in ("stderr_bytes", "stdout_bytes", "total_output_bytes_observed"):
            if type(result[field]) is not int or not 0 <= result[field] <= 1024 * 1024:
                raise BatchInputError(f"candidate process {name}.{field} is outside its cap")
        if result["total_output_bytes_observed"] != result["stderr_bytes"] + result["stdout_bytes"]:
            raise BatchInputError(f"candidate process {name} output byte counts disagree")
        _digest(result["stderr_sha256"], f"candidate process {name} stderr digest")
        _digest(result["stdout_sha256"], f"candidate process {name} stdout digest")
    capture_summary = _expect_object(results["capture_summary"], {
        "artifact_bytes", "artifact_sha256", "index_sha256", "member_count", "parse_status", "probe_member",
        "projection_status", "published_count", "status",
    }, "candidate capture summary")
    if (
        capture_summary["index_sha256"] != index_sha256 or capture_summary["member_count"] != EXPECTED_MEMBER_COUNT
        or capture_summary["published_count"] != EXPECTED_MEMBER_COUNT or capture_summary["status"] != "Complete"
    ):
        raise BatchInputError("candidate full-run record does not bind the complete candidate run index")
    wire_summary = results["wire_validation"]
    if type(wire_summary) is not dict:
        raise BatchInputError("candidate wire-validation receipt is malformed")
    if (
        wire_summary.get("status") != "Validated" or wire_summary.get("index_sha256") != index_sha256
        or wire_summary.get("member_count") != EXPECTED_MEMBER_COUNT
        or wire_summary.get("published_count") != EXPECTED_MEMBER_COUNT
    ):
        raise BatchInputError("candidate full-run record does not bind successful wire validation")


def _candidate_issue(rows: ModuleType, issue: Any, source_path: str) -> Any:
    if issue is None:
        return None
    if type(issue) is not dict:
        raise BatchInputError("candidate typed issue is not an object")
    code = issue.get("code")
    message = issue.get("message")
    if type(code) is not str or type(message) is not str:
        raise BatchInputError("candidate typed issue has malformed code/message fields")
    details = None
    if "range" in issue:
        details = _canonical_details(issue["range"])
    elif set(issue) != {"code", "message"}:
        raise BatchInputError("candidate issue has unexplained fields")
    return rows.CapturedIssue(code, source_path, message, details)


def _candidate_rows(rows: ModuleType, wire: ModuleType, index: dict[str, Any],
                    verified_view: dict[str, Any], schema: dict[str, Any], repo_root: Path,
                    candidate_run_dir: Path, candidate_schema_id: str,
                    verified_schema_sha256: str) -> tuple[Any, ...]:
    if index.get("status") != "Complete":
        raise BatchInputError("candidate run is not a complete 105-member capture")
    capture = {
        "manifest_sha256": verified_view["manifest_sha256"],
        "closure_sha256": verified_view["closure_sha256"],
        "head": verified_view["head"],
        "pin": copy.deepcopy(verified_view["pin"]),
        "schema_sha256": verified_view["schema_sha256"],
    }
    if candidate_schema_id == "adamas-v2-candidate-syntax-graph/v5":
        capture.update({
            "candidate_schema_id": verified_view["candidate_schema_id"],
            "candidate_schema_version": verified_view["candidate_schema_version"],
        })
    manifest_members = verified_view["view"]["members"]
    index_members = index["members"]
    if type(index_members) is not list or len(index_members) != EXPECTED_MEMBER_COUNT:
        raise BatchInputError("candidate index does not contain exactly 105 rows")
    result: list[Any] = []
    for order, row in enumerate(index_members):
        source_member = manifest_members[order]
        key = rows.SourceKey(source_member["path"], source_member["bytes"], source_member["sha256"])
        if row["order"] != order or row["path"] != key.path:
            raise BatchInputError("candidate index row changed after wire validation")
        source_bytes = _read_beneath(repo_root, key.path, MAX_SOURCE_BYTES_EACH, "candidate source member")
        if len(source_bytes) != key.source_bytes or _sha256(source_bytes) != key.source_sha256:
            raise BatchInputError("candidate source member changed after manifest validation")
        artifact_name = row["artifact"]
        artifact_raw = _read_beneath(
            candidate_run_dir / "artifacts", artifact_name, MAX_CANDIDATE_ARTIFACT_BYTES, "candidate artifact"
        )
        if len(artifact_raw) != row["artifact_bytes"] or _sha256(artifact_raw) != row["artifact_sha256"]:
            raise BatchInputError("candidate artifact changed after run-directory validation")
        document = wire.validate_artifact_bytes(
            artifact_raw,
            expected_sha256=row["artifact_sha256"],
            expected_member={"order": order, "path": key.path, "bytes": key.source_bytes, "sha256": key.source_sha256},
            capture=capture,
            schema=schema,
            source_bytes=source_bytes,
            candidate_schema_id=candidate_schema_id,
            verified_schema_sha256=verified_schema_sha256,
        )
        parse_status = document["parse"]["status"]
        projection_status = document["projection"]["status"]
        parse_issue = _candidate_issue(rows, document["parse"]["issue"], key.path)
        projection_issue = _candidate_issue(rows, document["projection"]["issue"], key.path)
        del document
        result.append(rows.CandidateRowRef(
            key=key,
            order=order,
            capture_status=row["capture_status"],
            parse_status=parse_status,
            parse_issue=parse_issue,
            projection_status=projection_status,
            projection_issue=projection_issue,
            artifact_name=artifact_name,
            artifact_bytes=row["artifact_bytes"],
            artifact_sha256=row["artifact_sha256"],
        ))
    return tuple(result)


def _check_pin_binding(binding: BatchInputBinding, pin_module: ModuleType) -> Any:
    pin_binding = binding.pin_capture_binding
    if type(pin_binding) is not pin_module.PinCaptureBinding:
        raise BatchInputError("Pin capture binding was not created by the fixed Pin authenticator")
    if (
        pin_binding.repo_root != binding.repo_root
        or pin_binding.producer_head != binding.historical_head
        or pin_binding.manifest_sha256 != binding.historical_manifest_sha256
        or pin_binding.closure_sha256 != binding.historical_closure_sha256
        or pin_binding.pin != binding.pin
    ):
        raise BatchInputError("Pin capture binding differs from the historical candidate observation")
    return pin_binding


def authenticate_batch_inputs(binding: BatchInputBinding) -> Any:
    """Authenticate the current source roster and immutable candidate/Pin inputs.

    The returned object retains row references only. Its materializer reopens
    and validates one source/artifact pair on demand, and never caches a tree.
    """
    if type(binding) is not BatchInputBinding:
        raise BatchInputError("batch input binding must use the frozen BatchInputBinding type")
    repo_root = _canonical_absolute(binding.repo_root, "repository root")
    if repo_root.resolve(strict=True) != repo_root or not repo_root.is_dir():
        raise BatchInputError("repository root must be an existing canonical directory")
    for path, label in (
        (binding.current_manifest_path, "current manifest"),
        (binding.lineage_receipt_path, "lineage receipt"),
        (binding.historical_manifest_path, "historical manifest"),
        (binding.candidate_run_dir, "candidate run directory"),
    ):
        _canonical_absolute(path, label)
    _digest(binding.current_manifest_sha256, "current manifest digest")
    _digest(binding.current_closure_sha256, "current closure digest")
    _digest(binding.current_head, "current HEAD", length=40)
    _digest(binding.lineage_sha256, "lineage receipt digest")
    _digest(binding.historical_manifest_sha256, "historical manifest digest")
    _digest(binding.historical_closure_sha256, "historical closure digest")
    _digest(binding.historical_head, "historical producer HEAD", length=40)
    _digest(binding.candidate_view_sha256, "candidate verified-view digest")
    _digest(binding.candidate_index_sha256, "candidate index digest")
    _digest(binding.candidate_record_sha256, "candidate full-run record digest")
    if type(binding.pin) is not tuple or len(binding.pin) != 3 or any(type(item) is not str or not item for item in binding.pin):
        raise BatchInputError("Pin identity must be an immutable version/commit/tree tuple")
    _digest(binding.pin[1], "Pin commit", length=40)
    _digest(binding.pin[2], "Pin tree", length=40)

    if type(binding.candidate_schema_id) is not str:
        raise BatchInputError("candidate schema selector must be exact text")
    rows, manifest_module, schema_module, wire, pin_module, route_module, route = _fixed_modules(
        repo_root, binding.candidate_schema_id
    )
    pin_binding = _check_pin_binding(binding, pin_module)
    if pin_binding.index_sha256 != _digest(pin_binding.index_sha256, "Pin index digest"):
        raise BatchInputError("Pin index digest is malformed")
    if pin_binding.record_sha256 != _digest(pin_binding.record_sha256, "Pin record digest"):
        raise BatchInputError("Pin record digest is malformed")

    current_verified = manifest_module.load_verified_manifest(
        binding.current_manifest_path,
        repo_root,
        expected_manifest_sha256=binding.current_manifest_sha256,
        expected_closure_sha256=binding.current_closure_sha256,
        expected_head=binding.current_head,
        expected_pin=binding.pin,
    )
    historical_verified = manifest_module.load_verified_manifest(
        binding.historical_manifest_path,
        repo_root,
        expected_manifest_sha256=binding.historical_manifest_sha256,
        expected_closure_sha256=binding.historical_closure_sha256,
        expected_head=binding.historical_head,
        expected_pin=binding.pin,
    )
    current_keys = _manifest_keys(rows, current_verified, "current")
    historical_keys = _manifest_keys(rows, historical_verified, "historical")
    if set(current_keys) != set(historical_keys):
        raise BatchInputError("current and historical source identities are not an exact bijection")
    if (
        pin_binding.manifest_sha256 != binding.historical_manifest_sha256
        or pin_binding.closure_sha256 != binding.historical_closure_sha256
        or pin_binding.producer_head != binding.historical_head
    ):
        raise BatchInputError("Pin capture is not bound to the historical source observation")

    lineage_raw = _read_absolute_regular(binding.lineage_receipt_path, MAX_LINEAGE_BYTES, "lineage receipt")
    if _sha256(lineage_raw) != binding.lineage_sha256:
        raise BatchInputError("lineage receipt bytes differ from caller-bound digest")
    _validate_lineage(binding, lineage_raw, wire, current_verified, historical_verified,
                      binding.candidate_index_sha256, pin_binding)

    schema_path = repo_root / route.map_path
    candidate_schema, candidate_schema_sha256 = route_module.load_verified_schema_binding(
        repo_root,
        candidate_schema_id=binding.candidate_schema_id,
        schema_path=schema_path,
        schema_module=schema_module,
    )
    candidate_schema_bytes = _read_beneath(
        repo_root, route.map_path, MAX_CANDIDATE_SCHEMA_BYTES, "candidate schema map",
    )
    if _sha256(candidate_schema_bytes) != candidate_schema_sha256:
        raise BatchInputError("candidate schema bytes differ from the verified loader digest")
    candidate_schema_from_bytes = _parse_json(
        wire, candidate_schema_bytes, MAX_CANDIDATE_SCHEMA_BYTES, "candidate schema map",
    )
    if not _typed_json_equal(candidate_schema_from_bytes, candidate_schema):
        raise BatchInputError("candidate schema bytes do not encode the verified loader map")
    if binding.pin != historical_verified.pin:
        raise BatchInputError("Pin identity differs from the authenticated historical manifest")
    candidate_view_path = binding.candidate_run_dir / "verified-view.json"
    candidate_view_raw = _read_absolute_regular(candidate_view_path, wire.MAX_VIEW_BYTES, "candidate verified view")
    verified_view = wire.validate_verified_view(
        candidate_view_raw,
        expected_sha256=binding.candidate_view_sha256,
        expected_manifest_sha256=binding.historical_manifest_sha256,
        expected_closure_sha256=binding.historical_closure_sha256,
        expected_head=binding.historical_head,
        expected_pin={"version": binding.pin[0], "commit": binding.pin[1], "tree": binding.pin[2]},
        expected_schema_sha256=candidate_schema_sha256,
        candidate_schema_id=binding.candidate_schema_id,
    )
    candidate_record_path = binding.candidate_run_dir / "record.json"
    candidate_record_raw = _read_absolute_regular(candidate_record_path, MAX_CANDIDATE_RECORD_BYTES, "candidate full-run record")
    if _sha256(candidate_record_raw) != binding.candidate_record_sha256:
        raise BatchInputError("candidate full-run record differs from caller-bound digest")
    _validate_candidate_record(binding, candidate_record_raw, wire, binding.candidate_index_sha256)
    candidate_index = wire.validate_run_directory(
        binding.candidate_run_dir / "artifacts",
        expected_index_sha256=binding.candidate_index_sha256,
        verified_view=verified_view,
        schema=candidate_schema,
        repo_root=repo_root,
        candidate_schema_id=binding.candidate_schema_id,
        verified_schema_sha256=candidate_schema_sha256,
    )
    candidate_rows = _candidate_rows(
        rows,
        wire,
        candidate_index,
        verified_view,
        candidate_schema,
        repo_root,
        binding.candidate_run_dir,
        binding.candidate_schema_id,
        candidate_schema_sha256,
    )

    pin_schema_raw = _read_absolute_regular(pin_binding.pin_schema_path, 1024 * 1024, "Pin schema")
    if _sha256(pin_schema_raw) != pin_binding.pin_schema_sha256:
        raise BatchInputError("Pin schema bytes differ from caller-bound digest")
    pin_schema = _parse_json(wire, pin_schema_raw, 1024 * 1024, "Pin schema")
    if type(pin_schema) is not dict:
        raise BatchInputError("Pin schema root must be an object")
    pin_capture = pin_module.authenticate_pin_capture(pin_binding, current_keys, pin_schema)
    pairs = rows.pair_source_rows(candidate_rows, pin_capture.rows)

    # Keep only validated metadata in this closure. Every call reopens current
    # source/artifact bytes and asks the existing validators to check them.
    pairs_by_key = {pair.key: pair for pair in pairs}
    capture_metadata = {
        "manifest_sha256": verified_view["manifest_sha256"],
        "closure_sha256": verified_view["closure_sha256"],
        "head": verified_view["head"],
        "pin": copy.deepcopy(verified_view["pin"]),
        "schema_sha256": verified_view["schema_sha256"],
    }
    if binding.candidate_schema_id == "adamas-v2-candidate-syntax-graph/v5":
        capture_metadata.update({
            "candidate_schema_id": verified_view["candidate_schema_id"],
            "candidate_schema_version": verified_view["candidate_schema_version"],
        })
    saved_view = copy.deepcopy(verified_view)
    saved_candidate_schema = copy.deepcopy(candidate_schema)
    saved_candidate_schema_bytes = bytes(candidate_schema_bytes)
    saved_pin_schema = copy.deepcopy(pin_schema)

    def materialize_pair(pair: Any) -> Any:
        if type(pair) is not rows.AuthenticatedPairRef or pairs_by_key.get(pair.key) is not pair:
            raise BatchInputError("pair materializer received a row outside the authenticated bijection")
        current_raw = _read_beneath(repo_root, pair.key.path, MAX_SOURCE_BYTES_EACH, "matrix source member")
        if len(current_raw) != pair.key.source_bytes or _sha256(current_raw) != pair.key.source_sha256:
            raise BatchInputError("source member changed after matrix authentication")
        expected_member = pair.candidate.expected_member
        artifact_raw = _read_beneath(
            binding.candidate_run_dir / "artifacts",
            pair.candidate.artifact_name,
            MAX_CANDIDATE_ARTIFACT_BYTES,
            "candidate member artifact",
        )
        if len(artifact_raw) != pair.candidate.artifact_bytes or _sha256(artifact_raw) != pair.candidate.artifact_sha256:
            raise BatchInputError("candidate artifact changed after matrix authentication")
        # Reauthenticate the caller-bound verified view on each consumption;
        # the validated schema maps themselves are returned as independent copies.
        view_raw = _read_absolute_regular(candidate_view_path, wire.MAX_VIEW_BYTES, "candidate verified view")
        current_view = wire.validate_verified_view(
            view_raw,
            expected_sha256=binding.candidate_view_sha256,
            expected_manifest_sha256=binding.historical_manifest_sha256,
            expected_closure_sha256=binding.historical_closure_sha256,
            expected_head=binding.historical_head,
            expected_pin={"version": binding.pin[0], "commit": binding.pin[1], "tree": binding.pin[2]},
            expected_schema_sha256=candidate_schema_sha256,
            candidate_schema_id=binding.candidate_schema_id,
        )
        if current_view != saved_view:
            raise BatchInputError("candidate verified view changed after matrix authentication")
        candidate_document = wire.validate_artifact_bytes(
            artifact_raw,
            expected_sha256=pair.candidate.artifact_sha256,
            expected_member=expected_member,
            capture=copy.deepcopy(capture_metadata),
            schema=copy.deepcopy(saved_candidate_schema),
            source_bytes=current_raw,
            candidate_schema_id=binding.candidate_schema_id,
            verified_schema_sha256=candidate_schema_sha256,
        )
        if (
            candidate_document["parse"]["status"] != pair.candidate.parse_status
            or candidate_document["projection"]["status"] != pair.candidate.projection_status
        ):
            raise BatchInputError("candidate artifact status changed after row authentication")
        pin_materialized = pin_capture.materialize(pair.pin, current_raw)
        if pair.pin.tree_available:
            if type(pin_materialized.tree) is not dict or pin_materialized.unavailable_issue is not None:
                raise BatchInputError("authenticated Pin row failed to materialize its complete tree")
        elif pin_materialized.tree is not None or pin_materialized.unavailable_issue != pair.pin.unavailable_issue:
            raise BatchInputError("Pin availability or issue changed after row authentication")
        return rows.MaterializedPair(
            pair=pair,
            source_bytes=current_raw,
            candidate_artifact_bytes=artifact_raw,
            candidate_capture=copy.deepcopy(capture_metadata),
            candidate_expected_member=copy.deepcopy(expected_member),
            candidate_schema=copy.deepcopy(saved_candidate_schema),
            pin_schema=copy.deepcopy(saved_pin_schema),
            pin_tree=pin_materialized.tree,
            candidate_schema_id=binding.candidate_schema_id,
            candidate_route=route,
            candidate_schema_sha256=candidate_schema_sha256,
            candidate_schema_bytes=saved_candidate_schema_bytes,
            named_call_arguments_schema=binding.named_call_arguments_schema,
        )

    return rows.BatchInputs(pairs=pairs, materialize_pair=materialize_pair)
