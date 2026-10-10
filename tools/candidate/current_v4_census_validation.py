"""Validate the fixed current-v4 source-census receipt and live source inputs.

This module deliberately does not validate the v4 schema map or create an
operation context.  It establishes one bounded census artifact at one clean
repository HEAD and replays its source manifest through the strict existing
manifest loader.
"""
from __future__ import annotations

from dataclasses import dataclass
import hashlib
import json
import math
import os
from pathlib import Path, PurePosixPath
import re
import stat
import subprocess
import sys
import types
from typing import Any


PIN = (
    "1.21.1",
    "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef",
    "730a7bb495489de56f9d9681e2f6fbcf86d64794",
)
PYTHON = Path("/opt/homebrew/Caskroom/miniconda/base/bin/python3.12")
PYTHON_SHA256 = "9465eecde4815c4147a8760199cf4f88ff99f53a6cae3a0230e4310190e79896"
GIT = Path("/usr/bin/git")
TMP_ROOT = Path("/private/tmp")
PRIOR_MANIFEST = Path(
    "/private/tmp/adamas-v2-post-prefix-not-source-census-20261009-01/source-census/"
    "static-local-manifest-prefix-not.json"
)
PRIOR_MANIFEST_SHA256 = "27c53e86dc7058e63497772fc590937e3696ff0dcf241fd2457e66c6a665e02a"
PIN_EXTERNAL = (
    "digest/sha256.cr",
    "file_utils.cr",
    "json.cr",
    "set.cr",
    "sync/mutex.cr",
)
GIT_ENV = {
    "PATH": "/usr/bin:/bin",
    "LC_ALL": "C",
    "GIT_CONFIG_NOSYSTEM": "1",
    "GIT_CONFIG_GLOBAL": "/dev/null",
    "GIT_OPTIONAL_LOCKS": "0",
}

MAX_WHOLE_SECONDS = 120
MAX_CHILD_SECONDS = 115
POST_RESERVE_SECONDS = 5
MAX_RAW_BYTES = 1024 * 1024
MAX_PLAN_BYTES = 256 * 1024
MAX_RECORD_BYTES = 256 * 1024
MAX_MANIFEST_BYTES = 1024 * 1024
MAX_SOURCE_BYTES = 64 * 1024
MAX_TOTAL_SOURCE_BYTES = 2 * 1024 * 1024
MAX_HISTORICAL_MEMBERS = 128
MAX_MEMBERS = 256
MAX_EDGES = 2048
MAX_INPUTS = 320
MAX_STATUS_BYTES = 256 * 1024
MAX_JSON_DEPTH = 64
MAX_SOURCE_TREE_ENTRIES = 8192
_HEX_40 = re.compile(r"[0-9a-f]{40}\Z")
_HEX_64 = re.compile(r"[0-9a-f]{64}\Z")


class CensusValidationError(ValueError):
    """A census package, receipt, or bound live input failed validation."""


@dataclass(frozen=True, slots=True)
class CensusArtifact:
    package: Path
    plan_path: Path
    record_path: Path
    manifest_path: Path
    head: str
    manifest_sha256: str
    closure_sha256: str
    pin: tuple[str, str, str]
    member_count: int
    plan_sha256: str
    record_sha256: str


@dataclass(frozen=True, slots=True)
class _Paths:
    package: Path
    preparer: Path
    runner: Path
    producer: Path
    binding: Path
    plan: Path
    run: Path
    record: Path
    stdout: Path
    stderr: Path
    manifest: Path
    private_tmp: Path


def _sha(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def _canonical_json(value: Any) -> bytes:
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")


def _json_depth(raw: bytes, label: str) -> None:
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
                raise CensusValidationError(f"{label} exceeds JSON depth {MAX_JSON_DEPTH}")
        elif byte in (0x7D, 0x5D):
            depth -= 1
            if depth < 0:
                raise CensusValidationError(f"{label} has unbalanced JSON delimiters")
    if in_string or depth != 0:
        raise CensusValidationError(f"{label} has an incomplete JSON string or container")


def _parse_json(raw: bytes, cap: int, label: str) -> Any:
    if type(raw) is not bytes or len(raw) > cap:
        raise CensusValidationError(f"{label} exceeds its fixed byte cap")
    _json_depth(raw, label)

    def pairs(items: list[tuple[str, Any]]) -> dict[str, Any]:
        result: dict[str, Any] = {}
        for key, value in items:
            if key in result:
                raise CensusValidationError(f"{label} contains duplicate key {key!r}")
            result[key] = value
        return result

    def reject_constant(value: str) -> None:
        raise CensusValidationError(f"{label} contains non-JSON numeric constant {value}")

    try:
        return json.loads(
            raw.decode("utf-8", "strict"),
            object_pairs_hook=pairs,
            parse_constant=reject_constant,
        )
    except CensusValidationError:
        raise
    except (UnicodeDecodeError, json.JSONDecodeError, ValueError, RecursionError) as exc:
        raise CensusValidationError(f"{label} is not strict UTF-8 JSON: {exc}") from exc


def _regular_file(path: Path, cap: int, label: str) -> bytes:
    """Read an absolute regular file while refusing symlink components and races."""
    if not isinstance(path, Path) or not path.is_absolute() or len(path.parts) < 2:
        raise CensusValidationError(f"{label} path must be absolute")
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    directory = getattr(os, "O_DIRECTORY", 0)
    nonblocking = getattr(os, "O_NONBLOCK", 0)
    if not (nofollow and directory and nonblocking):
        raise CensusValidationError("platform lacks no-follow/nonblocking file access")
    fd = -1
    file_fd = -1
    try:
        fd = os.open("/", os.O_RDONLY | directory | nofollow)
        for component in path.parts[1:-1]:
            if component in ("", ".", ".."):
                raise CensusValidationError(f"{label} path is not canonical")
            child = os.open(component, os.O_RDONLY | directory | nofollow, dir_fd=fd)
            os.close(fd)
            fd = child
        file_fd = os.open(
            path.name,
            os.O_RDONLY | nofollow | nonblocking | getattr(os, "O_CLOEXEC", 0),
            dir_fd=fd,
        )
        before = os.fstat(file_fd)
        if not stat.S_ISREG(before.st_mode):
            raise CensusValidationError(f"{label} is not a regular file")
        if before.st_size < 0 or before.st_size > cap:
            raise CensusValidationError(f"{label} exceeds its {cap}-byte cap")
        data = bytearray()
        while len(data) <= cap:
            part = os.read(file_fd, min(65536, cap + 1 - len(data)))
            if not part:
                break
            data.extend(part)
        after = os.fstat(file_fd)
        key = lambda st: (st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns)
        if len(data) > cap or len(data) != before.st_size or key(before) != key(after):
            raise CensusValidationError(f"{label} changed while read or exceeded its cap")
        return bytes(data)
    except CensusValidationError:
        raise
    except OSError as exc:
        raise CensusValidationError(f"cannot read {label} as regular nonsymlink file: {exc}") from exc
    finally:
        if file_fd >= 0:
            os.close(file_fd)
        if fd >= 0:
            os.close(fd)


def _repo_root(repo: Path) -> Path:
    if not isinstance(repo, Path) or not repo.is_absolute() or repo.is_symlink():
        raise CensusValidationError("repository root must be a canonical absolute nonsymlink Path")
    try:
        resolved = repo.resolve(strict=True)
    except OSError as exc:
        raise CensusValidationError(f"repository root is unavailable: {exc}") from exc
    if resolved != repo or not repo.is_dir():
        raise CensusValidationError("repository root must be canonical and a directory")
    return repo


def _paths(head: str, attempt: int) -> _Paths:
    package = TMP_ROOT / f"adamas-v2-current-v4-source-census-{head}-{attempt:02d}"
    run = package / "census-run"
    return _Paths(
        package=package,
        preparer=package / "prepare_source_census.py",
        runner=package / "run_source_census.py",
        producer=package / "discover_static_local_closure.py",
        binding=package / "source-census-root-binding.json",
        plan=package / "census-preflight" / "plan.json",
        run=run,
        record=run / "record.json",
        stdout=run / "producer.stdout.raw",
        stderr=run / "producer.stderr.raw",
        manifest=package / "static-local-manifest.json",
        private_tmp=run / "tmp",
    )


def _git(repo: Path, *args: str, cap: int) -> bytes:
    try:
        result = subprocess.run(
            [str(GIT), *args],
            cwd=repo,
            env=GIT_ENV,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=10,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise CensusValidationError(f"bounded Git query failed: {args[0]}") from exc
    if result.returncode != 0 or len(result.stdout) > cap:
        raise CensusValidationError(f"bounded Git query failed or exceeded output cap: {args[0]}")
    return result.stdout


def _head(repo: Path) -> str:
    raw = _git(repo, "rev-parse", "HEAD", cap=256)
    try:
        value = raw.decode("ascii", "strict").strip()
    except UnicodeDecodeError as exc:
        raise CensusValidationError("Git HEAD is not ASCII") from exc
    if _HEX_40.fullmatch(value) is None:
        raise CensusValidationError("Git HEAD is not a lowercase 40-hex commit")
    return value


def _clean_status(repo: Path) -> bytes:
    return _git(
        repo,
        "status",
        "--porcelain=v1",
        "--untracked-files=all",
        "-z",
        cap=MAX_STATUS_BYTES,
    )


def _safe_source_path(relative: str) -> bool:
    return (
        type(relative) is str
        and relative.startswith("src/")
        and relative.endswith(".cr")
        and "\\" not in relative
        and "\x00" not in relative
        and all(part not in ("", ".", "..") for part in PurePosixPath(relative).parts)
    )


def _live_source_paths(repo: Path) -> list[str]:
    root_file = repo / "src/adamas_v2.cr"
    source_root = repo / "src/adamas_v2"
    for path in (repo / "src", source_root):
        if path.is_symlink() or not path.is_dir():
            raise CensusValidationError("compiler source roots must be existing nonsymlink directories")
    if root_file.is_symlink() or not root_file.is_file():
        raise CensusValidationError("compiler root source must be a regular nonsymlink file")
    found = {"src/adamas_v2.cr"}
    stack = [source_root]
    visited = 0
    while stack:
        directory = stack.pop()
        try:
            with os.scandir(directory) as entries:
                for entry in entries:
                    visited += 1
                    if visited > MAX_SOURCE_TREE_ENTRIES:
                        raise CensusValidationError("compiler source tree walk exceeds its entry bound")
                    if entry.is_symlink():
                        raise CensusValidationError(f"symlink in compiler source tree: {entry.path}")
                    if entry.is_dir(follow_symlinks=False):
                        stack.append(Path(entry.path))
                    elif entry.name.endswith(".cr"):
                        if not entry.is_file(follow_symlinks=False):
                            raise CensusValidationError(f"compiler source is not a regular file: {entry.path}")
                        path = Path(entry.path)
                        found.add(path.relative_to(repo).as_posix())
        except OSError as exc:
            raise CensusValidationError(f"cannot walk compiler source tree: {exc}") from exc
    if not found or len(found) > MAX_MEMBERS:
        raise CensusValidationError("live compiler .cr roster is empty or exceeds 256 members")
    return sorted(found)


def _tracked_source_paths(repo: Path) -> list[str]:
    raw = _git(repo, "ls-files", "-z", "--", "src/adamas_v2.cr", "src/adamas_v2", cap=256 * 1024)
    try:
        rows = [item.decode("utf-8", "strict") for item in raw.split(b"\0") if item]
    except UnicodeDecodeError as exc:
        raise CensusValidationError("tracked compiler source path is not UTF-8") from exc
    paths = [
        path
        for path in rows
        if path.endswith(".cr")
        and (path == "src/adamas_v2.cr" or path.startswith("src/adamas_v2/"))
    ]
    if any(not _safe_source_path(path) for path in paths) or len(paths) != len(set(paths)):
        raise CensusValidationError("tracked compiler-source roster contains unsafe or duplicate paths")
    if not paths or len(paths) > MAX_MEMBERS:
        raise CensusValidationError("tracked compiler .cr roster is empty or exceeds 256 members")
    return sorted(paths)


def _compiler_inventory(repo: Path) -> list[dict[str, Any]]:
    """Independently bind Git's tracked roster to a live nonsymlink source walk."""
    tracked = _tracked_source_paths(repo)
    live = _live_source_paths(repo)
    if tracked != live:
        tracked_only = sorted(set(tracked) - set(live))
        live_only = sorted(set(live) - set(tracked))
        raise CensusValidationError(
            f"tracked compiler .cr inventory differs from live tree (tracked-only={tracked_only[:4]}, live-only={live_only[:4]})"
        )
    rows: list[dict[str, Any]] = []
    total = 0
    for relative in tracked:
        raw = _regular_file(repo / relative, MAX_SOURCE_BYTES, f"compiler source {relative}")
        total += len(raw)
        rows.append({"path": relative, "bytes": len(raw), "sha256": _sha(raw)})
    if total > MAX_TOTAL_SOURCE_BYTES:
        raise CensusValidationError("compiler source inventory exceeds its aggregate byte cap")
    return rows


def _python_target() -> Path:
    try:
        target = PYTHON.resolve(strict=True)
    except OSError as exc:
        raise CensusValidationError("fixed Python interpreter is unavailable") from exc
    if not target.is_absolute():
        raise CensusValidationError("fixed Python interpreter target is not absolute")
    return target


def _file_cap(path: Path, repo: Path, compiler_paths: set[str], paths: _Paths) -> int:
    if path == _python_target():
        return 128 * 1024 * 1024
    pin_source_root = repo / ".cache/oracle" / f"crystal-{PIN[1]}" / "source/src"
    if path.is_relative_to(pin_source_root):
        return MAX_SOURCE_BYTES
    if path == PRIOR_MANIFEST or path == paths.manifest:
        return MAX_MANIFEST_BYTES
    if path == repo / "tools/oracle/oracle-manifest.json":
        return 64 * 1024
    if path == repo / "tools/candidate/compare_source_closure.py":
        return 1024 * 1024
    try:
        relative = path.relative_to(repo).as_posix()
    except ValueError:
        relative = ""
    if relative in compiler_paths:
        return MAX_SOURCE_BYTES
    return 4 * 1024 * 1024


def _fixed_input_paths(repo: Path, paths: _Paths, compiler_paths: set[str]) -> list[Path]:
    pin_root = repo / ".cache/oracle" / f"crystal-{PIN[1]}" / "source/src"
    python_target = _python_target()
    fixed = {
        paths.binding,
        paths.preparer,
        paths.runner,
        paths.producer,
        PRIOR_MANIFEST,
        repo / "tools/candidate/owner_static_method_gate.py",
        repo / "tools/candidate/compare_native_slice.py",
        repo / "tools/candidate/character_literal_gate_operations.py",
        repo / "tools/candidate/current_v4_candidate_operations.py",
        repo / "tools/candidate/current_v4_census_validation.py",
        repo / "tools/candidate/compare_source_closure.py",
        repo / "tools/candidate/source_closure_manifest.py",
        repo / "tools/candidate/_source_closure_manifest_types.py",
        repo / "tools/candidate/_source_closure_manifest_io.py",
        repo / "tools/candidate/_source_closure_manifest_metadata.py",
        repo / "tools/candidate/_source_closure_manifest_graph.py",
        repo / "tools/oracle/oracle-manifest.json",
        repo / "shard.yml",
        pin_root.parent / "shard.yml",
        python_target,
        GIT,
        *(repo / relative for relative in compiler_paths),
        *(pin_root / relative for relative in PIN_EXTERNAL),
    }
    result = sorted(fixed, key=str)
    if len(result) > MAX_INPUTS:
        raise CensusValidationError("fixed source-census input roster exceeds 256 paths")
    return result


def _snapshot_inputs(repo: Path, paths: _Paths, compiler_paths: set[str], input_paths: list[Path]) -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    for path in input_paths:
        cap = _file_cap(path, repo, compiler_paths, paths)
        raw = _regular_file(path, cap, f"plan input {path}")
        rows.append({"path": str(path), "bytes": len(raw), "sha256": _sha(raw)})
    return rows


def _object(value: Any, label: str, keys: set[str] | None = None) -> dict[str, Any]:
    if type(value) is not dict or (keys is not None and set(value) != keys):
        raise CensusValidationError(f"{label} is not an object with the expected fields")
    return value


def _integer(value: Any, label: str, *, minimum: int = 0, maximum: int | None = None) -> int:
    if type(value) is not int or value < minimum or (maximum is not None and value > maximum):
        raise CensusValidationError(f"{label} is outside its integer bound")
    return value


def _digest(value: Any, label: str) -> str:
    if type(value) is not str or _HEX_64.fullmatch(value) is None:
        raise CensusValidationError(f"{label} is not a lowercase SHA-256 digest")
    return value


def _validate_input_rows(rows: list[Any], expected: list[dict[str, Any]]) -> None:
    if type(rows) is not list or len(rows) != len(expected):
        raise CensusValidationError("source-census input rows differ from the fixed input roster")
    for index, (value, actual) in enumerate(zip(rows, expected)):
        row = _object(value, f"source-census input row {index}", {"path", "bytes", "sha256"})
        if (
            type(row["path"]) is not str
            or row["path"] != actual["path"]
            or _integer(row["bytes"], f"source-census input row {index} bytes") != actual["bytes"]
            or _digest(row["sha256"], f"source-census input row {index} digest") != actual["sha256"]
        ):
            raise CensusValidationError("source-census inputs differ from current fixed input rows and bytes")


def _exact_limits() -> dict[str, int]:
    return {
        "whole_seconds": MAX_WHOLE_SECONDS,
        "child_seconds": MAX_CHILD_SECONDS,
        "post_reserve_seconds": POST_RESERVE_SECONDS,
        "raw_child_and_total_bytes": MAX_RAW_BYTES,
        "members": MAX_MEMBERS,
        "edges": MAX_EDGES,
        "source_bytes_each": MAX_SOURCE_BYTES,
        "source_bytes_total": MAX_TOTAL_SOURCE_BYTES,
        "manifest_bytes": MAX_MANIFEST_BYTES,
        "input_paths": MAX_INPUTS,
    }


def _load_manifest_module(repo: Path) -> types.ModuleType:
    relative = repo / "tools/candidate/source_closure_manifest.py"
    name = "_adamas_current_v4_source_closure_manifest"
    loaded = sys.modules.get(name)
    if loaded is not None:
        if (
            getattr(loaded, "__file__", None) != str(relative)
            or getattr(loaded, "_census_source_sha256", None)
            != _sha(_regular_file(relative, 256 * 1024, "source-manifest loader"))
        ):
            raise CensusValidationError("source-manifest loader path or bytes changed in this interpreter")
        return loaded
    source = _regular_file(relative, 256 * 1024, "source-manifest loader").decode("utf-8", "strict")
    module = types.ModuleType(name)
    module.__file__ = str(relative)
    module._census_source_sha256 = _sha(source.encode("utf-8"))
    sys.modules[name] = module
    try:
        exec(compile(source, str(relative), "exec", dont_inherit=True), module.__dict__)
    except BaseException:
        sys.modules.pop(name, None)
        raise
    return module


def _closure_digest(manifest: dict[str, Any], loader: types.ModuleType) -> str:
    scope = _object(manifest.get("scope"), "manifest scope")
    closure = {
        "root": scope.get("root"),
        "members": manifest.get("members"),
        "edges": manifest.get("edges"),
        "counts": manifest.get("counts"),
    }
    try:
        canonical = loader._canonical_json(closure)
    except Exception as exc:
        raise CensusValidationError(f"cannot canonicalize source closure fields: {exc}") from exc
    return _sha(canonical)


def _validate_binding(raw: bytes, repo: Path, head: str, inventory: list[dict[str, Any]]) -> dict[str, Any]:
    binding = _object(_parse_json(raw, 1024 * 1024, "source-census root binding"), "source-census root binding")
    expected_keys = {
        "expected_head", "note", "prior_manifest_path", "prior_manifest_sha256",
        "schema", "source_bindings", "source_roster_sha256", "status",
    }
    if set(binding) != expected_keys:
        raise CensusValidationError("source-census root binding fields differ from the fixed schema")
    if (
        binding.get("schema") != "adamas-v2-committed-source-census-binding/v1"
        or binding.get("status") != "BOUND_FOR_PREFLIGHT"
        or binding.get("expected_head") != head
        or binding.get("prior_manifest_path") != str(PRIOR_MANIFEST)
        or binding.get("prior_manifest_sha256") != PRIOR_MANIFEST_SHA256
    ):
        raise CensusValidationError("source-census root binding identity differs from the fixed current release")
    source_bindings = binding.get("source_bindings")
    if type(source_bindings) is not list or len(source_bindings) != len(inventory):
        raise CensusValidationError("committed source binding differs from the independent live compiler inventory")
    for index, (bound, actual) in enumerate(zip(source_bindings, inventory)):
        row = _object(bound, f"source binding row {index}", {"path", "bytes", "sha256"})
        if (
            type(row["path"]) is not str
            or _integer(row["bytes"], f"source binding row {index} bytes") != actual["bytes"]
            or _digest(row["sha256"], f"source binding row {index} digest") != actual["sha256"]
            or row["path"] != actual["path"]
        ):
            raise CensusValidationError("committed source binding differs from the independent live compiler inventory")
    if source_bindings != inventory:
        raise CensusValidationError("committed source binding differs from the independent live compiler inventory")
    roster_sha = _sha(_canonical_json(inventory))
    if binding.get("source_roster_sha256") != roster_sha:
        raise CensusValidationError("committed compiler source roster digest differs")
    return binding


def _validate_plan(
    plan: dict[str, Any],
    *,
    repo: Path,
    head: str,
    paths: _Paths,
    binding_raw: bytes,
    inventory: list[dict[str, Any]],
    input_paths: list[Path],
    observed_inputs: list[dict[str, Any]],
) -> None:
    keys = {
        "schema", "status", "operation_label", "scope", "repository",
        "historical_source_anchor", "pin", "producer", "runner", "limits",
        "outputs", "committed_source_roster_sha256", "source_binding_path",
        "source_binding_sha256", "input_count", "input_snapshot_sha256", "inputs",
        "source_pairing",
    }
    _object(plan, "source-census plan", keys)
    if (
        plan.get("schema") != "adamas-v2-committed-source-census-plan/v1"
        or plan.get("status") != "PREPARED_ONLY"
        or plan.get("operation_label") != "current-v4-source-census"
    ):
        raise CensusValidationError("source-census plan schema, status, or operation label differs")
    repository = _object(plan.get("repository"), "plan repository", {
        "root", "head", "git_status_bytes", "git_status_sha256", "git_status_base64", "clean_required",
    })
    if (
        set(repository) != {
            "root", "head", "git_status_bytes", "git_status_sha256", "git_status_base64", "clean_required",
        }
        or type(repository.get("root")) is not str
        or type(repository.get("head")) is not str
        or _integer(repository.get("git_status_bytes"), "plan repository Git status bytes") != 0
        or repository.get("git_status_sha256") != _sha(b"")
        or repository.get("git_status_base64") != ""
        or repository.get("clean_required") is not True
        or repository.get("root") != str(repo)
        or repository.get("head") != head
    ):
        raise CensusValidationError("source-census plan repository binding is not exact clean HEAD")
    pin = _object(plan.get("pin"), "plan Pin", {"version", "commit", "tree", "external_source_paths", "resolution_policy"})
    if pin != {
        "version": PIN[0], "commit": PIN[1], "tree": PIN[2],
        "external_source_paths": list(PIN_EXTERNAL),
        "resolution_policy": "the fixed scanner external vocabulary is source-bound under the immutable Crystal Pin",
    }:
        raise CensusValidationError("source-census plan Pin policy differs")
    historical = _object(plan.get("historical_source_anchor"), "historical source anchor", {"path", "bytes", "sha256", "members", "use"})
    prior_raw = _regular_file(PRIOR_MANIFEST, MAX_MANIFEST_BYTES, "fixed historical source manifest")
    prior = _object(_parse_json(prior_raw, MAX_MANIFEST_BYTES, "fixed historical source manifest"), "fixed historical source manifest")
    prior_members = prior.get("members")
    if (
        _sha(prior_raw) != PRIOR_MANIFEST_SHA256
        or historical.get("path") != str(PRIOR_MANIFEST)
        or _integer(historical.get("bytes"), "historical source anchor bytes") != len(prior_raw)
        or historical.get("sha256") != PRIOR_MANIFEST_SHA256
        or type(prior_members) is not list
        or _integer(historical.get("members"), "historical source anchor members", maximum=MAX_HISTORICAL_MEMBERS) != len(prior_members)
        or len(prior_members) > MAX_HISTORICAL_MEMBERS
    ):
        raise CensusValidationError("historical source anchor differs from the fixed prior manifest")
    if historical.get("use") != "authenticate prior path/source-key/edge rows for a separate delta receipt; current member and edge counts are observed, not required to equal this historical roster":
        raise CensusValidationError("historical anchor must remain a provenance-only comparison")
    producer = _object(plan.get("producer"), "plan producer", {"path", "sha256", "argv", "environment"})
    python_target = _python_target()
    expected_argv = [
        str(PYTHON), "-I", "-B", "-S", str(paths.producer), str(repo), str(paths.manifest),
        "--head", head, "--prior-sha256", PRIOR_MANIFEST_SHA256,
    ]
    expected_env = {"PATH": "/usr/bin:/bin", "TMPDIR": str(paths.private_tmp)}
    producer_input = next((row for row in observed_inputs if row["path"] == str(paths.producer)), None)
    if (
        producer.get("path") != str(paths.producer)
        or producer.get("argv") != expected_argv
        or producer.get("environment") != expected_env
        or producer.get("sha256") != (producer_input or {}).get("sha256")
    ):
        raise CensusValidationError("source-census producer path, argv, environment, or bytes differ")
    runner = _object(plan.get("runner"), "plan runner", {"path", "bounded_gate", "process_api"})
    if runner != {
        "path": str(paths.runner),
        "bounded_gate": str(repo / "tools/candidate/owner_static_method_gate.py"),
        "process_api": "owner_static_method_gate.run_raw",
    }:
        raise CensusValidationError("source-census runner is not the fixed bounded gate runner")
    limits = _object(plan.get("limits"), "plan limits", set(_exact_limits()))
    if any(_integer(limits.get(key), f"plan limits.{key}") != expected for key, expected in _exact_limits().items()):
        raise CensusValidationError("source-census plan limits differ from fixed bounds")
    outputs = _object(plan.get("outputs"), "plan outputs", {"fresh_manifest", "run_dir", "private_tmp"})
    expected_outputs = {
        "fresh_manifest": (paths.manifest, "fresh manifest output"),
        "run_dir": (paths.run, "run directory output"),
        "private_tmp": (paths.private_tmp, "private TMPDIR output"),
    }
    for key, (expected_path, label) in expected_outputs.items():
        output = _object(outputs.get(key), f"plan {label}", {"path", "must_be_absent"})
        if type(output["path"]) is not str or output["path"] != str(expected_path) or output["must_be_absent"] is not True:
            raise CensusValidationError("source-census plan output paths differ from the derived package")
    roster_sha = _sha(_canonical_json(inventory))
    if (
        plan.get("committed_source_roster_sha256") != roster_sha
        or plan.get("source_binding_path") != str(paths.binding)
        or plan.get("source_binding_sha256") != _sha(binding_raw)
    ):
        raise CensusValidationError("source-census plan source binding differs from current inventory bytes")
    rows = plan.get("inputs")
    if (
        type(rows) is not list
        or not 1 <= len(rows) <= MAX_INPUTS
        or type(plan.get("input_count")) is not int
        or len(rows) != plan.get("input_count")
    ):
        raise CensusValidationError("source-census plan input count is malformed")
    _validate_input_rows(rows, observed_inputs)
    if rows != observed_inputs:
        raise CensusValidationError("source-census plan inputs differ from current fixed input bytes")
    if [row.get("path") for row in rows] != [str(path) for path in input_paths]:
        raise CensusValidationError("source-census plan does not name the complete sorted fixed input set")
    if plan.get("input_snapshot_sha256") != _sha(_canonical_json(rows)):
        raise CensusValidationError("source-census plan input snapshot digest differs")
    python_row = next((row for row in rows if row["path"] == str(_python_target())), None)
    if python_row is None or python_row["sha256"] != PYTHON_SHA256:
        raise CensusValidationError("resolved fixed Python executable digest differs")
    if type(plan.get("source_pairing")) is not str or "tracked compiler inputs src/adamas_v2.cr" not in plan["source_pairing"]:
        raise CensusValidationError("source-census plan omits the tracked compiler-source pairing boundary")
    if type(plan.get("scope")) is not str or "no lineage replay" not in plan["scope"]:
        raise CensusValidationError("source-census plan scope exceeds its fixed source-only claim")
    # `python_target` is intentionally resolved and included in the exact input set.
    if not any(row["path"] == str(python_target) for row in rows):
        raise CensusValidationError("source-census plan omits the resolved fixed Python executable")


def _finite_number(value: Any, label: str, maximum: float) -> float:
    if type(value) not in (int, float) or type(value) is bool or not math.isfinite(value) or value < 0 or value > maximum:
        raise CensusValidationError(f"{label} is outside its finite time bound")
    return float(value)


def _row_exact(row: Any, *, path: Path, raw: bytes, label: str) -> None:
    value = _object(row, label, {"path", "bytes", "sha256"})
    if (
        type(value["path"]) is not str
        or value["path"] != str(path)
        or _integer(value["bytes"], f"{label} bytes") != len(raw)
        or _digest(value["sha256"], f"{label} digest") != _sha(raw)
    ):
        raise CensusValidationError(f"{label} does not bind the actual file")


def _manifest_identity(manifest: dict[str, Any], repo: Path, head: str) -> tuple[list[dict[str, Any]], str]:
    if manifest.get("schema") != "adamas-v2-static-literal-local-require-closure/v2":
        raise CensusValidationError("fresh manifest schema is not the current v2 profile")
    repository = _object(manifest.get("repository"), "manifest repository")
    scope = _object(manifest.get("scope"), "manifest scope")
    if repository.get("root") != str(repo) or repository.get("head") != head:
        raise CensusValidationError("fresh manifest repository or HEAD differs")
    if scope.get("root") != "src/adamas_v2.cr":
        raise CensusValidationError("fresh manifest scope root differs from the fixed compiler source root")
    pin_obj = _object(manifest.get("pinned_crystal"), "manifest Pin")
    actual_pin = (pin_obj.get("version"), pin_obj.get("commit"), pin_obj.get("tree"))
    if actual_pin != PIN:
        raise CensusValidationError("fresh manifest Pin differs from the fixed Crystal identity")
    members = manifest.get("members")
    edges = manifest.get("edges")
    counts = _object(manifest.get("counts"), "manifest counts")
    if type(members) is not list or not 1 <= len(members) <= MAX_MEMBERS:
        raise CensusValidationError("fresh manifest member rows are empty or over their cap")
    if type(edges) is not list or len(edges) > MAX_EDGES:
        raise CensusValidationError("fresh manifest edge rows exceed their cap")
    member_count = _integer(counts.get("members"), "manifest counts.members", minimum=1, maximum=MAX_MEMBERS)
    local_edges = _integer(counts.get("local_edges"), "manifest counts.local_edges", maximum=MAX_EDGES)
    external_edges = _integer(counts.get("external_edges"), "manifest counts.external_edges", maximum=MAX_EDGES)
    if member_count != len(members) or local_edges + external_edges != len(edges):
        raise CensusValidationError("fresh manifest member/edge counts disagree with rows")
    total = 0
    seen: set[str] = set()
    result: list[dict[str, Any]] = []
    for row in members:
        member = _object(row, "manifest member", {"order", "path", "bytes", "sha256"})
        relative = member["path"]
        if not _safe_source_path(relative) or relative in seen:
            raise CensusValidationError("fresh manifest contains an unsafe or duplicate source member")
        seen.add(relative)
        _integer(member["order"], "manifest member order", minimum=0, maximum=MAX_MEMBERS - 1)
        size = _integer(member["bytes"], "manifest source bytes", minimum=0, maximum=MAX_SOURCE_BYTES)
        _digest(member["sha256"], "manifest source digest")
        total += size
        result.append({"path": relative, "bytes": size, "sha256": member["sha256"]})
    if total > MAX_TOTAL_SOURCE_BYTES or _integer(counts.get("source_bytes"), "manifest counts.source_bytes") != total:
        raise CensusValidationError("fresh manifest source bytes exceed or disagree with the aggregate cap")
    return result, _closure_digest(manifest, _load_manifest_module(repo))


def _load_verified_manifest(repo: Path, manifest_path: Path, manifest_sha: str, closure_sha: str, head: str):
    loader = _load_manifest_module(repo)
    return loader.load_verified_manifest(
        manifest_path,
        repo,
        expected_manifest_sha256=manifest_sha,
        expected_closure_sha256=closure_sha,
        expected_head=head,
        expected_pin=PIN,
    )


def _check_verified_result(verified: Any, manifest_sha: str, closure_sha: str, head: str, members: list[dict[str, Any]]) -> None:
    if (
        getattr(verified, "head", None) != head
        or getattr(verified, "pin", None) != PIN
        or getattr(verified, "closure_sha256", None) != closure_sha
        or getattr(verified, "manifest_sha256", None) != manifest_sha
    ):
        raise CensusValidationError("strict manifest loader returned a different source identity")
    loaded = getattr(verified, "members", None)
    if type(loaded) is not tuple or len(loaded) != len(members):
        raise CensusValidationError("strict manifest loader returned a different member count")
    for loaded_row, expected in zip(loaded, members):
        if (loaded_row.path, loaded_row.bytes, loaded_row.sha256) != (expected["path"], expected["bytes"], expected["sha256"]):
            raise CensusValidationError("strict manifest loader returned different member bytes")


def validate_census(repo: Path, head: str, attempt: int) -> CensusArtifact:
    """Validate one successful fixed source-census receipt at the caller's HEAD."""
    repo = _repo_root(repo)
    if type(head) is not str or _HEX_40.fullmatch(head) is None:
        raise CensusValidationError("head must be a lowercase 40-hex commit")
    if type(attempt) is not int or not 1 <= attempt <= 99:
        raise CensusValidationError("attempt must be an integer in 1..99")
    if _head(repo) != head or _clean_status(repo) != b"":
        raise CensusValidationError("repository must have the requested clean HEAD before census validation")

    paths = _paths(head, attempt)
    if paths.package.is_symlink() or not paths.package.is_dir():
        raise CensusValidationError("derived census package must be an existing nonsymlink directory")
    inventory = _compiler_inventory(repo)
    compiler_paths = {row["path"] for row in inventory}
    binding_raw = _regular_file(paths.binding, 1024 * 1024, "source-census root binding")
    _validate_binding(binding_raw, repo, head, inventory)

    plan_raw = _regular_file(paths.plan, MAX_PLAN_BYTES, "source-census plan")
    plan = _object(_parse_json(plan_raw, MAX_PLAN_BYTES, "source-census plan"), "source-census plan")
    input_paths = _fixed_input_paths(repo, paths, compiler_paths)
    observed_inputs = _snapshot_inputs(repo, paths, compiler_paths, input_paths)
    plan_sha = _sha(plan_raw)
    _validate_plan(
        plan,
        repo=repo,
        head=head,
        paths=paths,
        binding_raw=binding_raw,
        inventory=inventory,
        input_paths=input_paths,
        observed_inputs=observed_inputs,
    )

    record_raw = _regular_file(paths.record, MAX_RECORD_BYTES, "source-census run record")
    stdout_raw = _regular_file(paths.stdout, MAX_RAW_BYTES, "source-census producer stdout")
    stderr_raw = _regular_file(paths.stderr, MAX_RAW_BYTES, "source-census producer stderr")
    manifest_raw = _regular_file(paths.manifest, MAX_MANIFEST_BYTES, "fresh source manifest")
    if len(stdout_raw) + len(stderr_raw) > MAX_RAW_BYTES:
        raise CensusValidationError("combined producer raw streams exceed 1 MiB")
    record_sha = _sha(record_raw)
    manifest_sha = _sha(manifest_raw)
    record = _object(_parse_json(record_raw, MAX_RECORD_BYTES, "source-census run record"), "source-census run record")
    if any(key == "error" or key.endswith("_error") for key in record):
        raise CensusValidationError("source-census run record contains an error or post-run failure field")
    if (
        record.get("schema") != "adamas-v2-committed-source-census-run/v1"
        or record.get("phase") != "complete"
        or record.get("status") != "committed_literal_source_manifest_published"
    ):
        raise CensusValidationError("source-census run record is not a completed fixed run")
    for key in ("success", "inputs_stable", "git_status_stable", "raw_receipt_complete", "child_launched"):
        if record.get(key) is not True:
            raise CensusValidationError(f"source-census run record {key} is not explicitly true")
    for key in ("timed_out", "whole_timeout", "output_limit_exceeded"):
        if record.get(key) is not False:
            raise CensusValidationError(f"source-census run record {key} is not explicitly false")
    if any(key in record for key in ("inputs_before", "inputs_after", "before_inputs", "after_inputs")):
        raise CensusValidationError("source-census run record must not substitute before/after input arrays")
    if record.get("operation_label") != "current-v4-source-census":
        raise CensusValidationError("source-census run record operation label differs")
    if record.get("head_expected") != head or record.get("head_before") != head or record.get("head_after") != head:
        raise CensusValidationError("source-census run record HEAD binding differs")
    if record.get("git_status_before_sha256") != _sha(b"") or record.get("git_status_after_sha256") != _sha(b""):
        raise CensusValidationError("source-census run record does not bind empty before/after Git status")
    if record.get("plan_path") != str(paths.plan) or record.get("plan_sha256") != plan_sha:
        raise CensusValidationError("source-census run record does not bind the actual plan bytes")
    if record.get("record_path") != str(paths.record):
        raise CensusValidationError("source-census run record path differs from its derived location")
    if (
        _integer(record.get("input_count"), "run input count", minimum=1, maximum=MAX_INPUTS) != plan.get("input_count")
        or record.get("input_snapshot_sha256") != plan.get("input_snapshot_sha256")
    ):
        raise CensusValidationError("source-census run record input snapshot differs from its plan")
    if record.get("producer_path") != str(paths.producer):
        raise CensusValidationError("source-census run record producer path differs")
    producer_input = next(row for row in observed_inputs if row["path"] == str(paths.producer))
    if record.get("producer_sha256") != producer_input["sha256"]:
        raise CensusValidationError("source-census run record producer bytes differ from the plan")
    expected_argv = plan["producer"]["argv"]
    expected_env = plan["producer"]["environment"]
    if record.get("argv") != expected_argv or record.get("environment_allowlist") != expected_env:
        raise CensusValidationError("source-census run record argv/environment differs from the fixed plan")
    _finite_number(record.get("elapsed_seconds"), "whole-run elapsed time", MAX_WHOLE_SECONDS)
    if (
        _integer(record.get("whole_timeout_seconds"), "whole timeout seconds", minimum=1, maximum=MAX_WHOLE_SECONDS) != MAX_WHOLE_SECONDS
        or _integer(record.get("child_timeout_max_seconds"), "child timeout maximum seconds", minimum=1, maximum=MAX_CHILD_SECONDS) != MAX_CHILD_SECONDS
        or _integer(record.get("post_reserve_seconds"), "post reserve seconds", minimum=0, maximum=POST_RESERVE_SECONDS) != POST_RESERVE_SECONDS
    ):
        raise CensusValidationError("source-census run record timeout bounds differ")
    if _integer(record.get("combined_raw_cap_bytes"), "combined raw cap bytes", minimum=1, maximum=MAX_RAW_BYTES) != MAX_RAW_BYTES:
        raise CensusValidationError("source-census run record raw cap differs")
    fresh = _object(record.get("fresh_manifest"), "run fresh manifest row", {"path", "bytes", "sha256"})
    if (
        type(fresh["path"]) is not str
        or fresh["path"] != str(paths.manifest)
        or _integer(fresh["bytes"], "run fresh manifest bytes", maximum=MAX_MANIFEST_BYTES) != len(manifest_raw)
        or _digest(fresh["sha256"], "run fresh manifest digest") != manifest_sha
    ):
        raise CensusValidationError("source-census run record does not bind the actual manifest bytes")
    children = _object(record.get("children"), "run children")
    child = _object(children.get("producer"), "producer child")
    expected_child_fields = {
        "exit_code", "timed_out", "whole_timeout", "output_limit_exceeded", "elapsed_seconds",
        "total_output_bytes_observed", "child_timeout_seconds", "stdout", "stderr",
        "raw_bytes_captured", "raw_bytes_observed",
    }
    if set(child) != expected_child_fields or set(children) != {"producer"}:
        raise CensusValidationError("producer child has missing, extra, error, or post-run fields")
    if type(child.get("exit_code")) is not int or child.get("exit_code") != 0:
        raise CensusValidationError("producer child did not exit with integer status zero")
    for key in ("timed_out", "whole_timeout", "output_limit_exceeded"):
        if child.get(key) is not False:
            raise CensusValidationError(f"producer child {key} is not explicitly false")
    child_elapsed = _finite_number(child.get("elapsed_seconds"), "producer child elapsed time", MAX_CHILD_SECONDS)
    _row_exact(child.get("stdout"), path=paths.stdout, raw=stdout_raw, label="producer stdout raw row")
    _row_exact(child.get("stderr"), path=paths.stderr, raw=stderr_raw, label="producer stderr raw row")
    raw_total = len(stdout_raw) + len(stderr_raw)
    observed_total = _integer(child.get("total_output_bytes_observed"), "producer total output bytes observed", maximum=MAX_RAW_BYTES)
    if observed_total != raw_total:
        raise CensusValidationError("producer observed output count differs from captured raw streams")
    child_timeout = _integer(child.get("child_timeout_seconds"), "producer child timeout seconds", minimum=1, maximum=MAX_CHILD_SECONDS)
    if child_elapsed > child_timeout:
        raise CensusValidationError("producer child elapsed time exceeds its recorded timeout budget")
    if _integer(child.get("raw_bytes_observed"), "producer raw bytes observed", maximum=MAX_RAW_BYTES) != observed_total:
        raise CensusValidationError("producer raw-bytes-observed does not bind run_raw observation")
    if _integer(child.get("raw_bytes_captured"), "producer raw bytes captured", maximum=MAX_RAW_BYTES) != raw_total:
        raise CensusValidationError("producer child raw byte count differs from actual streams")
    if _integer(record.get("raw_bytes_captured"), "run raw bytes captured", maximum=MAX_RAW_BYTES) != raw_total:
        raise CensusValidationError("run raw byte count differs from actual streams")
    summary = _object(_parse_json(stdout_raw, MAX_RAW_BYTES, "producer stdout summary"), "producer stdout summary")
    if (
        summary.get("output") != str(paths.manifest)
        or summary.get("output_sha256") != manifest_sha
        or summary.get("head") != head
    ):
        raise CensusValidationError("producer stdout does not bind the derived manifest bytes and HEAD")

    manifest = _object(_parse_json(manifest_raw, MAX_MANIFEST_BYTES, "fresh source manifest"), "fresh source manifest")
    manifest_members, closure_sha = _manifest_identity(manifest, repo, head)
    manifest_rows_by_path = {row["path"]: row for row in manifest_members}
    inventory_by_path = {row["path"]: row for row in inventory}
    for relative, row in manifest_rows_by_path.items():
        if inventory_by_path.get(relative) != row:
            raise CensusValidationError(f"manifest member does not match tracked/live compiler source: {relative}")
    verified = _load_verified_manifest(repo, paths.manifest, manifest_sha, closure_sha, head)
    _check_verified_result(verified, manifest_sha, closure_sha, head, manifest_members)

    after_inputs = _snapshot_inputs(repo, paths, compiler_paths, input_paths)
    if after_inputs != observed_inputs:
        raise CensusValidationError("one or more census plan inputs changed during validation")
    if _head(repo) != head or _clean_status(repo) != b"":
        raise CensusValidationError("repository HEAD or clean status changed during census validation")

    return CensusArtifact(
        package=paths.package,
        plan_path=paths.plan,
        record_path=paths.record,
        manifest_path=paths.manifest,
        head=head,
        manifest_sha256=manifest_sha,
        closure_sha256=closure_sha,
        pin=PIN,
        member_count=len(manifest_members),
        plan_sha256=plan_sha,
        record_sha256=record_sha,
    )


__all__ = ["CensusArtifact", "CensusValidationError", "validate_census"]
