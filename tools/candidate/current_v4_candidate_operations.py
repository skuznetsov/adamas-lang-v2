"""Fixed, context-sealed operations for the current v4 candidate wire.

The owner-static gate remains the only child supervisor.  This module derives
operation identities, validates completed predecessors, builds the three
reviewed commands, and binds the repository's live clean-HEAD state to each
prepared context.
"""
from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime
from enum import Enum
import hashlib
import json
import math
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import types
from typing import Any


MODES = (
    "candidate-v4-view",
    "candidate-v4-full-capture",
    "candidate-v4-run-replay",
)

CONTEXT_SCHEMA = "adamas-v2-current-v4-operation-context/v1"
GATE_RECORD_PROFILE = "owner-static-native-gate-record-v1"
PRECHILD_PROFILE = "owner-static-native-prechild-v1"
PIN_VERSION = "1.21.1"
PIN_COMMIT = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
PIN_TREE = "730a7bb495489de56f9d9681e2f6fbcf86d64794"
EMPTY_SHA256 = hashlib.sha256(b"").hexdigest()
MAX_CONTEXT_BYTES = 256 * 1024
MAX_GATE_JSON_BYTES = 8 * 1024 * 1024
MAX_RAW_BYTES = 1024 * 1024
MAX_ROWS = 16_384
MAX_MEMBERS = 256
MAX_CENSUS_PLAN_BYTES = 256 * 1024
MAX_CENSUS_RECORD_BYTES = 256 * 1024
MAX_CENSUS_MANIFEST_BYTES = 1024 * 1024
MAX_VIEW_BYTES = 128 * 1024
MAX_RUN_INDEX_BYTES = 128 * 1024
MAX_MEMBER_ARTIFACT_BYTES = 16 * 1024 * 1024
MAX_RUN_ARTIFACT_BYTES = 256 * 1024 * 1024
WHOLE_SECONDS = 120
CHILD_SECONDS = 115
POST_RESERVE_SECONDS = 5
RAW_OUTPUT_CAP_BYTES = 1024 * 1024
PRIVATE_ENV_KEYS = {
    "PATH", "HOME", "TMPDIR", "TMP", "TEMP", "CRYSTAL_CACHE_DIR",
    "CRYSTAL_PATH", "LC_ALL", "SDKROOT", "DEVELOPER_DIR", "LLVM_CONFIG",
}

REPO = Path(__file__).resolve().parents[2]
GIT = Path("/opt/homebrew/bin/git")
GIT_TARGET = Path("/opt/homebrew/Cellar/git/2.55.0/bin/git")
PYTHON = Path("/opt/homebrew/Caskroom/miniconda/base/bin/python3.12")
CRYSTAL_RELATIVE = ".cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal"
SCHEMA_RELATIVE = "tools/candidate/source_closure_candidate_schema_v4.json"
MANIFEST_RELATIVE = "tools/candidate/source_closure_manifest.py"
SCHEMA_LOADER_RELATIVE = "tools/candidate/source_closure_candidate_schema.py"
WIRE_RELATIVE = "tools/candidate/source_closure_candidate_tree/wire.py"
VIEW_SCRIPT = "tools/candidate/source_closure_candidate_tree/prepare_verified_view.py"
CAPTURE_SCRIPT = "tools/candidate/source_closure_candidate_tree.cr"
REPLAY_SCRIPT = "tools/candidate/check_source_closure_candidate_run_v4.py"
MANIFEST_HELPERS = (
    "tools/candidate/_source_closure_manifest_types.py",
    "tools/candidate/_source_closure_manifest_io.py",
    "tools/candidate/_source_closure_manifest_metadata.py",
    "tools/candidate/_source_closure_manifest_graph.py",
)


class PolicyError(ValueError):
    """A fixed current-v4 operation input or identity failed validation."""


class CurrentStateError(ValueError):
    """The sealed context does not match live clean Git state."""

    def __init__(self, message: str, observed: dict[str, Any]):
        super().__init__(message)
        self.observed = dict(observed)


class Stage(Enum):
    VIEW = "candidate-v4-view"
    CAPTURE = "candidate-v4-full-capture"
    REPLAY = "candidate-v4-run-replay"


@dataclass(frozen=True)
class StageSelectors:
    stage: Stage
    census_attempt: int
    operation_attempt: int
    run_date: str
    view_attempt: int | None = None
    view_run_date: str | None = None
    capture_attempt: int | None = None
    capture_run_date: str | None = None


@dataclass(frozen=True)
class ContextArtifact:
    label: str
    path: Path
    run_dir: Path
    context_sha256: str
    document: dict[str, Any]


_HEX_40 = re.compile(r"[0-9a-f]{40}\Z")
_HEX_64 = re.compile(r"[0-9a-f]{64}\Z")
_CONTEXT_KEYS = {
    "schema", "status", "stage", "mode", "label", "run_date", "operation_attempt",
    "head", "census_attempt", "census_package", "plan_path", "plan_sha256",
    "record_path", "record_sha256", "manifest_path", "manifest_sha256",
    "closure_sha256", "member_count", "pin", "schema_path", "schema_sha256",
    "context_path", "run_dir", "expected_outputs", "predecessors",
}
_COMPLETION_KEYS = {
    "label", "stage", "mode", "run_date", "operation_attempt", "context_path",
    "context_sha256", "run_dir", "prechild_path", "prechild_sha256", "record_path",
    "record_sha256", "stdout_path", "stdout_bytes", "stdout_sha256", "stderr_path",
    "stderr_bytes", "stderr_sha256", "outputs", "primary_output_path",
    "primary_output_sha256",
}
_BASE_IDENTITY_KEYS = (
    "head", "census_attempt", "census_package", "plan_path", "plan_sha256",
    "record_path", "record_sha256", "manifest_path", "manifest_sha256",
    "closure_sha256", "member_count", "pin", "schema_path", "schema_sha256",
)


def _run_root(repo: Path) -> Path:
    return repo / ".cache/oracle/verification/owner-static-method/test-gate/runs"


def _context_root(repo: Path) -> Path:
    return _run_root(repo).parent / "contexts"


def _run_dir(repo: Path, label: str) -> Path:
    return _run_root(repo) / label


def _context_path(repo: Path, label: str) -> Path:
    return _context_root(repo) / f"{label}.json"


def _attempt(value: object, name: str) -> int:
    if type(value) is not int or not 1 <= value <= 99:
        raise PolicyError(f"{name} must be an integer in 1..99")
    return value


def _run_date(value: object, name: str) -> str:
    if type(value) is not str or re.fullmatch(r"[0-9]{8}", value) is None:
        raise PolicyError(f"{name} must be an explicit YYYYMMDD date")
    try:
        parsed = datetime.strptime(value, "%Y%m%d")
    except ValueError as exc:
        raise PolicyError(f"{name} is not a calendar date") from exc
    if parsed.strftime("%Y%m%d") != value:
        raise PolicyError(f"{name} is not canonical YYYYMMDD")
    return value


def _pair(attempt: object, date: object, name: str) -> tuple[int, str]:
    return _attempt(attempt, f"{name}_attempt"), _run_date(date, f"{name}_run_date")


def validate_selectors(value: StageSelectors) -> StageSelectors:
    if type(value) is not StageSelectors or type(value.stage) is not Stage:
        raise PolicyError("stage must be a closed Stage selector")
    _attempt(value.census_attempt, "census_attempt")
    _attempt(value.operation_attempt, "operation_attempt")
    _run_date(value.run_date, "run_date")
    has_view = value.view_attempt is not None or value.view_run_date is not None
    has_capture = value.capture_attempt is not None or value.capture_run_date is not None
    if value.stage is Stage.VIEW:
        if has_view or has_capture:
            raise PolicyError("VIEW does not accept predecessor selectors")
    elif value.stage is Stage.CAPTURE:
        if not has_view or has_capture:
            raise PolicyError("CAPTURE requires exactly one view predecessor")
        _pair(value.view_attempt, value.view_run_date, "view")
    elif value.stage is Stage.REPLAY:
        if not has_view or not has_capture:
            raise PolicyError("REPLAY requires view and capture predecessor pairs")
        _pair(value.view_attempt, value.view_run_date, "view")
        _pair(value.capture_attempt, value.capture_run_date, "capture")
    return value


def stage_label(stage: Stage, run_date: str, operation_attempt: int) -> str:
    if type(stage) is not Stage:
        raise PolicyError("unknown stage")
    date = _run_date(run_date, "run_date")
    attempt = _attempt(operation_attempt, "operation_attempt")
    return f"owner-static-{stage.value}-{date}-{attempt:02d}"


def _stage_for_mode(mode: object) -> Stage:
    if type(mode) is not str or mode not in MODES:
        raise PolicyError("unknown current-v4 operation mode")
    return next(stage for stage in Stage if stage.value == mode)


def _label_parts(mode: object, label: object) -> tuple[Stage, str, int]:
    stage = _stage_for_mode(mode)
    prefix = f"owner-static-{stage.value}-"
    if type(label) is not str or not label.startswith(prefix):
        raise PolicyError("gate label does not match the fixed current-v4 mode")
    suffix = label[len(prefix):]
    match = re.fullmatch(r"([0-9]{8})-([0-9]{2})", suffix)
    if match is None:
        raise PolicyError("gate label must end in YYYYMMDD-NN")
    date = _run_date(match.group(1), "label date")
    attempt = _attempt(int(match.group(2)), "label attempt")
    if label != stage_label(stage, date, attempt):
        raise PolicyError("gate label is not canonical")
    return stage, date, attempt


def _canonical_repo(repo: Path) -> Path:
    if not isinstance(repo, Path) or not repo.is_absolute() or Path(os.path.normpath(str(repo))) != repo:
        raise PolicyError("repository path must be canonical and absolute")
    try:
        if repo.resolve(strict=True) != repo or not repo.is_dir():
            raise PolicyError("repository path must be an existing nonsymlink directory")
    except OSError as exc:
        raise PolicyError(f"cannot validate repository path: {exc}") from exc
    return repo


def _open_directory(path: Path, label: str) -> int:
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    directory = getattr(os, "O_DIRECTORY", 0)
    if not nofollow or not directory or not path.is_absolute() or Path(os.path.normpath(str(path))) != path:
        raise PolicyError(f"{label} requires a canonical path and no-follow directory opens")
    fd = -1
    try:
        fd = os.open("/", os.O_RDONLY | directory | nofollow | getattr(os, "O_CLOEXEC", 0))
        for component in path.parts[1:]:
            if component in ("", ".", ".."):
                raise PolicyError(f"{label} has an unsafe path component")
            next_fd = os.open(
                component,
                os.O_RDONLY | directory | nofollow | getattr(os, "O_CLOEXEC", 0),
                dir_fd=fd,
            )
            os.close(fd)
            fd = next_fd
        return fd
    except PolicyError:
        if fd >= 0:
            os.close(fd)
        raise
    except OSError as exc:
        if fd >= 0:
            os.close(fd)
        raise PolicyError(f"cannot open nonsymlink {label}: {exc}") from exc


def _read_regular(path: Path, cap: int, label: str) -> bytes:
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    nonblocking = getattr(os, "O_NONBLOCK", 0)
    if type(cap) is not int or cap <= 0 or not nofollow or not nonblocking:
        raise PolicyError(f"{label} requires a positive cap and no-follow reads")
    if not path.is_absolute() or Path(os.path.normpath(str(path))) != path or path.name in ("", ".", ".."):
        raise PolicyError(f"{label} path must be canonical and absolute")
    parent_fd = file_fd = -1
    try:
        parent_fd = _open_directory(path.parent, f"{label} parent")
        file_fd = os.open(
            path.name,
            os.O_RDONLY | nofollow | nonblocking | getattr(os, "O_CLOEXEC", 0),
            dir_fd=parent_fd,
        )
        before = os.fstat(file_fd)
        if not stat.S_ISREG(before.st_mode) or before.st_size < 0 or before.st_size > cap:
            raise PolicyError(f"{label} is not a bounded regular file")
        chunks: list[bytes] = []
        size = 0
        while True:
            part = os.read(file_fd, min(65536, cap + 1 - size))
            if not part:
                break
            size += len(part)
            if size > cap:
                raise PolicyError(f"{label} exceeds its byte cap")
            chunks.append(part)
        after = os.fstat(file_fd)
        before_key = (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns, before.st_ctime_ns)
        after_key = (after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns, after.st_ctime_ns)
        if before_key != after_key or size != before.st_size:
            raise PolicyError(f"{label} changed while being read")
        return b"".join(chunks)
    except PolicyError:
        raise
    except OSError as exc:
        raise PolicyError(f"cannot read bounded regular {label}: {exc}") from exc
    finally:
        if file_fd >= 0:
            os.close(file_fd)
        if parent_fd >= 0:
            os.close(parent_fd)


def _strict_json(raw: bytes, label: str) -> Any:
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
            if depth > 64:
                raise PolicyError(f"{label} exceeds JSON depth 64")
        elif byte in (0x7D, 0x5D):
            depth -= 1
            if depth < 0:
                raise PolicyError(f"{label} has unbalanced JSON containers")
    if in_string or depth != 0:
        raise PolicyError(f"{label} has incomplete JSON text")

    def pairs(items: list[tuple[str, Any]]) -> dict[str, Any]:
        result: dict[str, Any] = {}
        for key, value in items:
            if key in result:
                raise PolicyError(f"{label} has duplicate JSON key {key!r}")
            result[key] = value
        return result

    try:
        return json.loads(
            raw.decode("utf-8", "strict"),
            object_pairs_hook=pairs,
            parse_constant=lambda value: (_ for _ in ()).throw(PolicyError(f"{label} has invalid constant {value}")),
        )
    except PolicyError:
        raise
    except (UnicodeDecodeError, json.JSONDecodeError, RecursionError) as exc:
        raise PolicyError(f"{label} is not strict UTF-8 JSON") from exc


def _sha(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def _git_state(repo: Path) -> dict[str, Any]:
    observed: dict[str, Any] = {
        "head": None,
        "git_status_bytes": None,
        "git_status_sha256": None,
        "context_sha256": None,
    }
    try:
        status = subprocess.run(
            [str(GIT), "status", "--porcelain=v1", "--untracked-files=all", "-z"],
            cwd=repo,
            env={"PATH": "/opt/homebrew/bin:/usr/bin:/bin", "HOME": "/private/tmp"},
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=5,
            check=True,
        ).stdout
        observed["git_status_bytes"] = len(status)
        observed["git_status_sha256"] = _sha(status)
    except (OSError, subprocess.SubprocessError) as exc:
        observed["observation_error"] = f"Git status failed: {type(exc).__name__}: {exc}"
        raise CurrentStateError("could not observe Git status", observed) from exc
    try:
        raw_head = subprocess.run(
            [str(GIT), "rev-parse", "HEAD"],
            cwd=repo,
            env={"PATH": "/opt/homebrew/bin:/usr/bin:/bin", "HOME": "/private/tmp"},
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=5,
            check=True,
        ).stdout
        head = raw_head.decode("ascii", "strict").strip()
        if _HEX_40.fullmatch(head) is None:
            raise ValueError("Git returned malformed HEAD")
        observed["head"] = head
    except (OSError, UnicodeError, ValueError, subprocess.SubprocessError) as exc:
        observed["observation_error"] = f"Git HEAD failed: {type(exc).__name__}: {exc}"
        raise CurrentStateError("could not observe Git HEAD", observed) from exc
    return observed


def observe_current_state(repo: Path) -> dict[str, Any]:
    """Return actual HEAD/status facts without requiring a context label."""
    return _git_state(_canonical_repo(repo))


def _fixed_census_paths(head: str, attempt: int) -> tuple[Path, Path, Path, Path, Path, Path]:
    if type(head) is not str or _HEX_40.fullmatch(head) is None:
        raise PolicyError("census package requires a lowercase 40-hex HEAD")
    number = _attempt(attempt, "census_attempt")
    package = Path("/private/tmp") / f"adamas-v2-current-v4-source-census-{head}-{number:02d}"
    plan = package / "census-preflight/plan.json"
    run = package / "census-run"
    record = run / "record.json"
    stdout = run / "producer.stdout.raw"
    stderr = run / "producer.stderr.raw"
    manifest = package / "static-local-manifest.json"
    return package, plan, record, stdout, stderr, manifest


def _validate_completion_shape(repo: Path, stage: Stage, row: Any) -> None:
    if type(row) is not dict or set(row) != _COMPLETION_KEYS:
        raise PolicyError(f"{stage.name} predecessor binding has an unsupported shape")
    mode = stage.value
    label, run_date, attempt = row.get("label"), row.get("run_date"), row.get("operation_attempt")
    if label != stage_label(stage, run_date, attempt) or row.get("mode") != mode or row.get("stage") != stage.name:
        raise PolicyError(f"{stage.name} predecessor label identity is inconsistent")
    if row.get("context_path") != str(_context_path(repo, label)) or row.get("run_dir") != str(_run_dir(repo, label)):
        raise PolicyError(f"{stage.name} predecessor paths are not derived from its label")
    run_dir = _run_dir(repo, label)
    if row.get("prechild_path") != str(run_dir / "prechild.json") or row.get("record_path") != str(run_dir / "record.json"):
        raise PolicyError(f"{stage.name} predecessor receipt paths are not fixed")
    if row.get("stdout_path") != str(run_dir / "stdout.raw") or row.get("stderr_path") != str(run_dir / "stderr.raw"):
        raise PolicyError(f"{stage.name} predecessor raw paths are not fixed")
    for key in ("context_sha256", "prechild_sha256", "record_sha256", "stdout_sha256", "stderr_sha256", "primary_output_sha256"):
        if type(row.get(key)) is not str or _HEX_64.fullmatch(row[key]) is None:
            raise PolicyError(f"{stage.name} predecessor has malformed {key}")
    for key in ("stdout_bytes", "stderr_bytes"):
        if type(row.get(key)) is not int or not 0 <= row[key] <= MAX_RAW_BYTES:
            raise PolicyError(f"{stage.name} predecessor has malformed {key}")
    outputs = row.get("outputs")
    if type(outputs) is not list or not 1 <= len(outputs) <= MAX_ROWS:
        raise PolicyError(f"{stage.name} predecessor output list is malformed")
    seen: set[str] = set()
    for output in outputs:
        if type(output) is not dict or set(output) != {"path", "bytes", "sha256"}:
            raise PolicyError(f"{stage.name} predecessor output row is malformed")
        path = output["path"]
        if type(path) is not str or not Path(path).is_absolute() or Path(os.path.normpath(path)) != Path(path) or path in seen:
            raise PolicyError(f"{stage.name} predecessor output path is malformed or duplicated")
        if type(output["bytes"]) is not int or output["bytes"] < 0:
            raise PolicyError(f"{stage.name} predecessor output byte length is malformed")
        if type(output["sha256"]) is not str or _HEX_64.fullmatch(output["sha256"]) is None:
            raise PolicyError(f"{stage.name} predecessor output digest is malformed")
        seen.add(path)
    primary = _primary_output_path(stage, run_dir)
    if row.get("primary_output_path") != str(primary):
        raise PolicyError(f"{stage.name} predecessor primary output path is not fixed")
    if stage is Stage.VIEW:
        if len(outputs) != 1 or outputs[0]["path"] != str(primary) or outputs[0]["sha256"] != row["primary_output_sha256"]:
            raise PolicyError("VIEW predecessor must bind exactly its verified-view bytes")
    elif stage is Stage.CAPTURE:
        if not any(output["path"] == str(primary) and output["sha256"] == row["primary_output_sha256"] for output in outputs):
            raise PolicyError("CAPTURE predecessor must bind its exact run-index bytes")
    else:
        raise PolicyError("REPLAY cannot be a successful predecessor")


def _primary_output_path(stage: Stage, run_dir: Path) -> Path:
    if stage is Stage.VIEW:
        return run_dir / "verified-view.json"
    if stage is Stage.CAPTURE:
        return run_dir / "candidate-run" / "run-index.json"
    raise PolicyError("REPLAY has no candidate output")


def _validate_context_shape(repo: Path, doc: Any, mode: str, label: str) -> dict[str, Any]:
    if type(doc) is not dict or set(doc) != _CONTEXT_KEYS:
        raise PolicyError("current-v4 context fields differ from the closed schema")
    stage, date, attempt = _label_parts(mode, label)
    if doc.get("schema") != CONTEXT_SCHEMA or doc.get("stage") != stage.name or doc.get("mode") != mode:
        raise PolicyError("current-v4 context schema or stage differs from the requested mode")
    if doc.get("status") != "PREPARED_ONLY":
        raise PolicyError("current-v4 context must remain a PREPARED_ONLY operation request")
    if doc.get("label") != label or doc.get("run_date") != date or type(doc.get("operation_attempt")) is not int or doc["operation_attempt"] != attempt:
        raise PolicyError("current-v4 context label/date/attempt identity is inconsistent")
    if type(doc.get("head")) is not str or _HEX_40.fullmatch(doc["head"]) is None:
        raise PolicyError("current-v4 context has malformed HEAD")
    census_attempt = _attempt(doc.get("census_attempt"), "context census_attempt")
    package, plan, record, _stdout, _stderr, manifest = _fixed_census_paths(doc["head"], census_attempt)
    if (doc.get("census_package"), doc.get("plan_path"), doc.get("record_path"), doc.get("manifest_path")) != tuple(map(str, (package, plan, record, manifest))):
        raise PolicyError("current-v4 context census paths are not derived from its HEAD and attempt")
    for key in ("plan_sha256", "record_sha256", "manifest_sha256", "closure_sha256", "schema_sha256"):
        if type(doc.get(key)) is not str or _HEX_64.fullmatch(doc[key]) is None:
            raise PolicyError(f"current-v4 context has malformed {key}")
    if type(doc.get("member_count")) is not int or not 1 <= doc["member_count"] <= MAX_MEMBERS:
        raise PolicyError("current-v4 context member count is outside the fixed dynamic cap")
    if doc.get("pin") != {"version": PIN_VERSION, "commit": PIN_COMMIT, "tree": PIN_TREE}:
        raise PolicyError("current-v4 context Pin tuple differs from the fixed source pin")
    if doc.get("schema_path") != str(repo / SCHEMA_RELATIVE):
        raise PolicyError("current-v4 context schema-map path is not fixed")
    run_dir = _run_dir(repo, label)
    context_path = _context_path(repo, label)
    if doc.get("run_dir") != str(run_dir) or doc.get("context_path") != str(context_path):
        raise PolicyError("current-v4 context/run paths are not derived from the label")
    expected = expected_outputs(mode, label, run_dir, repo)
    if doc.get("expected_outputs") != [str(path) for path in expected]:
        raise PolicyError("current-v4 context expected outputs differ from the fixed operation")
    predecessors = doc.get("predecessors")
    expected_keys = {Stage.VIEW: set(), Stage.CAPTURE: {"view"}, Stage.REPLAY: {"view", "capture"}}[stage]
    if type(predecessors) is not dict or set(predecessors) != expected_keys:
        raise PolicyError("current-v4 context predecessor roster differs from its stage")
    for key, pred_stage in (("view", Stage.VIEW), ("capture", Stage.CAPTURE)):
        if key in predecessors:
            _validate_completion_shape(repo, pred_stage, predecessors[key])
    if stage is Stage.CAPTURE:
        view = predecessors["view"]
        if view["mode"] != Stage.VIEW.value:
            raise PolicyError("CAPTURE does not bind a VIEW predecessor")
    if stage is Stage.REPLAY:
        view = predecessors["view"]
        capture = predecessors["capture"]
        if capture["mode"] != Stage.CAPTURE.value:
            raise PolicyError("REPLAY does not bind a CAPTURE predecessor")
    return doc


def _context(repo: Path, mode: str, label: str) -> tuple[dict[str, Any], bytes, str]:
    stage, _, _ = _label_parts(mode, label)
    path = _context_path(repo, label)
    raw = _read_regular(path, MAX_CONTEXT_BYTES, "current-v4 context")
    doc = _strict_json(raw, "current-v4 context")
    return _validate_context_shape(repo, doc, mode, label), raw, _sha(raw)


def require_current_state(mode: str, label: str, repo: Path) -> dict[str, Any]:
    """Require the context's exact HEAD and a truly empty live Git status."""
    root = _canonical_repo(repo)
    observed = _git_state(root)
    try:
        doc, _raw, context_sha256 = _context(root, mode, label)
        observed["context_sha256"] = context_sha256
    except (PolicyError, OSError, UnicodeError, ValueError) as exc:
        raise CurrentStateError(f"current-v4 context validation failed: {exc}", observed) from exc
    if observed.get("head") != doc["head"]:
        raise CurrentStateError("live Git HEAD differs from the context-bound HEAD", observed)
    if observed.get("git_status_bytes") != 0 or observed.get("git_status_sha256") != EMPTY_SHA256:
        raise CurrentStateError("live Git status is not empty", observed)
    return observed


def _safe_absent(path: Path, label: str) -> bool:
    parent_fd = _open_directory(path.parent, f"{label} parent")
    try:
        try:
            os.stat(path.name, dir_fd=parent_fd, follow_symlinks=False)
        except FileNotFoundError:
            return True
        return False
    except OSError as exc:
        raise PolicyError(f"cannot inspect {label}: {exc}") from exc
    finally:
        os.close(parent_fd)


def _ensure_directories(path: Path, label: str) -> None:
    if not path.is_absolute() or Path(os.path.normpath(str(path))) != path:
        raise PolicyError(f"{label} must be a canonical absolute path")
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    directory = getattr(os, "O_DIRECTORY", 0)
    if not nofollow or not directory:
        raise PolicyError("platform lacks no-follow directory creation")
    fd = os.open("/", os.O_RDONLY | directory | nofollow | getattr(os, "O_CLOEXEC", 0))
    try:
        for component in path.parts[1:]:
            try:
                next_fd = os.open(component, os.O_RDONLY | directory | nofollow | getattr(os, "O_CLOEXEC", 0), dir_fd=fd)
            except FileNotFoundError:
                os.mkdir(component, 0o700, dir_fd=fd)
                next_fd = os.open(component, os.O_RDONLY | directory | nofollow | getattr(os, "O_CLOEXEC", 0), dir_fd=fd)
            os.close(fd)
            fd = next_fd
    except OSError as exc:
        raise PolicyError(f"cannot create safe {label}: {exc}") from exc
    finally:
        os.close(fd)


def _write_exclusive(path: Path, raw: bytes) -> None:
    parent_fd = _open_directory(path.parent, "context output parent")
    fd = -1
    try:
        flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0)
        fd = os.open(path.name, flags, 0o600, dir_fd=parent_fd)
        view = memoryview(raw)
        while view:
            written = os.write(fd, view)
            if written <= 0:
                raise PolicyError("short write while sealing current-v4 context")
            view = view[written:]
        os.fsync(fd)
        os.fsync(parent_fd)
    except OSError as exc:
        raise PolicyError(f"cannot publish context without clobbering: {exc}") from exc
    finally:
        if fd >= 0:
            os.close(fd)
        os.close(parent_fd)


def _load_fixed_module(repo: Path, relative: str, role: str, cap: int) -> types.ModuleType:
    path = repo / relative
    raw = _read_regular(path, cap, f"fixed {role} source")
    digest = _sha(raw)
    name = f"_adamas_current_v4_{role}_{digest[:16]}"
    existing = sys.modules.get(name)
    if existing is not None:
        if getattr(existing, "__file__", None) != str(path):
            raise PolicyError(f"fixed {role} module identity was reused")
        return existing
    try:
        source = raw.decode("utf-8", "strict")
        code = compile(source, str(path), "exec", dont_inherit=True)
    except (UnicodeError, SyntaxError) as exc:
        raise PolicyError(f"cannot compile fixed {role} source: {exc}") from exc
    module = types.ModuleType(name)
    module.__file__ = str(path)
    module.__package__ = ""
    sys.modules[name] = module
    try:
        exec(code, module.__dict__)
    except BaseException:
        sys.modules.pop(name, None)
        raise
    if _read_regular(path, cap, f"fixed {role} source after load") != raw:
        sys.modules.pop(name, None)
        raise PolicyError(f"fixed {role} source changed while loading")
    return module


def _load_modules(repo: Path) -> types.SimpleNamespace:
    manifest = _load_fixed_module(repo, MANIFEST_RELATIVE, "manifest", 1024 * 1024)
    schema = _load_fixed_module(repo, SCHEMA_LOADER_RELATIVE, "schema", 256 * 1024)
    wire = _load_fixed_module(repo, WIRE_RELATIVE, "wire", 1024 * 1024)
    return types.SimpleNamespace(manifest=manifest, schema=schema, wire=wire)


def _validate_view_bytes(doc: dict[str, Any], repo: Path, path: Path, expected_sha256: str | None = None) -> tuple[bytes, dict[str, Any], types.SimpleNamespace, Any, dict[str, Any], str]:
    modules = _load_modules(repo)
    manifest = modules.manifest.load_verified_manifest(
        Path(doc["manifest_path"]),
        repo,
        expected_manifest_sha256=doc["manifest_sha256"],
        expected_closure_sha256=doc["closure_sha256"],
        expected_head=doc["head"],
        expected_pin=(PIN_VERSION, PIN_COMMIT, PIN_TREE),
    )
    schema, schema_sha = modules.schema.load_verified_schema_binding(repo, Path(doc["schema_path"]))
    if schema_sha != doc["schema_sha256"]:
        raise PolicyError("current-v4 schema-map bytes differ from the sealed context")
    raw = _read_regular(path, MAX_VIEW_BYTES, "verified view")
    digest = _sha(raw)
    if expected_sha256 is not None and digest != expected_sha256:
        raise PolicyError("verified view bytes differ from the sealed predecessor digest")
    pin = {"version": PIN_VERSION, "commit": PIN_COMMIT, "tree": PIN_TREE}
    view = modules.wire.validate_verified_view(
        raw,
        expected_sha256=digest,
        expected_manifest_sha256=doc["manifest_sha256"],
        expected_closure_sha256=doc["closure_sha256"],
        expected_head=doc["head"],
        expected_pin=pin,
        expected_schema_sha256=doc["schema_sha256"],
    )
    if view["view"] != manifest.verified_view():
        raise PolicyError("verified view differs from the caller-bound source manifest")
    if len(view["view"]["members"]) != doc["member_count"]:
        raise PolicyError("verified view dynamic member count differs from the census context")
    return raw, view, modules, manifest, schema, schema_sha


def _validate_capture_directory(doc: dict[str, Any], repo: Path, run_dir: Path, *, expected_index_sha256: str | None = None) -> tuple[dict[str, Any], types.SimpleNamespace]:
    pred = doc["predecessors"].get("view")
    if type(pred) is not dict:
        raise PolicyError("capture context lacks its exact verified-view predecessor")
    view_doc, _view_raw, _view_sha = _context(repo, Stage.VIEW.value, pred["label"])
    view_path = _primary_output_path(Stage.VIEW, _run_dir(repo, pred["label"]))
    _raw, verified_view, modules, _manifest, schema, schema_sha = _validate_view_bytes(
        view_doc, repo, view_path, expected_sha256=pred["primary_output_sha256"]
    )
    index_path = run_dir / "run-index.json"
    index_raw = _read_regular(index_path, MAX_RUN_INDEX_BYTES, "candidate run index")
    index_sha = _sha(index_raw)
    if expected_index_sha256 is not None and index_sha != expected_index_sha256:
        raise PolicyError("candidate run index differs from its sealed predecessor digest")
    index = modules.wire.validate_run_directory(
        run_dir,
        expected_index_sha256=index_sha,
        verified_view=verified_view,
        schema=schema,
        repo_root=repo,
        verified_schema_sha256=schema_sha,
    )
    if index.get("status") != "Complete" or len(index.get("members", [])) != doc["member_count"]:
        raise PolicyError("candidate run is not a complete dynamic-roster capture")
    return index, modules


def _walk_regular_outputs(root: Path, repo: Path) -> list[dict[str, Any]]:
    root_fd = _open_directory(root, "candidate output directory")
    file_paths: list[Path] = []
    stack: list[tuple[int, Path]] = [(root_fd, root)]
    visited = 0
    try:
        while stack:
            directory_fd, directory_path = stack.pop()
            try:
                for name in sorted(os.listdir(directory_fd)):
                    if name in (".", "..") or "/" in name:
                        raise PolicyError("candidate output contains an unsafe entry name")
                    visited += 1
                    if visited > MAX_ROWS:
                        raise PolicyError("candidate output tree exceeds its row cap")
                    info = os.stat(name, dir_fd=directory_fd, follow_symlinks=False)
                    path = directory_path / name
                    if stat.S_ISLNK(info.st_mode):
                        raise PolicyError(f"candidate output contains a symlink: {path}")
                    if stat.S_ISDIR(info.st_mode):
                        child_fd = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | getattr(os, "O_CLOEXEC", 0), dir_fd=directory_fd)
                        stack.append((child_fd, path))
                    elif stat.S_ISREG(info.st_mode):
                        file_paths.append(path)
                    else:
                        raise PolicyError(f"candidate output contains a nonregular entry: {path}")
            finally:
                os.close(directory_fd)
    except BaseException:
        for fd, _path in stack:
            try:
                os.close(fd)
            except OSError:
                pass
        raise
    rows: list[dict[str, Any]] = [{"path": root.relative_to(repo).as_posix(), "present": True, "kind": "directory"}]
    total = 0
    for path in sorted(file_paths, key=str):
        cap = MAX_RUN_INDEX_BYTES if path.name == "run-index.json" else MAX_MEMBER_ARTIFACT_BYTES
        raw = _read_regular(path, cap, "candidate output file")
        total += len(raw)
        if total > MAX_RUN_ARTIFACT_BYTES:
            raise PolicyError("candidate output bytes exceed the fixed run artifact cap")
        rows.append({
            "path": path.relative_to(repo).as_posix(),
            "present": True,
            "bytes": len(raw),
            "sha256": _sha(raw),
        })
    return rows


def _expected_rel_outputs(stage: Stage, label: str, repo: Path) -> list[str]:
    run_dir = _run_dir(repo, label)
    return [path.relative_to(repo).as_posix() for path in expected_outputs(stage.value, label, run_dir, repo)]


def expected_outputs(mode: str, gate_label: str, gate_run_dir: Path, repo: Path) -> tuple[Path, ...]:
    stage, _, _ = _label_parts(mode, gate_label)
    root = _canonical_repo(repo)
    expected_run = _run_dir(root, gate_label)
    if gate_run_dir != expected_run:
        raise PolicyError("gate run directory is not derived from its fixed label")
    if stage is Stage.VIEW:
        return (gate_run_dir / "verified-view.json",)
    if stage is Stage.CAPTURE:
        return (gate_run_dir / "candidate-run",)
    return ()


def prepare_capture_output_directory(
    mode: str,
    gate_label: str,
    gate_run_dir: Path,
    repo: Path,
) -> Path:
    """Exclusively create the one fixed CAPTURE output directory.

    The gate owns this transition immediately before child launch. The caller
    cannot select a destination, and an existing leaf is never inspected,
    reused, or removed.
    """
    root = _canonical_repo(repo)
    stage, _, _ = _label_parts(mode, gate_label)
    if stage is not Stage.CAPTURE:
        raise PolicyError("capture output directory preparation is CAPTURE-only")
    expected_run = _run_dir(root, gate_label)
    if gate_run_dir != expected_run:
        raise PolicyError("gate run directory is not derived from its fixed CAPTURE label")
    target = expected_outputs(mode, gate_label, gate_run_dir, root)[0]
    parent_fd = _open_directory(gate_run_dir, "capture gate run directory")
    try:
        try:
            os.mkdir(target.name, mode=0o700, dir_fd=parent_fd)
        except FileExistsError as exc:
            raise PolicyError("fixed candidate capture output already exists") from exc
        os.fsync(parent_fd)
    except OSError as exc:
        raise PolicyError(f"cannot exclusively prepare candidate capture output: {exc}") from exc
    finally:
        os.close(parent_fd)
    return target


def _collect_output_rows(mode: str, label: str, run_dir: Path, repo: Path) -> list[dict[str, Any]]:
    stage = _stage_for_mode(mode)
    expected = expected_outputs(mode, label, run_dir, repo)
    rows: list[dict[str, Any]] = []
    for target in expected:
        if _safe_absent(target, "operation output"):
            rows.append({"path": target.relative_to(repo).as_posix(), "present": False})
            continue
        if stage is Stage.VIEW:
            raw = _read_regular(target, MAX_VIEW_BYTES, "verified view output")
            doc, _context_raw, _context_digest = _context(repo, mode, label)
            _validate_view_bytes(doc, repo, target)
            rows.append({"path": target.relative_to(repo).as_posix(), "present": True, "kind": "file"})
            rows.append({"path": target.relative_to(repo).as_posix(), "present": True, "bytes": len(raw), "sha256": _sha(raw)})
        else:
            doc, _context_raw, _context_digest = _context(repo, mode, label)
            _validate_capture_directory(doc, repo, target)
            rows.extend(_walk_regular_outputs(target, repo))
    return rows


def output_rows(mode: str, gate_label: str, gate_run_dir: Path, repo: Path) -> list[dict[str, Any]]:
    """Return gate-compatible output rows after bounded wire validation."""
    root = _canonical_repo(repo)
    if gate_run_dir != _run_dir(root, gate_label):
        raise PolicyError("gate run directory is not derived from its fixed label")
    if _stage_for_mode(mode) is Stage.REPLAY:
        return []
    return _collect_output_rows(mode, gate_label, gate_run_dir, root)


def _validate_snapshot_rows(rows: Any, label: str) -> list[dict[str, Any]]:
    if type(rows) is not list or len(rows) > MAX_ROWS:
        raise PolicyError(f"{label} is not a bounded row array")
    result: list[dict[str, Any]] = []
    seen: set[str] = set()
    for row in rows:
        if type(row) is not dict or set(row) != {"path", "bytes", "sha256"}:
            raise PolicyError(f"{label} row is malformed")
        path = row["path"]
        if type(path) is not str or not Path(path).is_absolute() or Path(os.path.normpath(path)) != Path(path) or path in seen:
            raise PolicyError(f"{label} contains a duplicate or malformed path")
        if type(row["bytes"]) is not int or row["bytes"] < 0:
            raise PolicyError(f"{label} row has an invalid byte count")
        if type(row["sha256"]) is not str or _HEX_64.fullmatch(row["sha256"]) is None:
            raise PolicyError(f"{label} row has an invalid digest")
        seen.add(path)
        result.append(row)
    return result


def _snapshot_digest(rows: list[dict[str, Any]]) -> str:
    raw = json.dumps(rows, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return _sha(raw)


def _hash_snapshot_file(path: Path, expected_bytes: int, label: str) -> str:
    """Hash one recorded input without following its final path component."""
    if type(expected_bytes) is not int or expected_bytes < 0:
        raise PolicyError(f"{label} has an invalid expected byte count")
    if not path.is_absolute() or Path(os.path.normpath(str(path))) != path or path.name in ("", ".", ".."):
        raise PolicyError(f"{label} path must be canonical and absolute")
    parent_fd = file_fd = -1
    try:
        parent_fd = _open_directory(path.parent, f"{label} parent")
        file_fd = os.open(
            path.name,
            os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | getattr(os, "O_CLOEXEC", 0),
            dir_fd=parent_fd,
        )
        before = os.fstat(file_fd)
        if not stat.S_ISREG(before.st_mode) or before.st_size != expected_bytes:
            raise PolicyError(f"{label} no longer matches its recorded regular-file size")
        digest = hashlib.sha256()
        size = 0
        while True:
            chunk = os.read(file_fd, min(1024 * 1024, expected_bytes + 1 - size))
            if not chunk:
                break
            size += len(chunk)
            if size > expected_bytes:
                raise PolicyError(f"{label} grew beyond its recorded byte count")
            digest.update(chunk)
        after = os.fstat(file_fd)
        before_key = (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns, before.st_ctime_ns)
        after_key = (after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns, after.st_ctime_ns)
        if before_key != after_key or size != expected_bytes:
            raise PolicyError(f"{label} changed while being re-read")
        return digest.hexdigest()
    except PolicyError:
        raise
    except OSError as exc:
        raise PolicyError(f"cannot safely re-read {label}: {exc}") from exc
    finally:
        if file_fd >= 0:
            os.close(file_fd)
        if parent_fd >= 0:
            os.close(parent_fd)


def _rehash_snapshot_inputs(rows: list[dict[str, Any]], repo: Path, label: str) -> None:
    """Recheck a predecessor's full input snapshot, including gate toolchain links.

    Repository sources and operation artifacts must remain nonsymlink files.
    Historical external toolchain rows may retain their declared symlink path,
    but only when the resolved regular target is also explicitly present in
    the same gate snapshot.
    """
    bound_paths = {Path(row["path"]) for row in rows}
    for row in rows:
        path = Path(row["path"])
        try:
            resolved = path.resolve(strict=True)
        except OSError as exc:
            raise PolicyError(f"{label} input path no longer resolves: {path}: {exc}") from exc
        if resolved != path:
            if path.is_relative_to(repo):
                raise PolicyError(f"{label} repository input unexpectedly resolves through a symlink: {path}")
            if resolved not in bound_paths:
                raise PolicyError(f"{label} external symlink target is absent from the recorded closure: {path}")
            path = resolved
        if _hash_snapshot_file(path, row["bytes"], f"{label} input {row['path']}") != row["sha256"]:
            raise PolicyError(f"{label} input bytes differ from their predecessor snapshot: {row['path']}")


def _context_base_matches(context: dict[str, Any], expected: dict[str, Any]) -> None:
    for key in _BASE_IDENTITY_KEYS:
        if context.get(key) != expected.get(key):
            raise PolicyError(f"predecessor identity differs at {key}")


def _build_command(mode: str, label: str, run_dir: Path, repo: Path, doc: dict[str, Any]) -> list[str]:
    stage = _stage_for_mode(mode)
    py = [str(PYTHON), "-I", "-B", "-S"]
    pin = doc["pin"]
    common = [
        "--manifest", doc["manifest_path"],
        "--manifest-sha256", doc["manifest_sha256"],
        "--closure-sha256", doc["closure_sha256"],
        "--head", doc["head"],
        "--pin-version", pin["version"],
        "--pin-commit", pin["commit"],
        "--pin-tree", pin["tree"],
        "--schema-map", doc["schema_path"],
    ]
    if stage is Stage.VIEW:
        return py + [
            VIEW_SCRIPT,
            "--repo-root", str(repo),
            *common,
            "--output", str(run_dir / "verified-view.json"),
        ]
    view = doc["predecessors"]["view"]
    view_path = view["primary_output_path"]
    if stage is Stage.CAPTURE:
        return [
            str(repo / CRYSTAL_RELATIVE), CAPTURE_SCRIPT,
            "--repo-root", str(repo),
            "--verified-view", view_path,
            "--view-sha256", view["primary_output_sha256"],
            "--output-dir", str(run_dir / "candidate-run"),
            "--manifest-sha256", doc["manifest_sha256"],
            "--closure-sha256", doc["closure_sha256"],
            "--head", doc["head"],
            "--pin-version", pin["version"],
            "--pin-commit", pin["commit"],
            "--pin-tree", pin["tree"],
            "--schema-sha256", doc["schema_sha256"],
        ]
    capture = doc["predecessors"]["capture"]
    return py + [
        REPLAY_SCRIPT,
        "--repo-root", str(repo),
        *common,
        "--schema-sha256", doc["schema_sha256"],
        "--verified-view", view_path,
        "--view-sha256", view["primary_output_sha256"],
        "--run-dir", str(_run_dir(repo, capture["label"]) / "candidate-run"),
        "--index-sha256", capture["primary_output_sha256"],
    ]


def _validate_gate_receipt(
    stage: Stage,
    label: str,
    context: dict[str, Any],
    context_sha: str,
    repo: Path,
) -> tuple[dict[str, Any], dict[str, Any], bytes, bytes, list[dict[str, Any]], dict[str, Any]]:
    run_dir = _run_dir(repo, label)
    prechild_path = run_dir / "prechild.json"
    record_path = run_dir / "record.json"
    prechild_raw = _read_regular(prechild_path, MAX_GATE_JSON_BYTES, "predecessor prechild metadata")
    record_raw = _read_regular(record_path, MAX_GATE_JSON_BYTES, "predecessor gate record")
    prechild = _strict_json(prechild_raw, "predecessor prechild metadata")
    record = _strict_json(record_raw, "predecessor gate record")
    if type(prechild) is not dict or type(prechild.get("schema")) is not int or prechild["schema"] != 1 or prechild.get("profile") != PRECHILD_PROFILE:
        raise PolicyError("predecessor prechild profile is unsupported")
    if type(record) is not dict or type(record.get("schema")) is not int or record["schema"] != 1 or record.get("profile") != GATE_RECORD_PROFILE:
        raise PolicyError("predecessor gate record profile is unsupported")
    if (prechild.get("label"), prechild.get("mode"), prechild.get("head"), prechild.get("cwd")) != (label, stage.value, context["head"], str(repo)):
        raise PolicyError("predecessor prechild identity differs from the fixed operation")
    if (record.get("label"), record.get("mode"), record.get("head_before"), record.get("head_after")) != (label, stage.value, context["head"], context["head"]):
        raise PolicyError("predecessor record identity or HEAD is not stable")
    expected_argv = _build_command(stage.value, label, run_dir, repo, context)
    if prechild.get("argv") != expected_argv or record.get("argv") != expected_argv:
        raise PolicyError("predecessor argv differs from its fixed context-derived command")
    selected = {
        Stage.VIEW: [VIEW_SCRIPT],
        Stage.CAPTURE: [CAPTURE_SCRIPT],
        Stage.REPLAY: [REPLAY_SCRIPT],
    }[stage]
    if prechild.get("selected_paths") != selected or record.get("selected_paths") != selected:
        raise PolicyError("predecessor selected paths differ from the fixed operation")
    expected_rel = _expected_rel_outputs(stage, label, repo)
    if prechild.get("expected_outputs") != expected_rel or record.get("expected_outputs") != expected_rel:
        raise PolicyError("predecessor expected outputs differ from the fixed operation")
    for row, source in ((prechild, "prechild"), (record, "record")):
        for key, expected in (
            ("child_timeout_max_seconds", CHILD_SECONDS),
            ("whole_run_timeout_seconds", WHOLE_SECONDS),
            ("post_reserve_seconds", POST_RESERVE_SECONDS),
            ("combined_raw_output_cap_bytes", RAW_OUTPUT_CAP_BYTES),
        ):
            if type(row.get(key)) is not int or row[key] != expected:
                raise PolicyError(f"predecessor {source} {key} differs from the fixed cap")
    if prechild.get("private_env_keys") != sorted(PRIVATE_ENV_KEYS) or record.get("private_env_keys") != sorted(PRIVATE_ENV_KEYS):
        raise PolicyError("predecessor private environment key roster differs from the fixed gate")
    if record.get("inputs_stable") is not True:
        raise PolicyError("predecessor gate inputs were not stable")
    before = _validate_snapshot_rows(record.get("before"), "predecessor before snapshot")
    after = _validate_snapshot_rows(record.get("after"), "predecessor after snapshot")
    inputs = _validate_snapshot_rows(prechild.get("inputs"), "predecessor prechild inputs")
    record_input_count = record.get("input_count")
    prechild_input_count = prechild.get("input_count")
    if (
        type(record_input_count) is not int or not 1 <= record_input_count <= MAX_ROWS
        or type(prechild_input_count) is not int or not 1 <= prechild_input_count <= MAX_ROWS
        or len(before) != record_input_count or len(inputs) != prechild_input_count
    ):
        raise PolicyError("predecessor input row count is inconsistent")
    if before != after or before != inputs or prechild_input_count != record_input_count:
        raise PolicyError("predecessor input snapshots differ across preflight and completion")
    if record.get("input_snapshot_sha256") != _snapshot_digest(before) or prechild.get("input_snapshot_sha256") != _snapshot_digest(inputs):
        raise PolicyError("predecessor input snapshot digest is inconsistent")
    _rehash_snapshot_inputs(before, repo, "predecessor")
    result = record.get("result")
    if type(result) is not dict or type(result.get("exit_code")) is not int or result.get("exit_code") != 0:
        raise PolicyError("predecessor child did not exit with integer status zero")
    if set(result) != {
        "exit_code", "timed_out", "whole_timeout", "output_limit_exceeded",
        "elapsed_seconds", "total_output_bytes_observed", "child_timeout_seconds",
    }:
        raise PolicyError("predecessor result fields differ from the fixed successful gate receipt")
    elapsed = result.get("elapsed_seconds")
    child_timeout = result.get("child_timeout_seconds")
    observed_output_bytes = result.get("total_output_bytes_observed")
    try:
        elapsed_is_finite = type(elapsed) in (int, float) and math.isfinite(elapsed)
    except OverflowError:
        elapsed_is_finite = False
    if (
        not elapsed_is_finite
        or elapsed < 0
        or type(child_timeout) is not int
        or not 1 <= child_timeout <= CHILD_SECONDS
        or elapsed > min(WHOLE_SECONDS, CHILD_SECONDS, child_timeout)
        or type(observed_output_bytes) is not int
        or not 0 <= observed_output_bytes <= RAW_OUTPUT_CAP_BYTES
    ):
        raise PolicyError("predecessor observed runtime or child bounds are malformed")
    for key in ("timed_out", "whole_timeout", "output_limit_exceeded"):
        if result.get(key) is not False:
            raise PolicyError(f"predecessor child lacks explicit false {key}")
    for key in ("output_collection_error", "post_input_snapshot_error", "post_head_error"):
        if key in result:
            raise PolicyError(f"predecessor has a failure field: {key}")
    for key in ("current_state_preflight_error", "current_state_prelaunch_error", "current_state_after_child_error"):
        if record.get(key) is not None:
            raise PolicyError(f"predecessor has a current-state failure field: {key}")
    expected_state = {
        "head": context["head"],
        "git_status_bytes": 0,
        "git_status_sha256": EMPTY_SHA256,
        "context_sha256": context_sha,
    }
    for key in ("current_state_preflight", "current_state_prelaunch", "current_state_after_child"):
        if record.get(key) != expected_state:
            raise PolicyError(f"predecessor {key} does not prove the exact clean context-bound state")
    if prechild.get("current_state_preflight") != expected_state or prechild.get("current_state_prelaunch") != expected_state:
        raise PolicyError("predecessor prechild does not bind stable clean current-v4 state")
    stdout_path, stderr_path = run_dir / "stdout.raw", run_dir / "stderr.raw"
    stdout = _read_regular(stdout_path, MAX_RAW_BYTES, "predecessor stdout raw")
    stderr = _read_regular(stderr_path, MAX_RAW_BYTES, "predecessor stderr raw")
    if len(stdout) + len(stderr) > MAX_RAW_BYTES:
        raise PolicyError("predecessor raw output exceeds the combined 1 MiB cap")
    if observed_output_bytes != len(stdout) + len(stderr):
        raise PolicyError("predecessor observed raw output count differs from captured bytes")
    for key, raw in (("stdout_bytes", stdout), ("stderr_bytes", stderr)):
        count = record.get(key)
        if type(count) is not int or count != len(raw):
            raise PolicyError(f"predecessor {key} is not an exact integer byte count")
    if (record.get("stdout_bytes"), record.get("stdout_sha256")) != (len(stdout), _sha(stdout)):
        raise PolicyError("predecessor stdout bytes differ from the gate receipt")
    if (record.get("stderr_bytes"), record.get("stderr_sha256")) != (len(stderr), _sha(stderr)):
        raise PolicyError("predecessor stderr bytes differ from the gate receipt")
    outputs = _collect_output_rows(stage.value, label, run_dir, repo)
    if record.get("outputs") != outputs:
        raise PolicyError("predecessor output rows differ from re-read output bytes")
    return prechild, record, stdout, stderr, outputs, {"prechild_raw": prechild_raw, "record_raw": record_raw}


def _completion_for(stage: Stage, run_date: str, attempt: int, expected: dict[str, Any], repo: Path) -> tuple[dict[str, Any], dict[str, Any]]:
    label = stage_label(stage, run_date, attempt)
    context_path = _context_path(repo, label)
    run_dir = _run_dir(repo, label)
    context_doc, context_raw, context_sha = _context(repo, stage.value, label)
    _context_base_matches(context_doc, expected)
    _validate_context_dependencies(context_doc, repo)
    prechild, record, stdout, stderr, output_rows_value, raws = _validate_gate_receipt(stage, label, context_doc, context_sha, repo)
    if stage is Stage.VIEW:
        view_path = _primary_output_path(stage, run_dir)
        view_raw = _read_regular(view_path, MAX_VIEW_BYTES, "predecessor verified view")
        _validate_view_bytes(context_doc, repo, view_path)
        output_files = [{"path": str(view_path), "bytes": len(view_raw), "sha256": _sha(view_raw)}]
        primary_path, primary_sha = view_path, _sha(view_raw)
    elif stage is Stage.CAPTURE:
        candidate_dir = run_dir / "candidate-run"
        index, _modules = _validate_capture_directory(context_doc, repo, candidate_dir)
        index_path = candidate_dir / "run-index.json"
        index_raw = _read_regular(index_path, MAX_RUN_INDEX_BYTES, "predecessor run index")
        output_files = []
        for row in output_rows_value:
            if row.get("present") is True and "bytes" in row:
                output_files.append({
                    "path": str(repo / row["path"]),
                    "bytes": row["bytes"],
                    "sha256": row["sha256"],
                })
        primary_path, primary_sha = index_path, _sha(index_raw)
        if index.get("status") != "Complete":
            raise PolicyError("predecessor candidate capture is not complete")
    else:
        raise PolicyError("REPLAY cannot be used as an operation predecessor")
    descriptor = {
        "label": label,
        "stage": stage.name,
        "mode": stage.value,
        "run_date": run_date,
        "operation_attempt": attempt,
        "context_path": str(context_path),
        "context_sha256": context_sha,
        "run_dir": str(run_dir),
        "prechild_path": str(run_dir / "prechild.json"),
        "prechild_sha256": _sha(raws["prechild_raw"]),
        "record_path": str(run_dir / "record.json"),
        "record_sha256": _sha(raws["record_raw"]),
        "stdout_path": str(run_dir / "stdout.raw"),
        "stdout_bytes": len(stdout),
        "stdout_sha256": _sha(stdout),
        "stderr_path": str(run_dir / "stderr.raw"),
        "stderr_bytes": len(stderr),
        "stderr_sha256": _sha(stderr),
        "outputs": output_files,
        "primary_output_path": str(primary_path),
        "primary_output_sha256": primary_sha,
    }
    _validate_completion_shape(repo, stage, descriptor)
    return descriptor, context_doc


def _resolve_predecessors(doc: dict[str, Any], repo: Path) -> dict[str, dict[str, Any]]:
    stage = Stage[doc["stage"]]
    resolved: dict[str, dict[str, Any]] = {}
    specs: list[tuple[str, Stage]] = []
    if stage in (Stage.CAPTURE, Stage.REPLAY):
        specs.append(("view", Stage.VIEW))
    if stage is Stage.REPLAY:
        specs.append(("capture", Stage.CAPTURE))
    for key, predecessor_stage in specs:
        binding = doc["predecessors"][key]
        run_date = _run_date(binding["run_date"], f"{key} run date")
        attempt = _attempt(binding["operation_attempt"], f"{key} attempt")
        if binding["label"] != stage_label(predecessor_stage, run_date, attempt):
            raise PolicyError(f"{key} predecessor selector differs from its derived label")
        fresh, pred_doc = _completion_for(predecessor_stage, run_date, attempt, doc, repo)
        if fresh != binding:
            raise PolicyError(f"{key} predecessor bytes or receipt changed after context creation")
        resolved[key] = fresh
        if key == "capture":
            capture_view = pred_doc["predecessors"].get("view")
            if capture_view != doc["predecessors"].get("view"):
                raise PolicyError("REPLAY capture does not bind the exact same view selected by replay")
    return resolved


def command(mode: str, label: str, run_dir: Path, repo: Path) -> list[str]:
    """Return only argv derived from a sealed context and validated predecessors."""
    root = _canonical_repo(repo)
    if run_dir != _run_dir(root, label):
        raise PolicyError("gate run directory is not derived from its fixed label")
    state = require_current_state(mode, label, root)
    doc, _raw, context_sha = _context(root, mode, label)
    if state.get("context_sha256") != context_sha:
        raise PolicyError("context changed after current-state validation")
    _validate_context_dependencies(doc, root)
    _resolve_predecessors(doc, root)
    return _build_command(mode, label, run_dir, root, doc)


def _completion_binding_paths(row: dict[str, Any]) -> set[Path]:
    paths = {
        Path(row["context_path"]), Path(row["prechild_path"]), Path(row["record_path"]),
        Path(row["stdout_path"]), Path(row["stderr_path"]),
    }
    paths.update(Path(output["path"]) for output in row["outputs"])
    return paths


def _fixed_operation_inputs(stage: Stage, repo: Path) -> set[Path]:
    relatives = {
        VIEW_SCRIPT, CAPTURE_SCRIPT, REPLAY_SCRIPT, MANIFEST_RELATIVE,
        SCHEMA_LOADER_RELATIVE, WIRE_RELATIVE, SCHEMA_RELATIVE,
        *MANIFEST_HELPERS,
        "tools/candidate/source_closure_candidate_tree/proc_literal_wire.py",
    }
    paths = {repo / relative for relative in relatives}
    paths.add(repo / "tools/candidate/current_v4_census_validation.py")
    if GIT == Path("/opt/homebrew/bin/git"):
        if GIT.resolve(strict=True) != GIT_TARGET:
            raise PolicyError("fixed Git link no longer resolves to its reviewed Homebrew executable")
        paths.update((GIT, GIT_TARGET))
    else:
        # Temporary-Git controls may patch GIT to a fixture executable. Keep
        # both its declared and resolved path in that isolated closure too.
        paths.update((GIT, GIT.resolve(strict=True)))
    if stage in (Stage.CAPTURE, Stage.REPLAY):
        tree = repo / "tools/candidate/source_closure_candidate_tree"
        if tree.is_symlink() or not tree.is_dir():
            raise PolicyError("fixed candidate-tree helper directory is missing or symlinked")
        for path in tree.rglob("*"):
            if path.is_symlink():
                raise PolicyError(f"candidate-tree helper is a symlink: {path}")
            if path.is_file() and path.suffix in {".py", ".cr"}:
                paths.add(path)
    return paths


def _census_input_paths(doc: dict[str, Any]) -> set[Path]:
    package = Path(doc["census_package"])
    plan_raw = _read_regular(Path(doc["plan_path"]), MAX_CENSUS_PLAN_BYTES, "census plan input")
    if _sha(plan_raw) != doc["plan_sha256"]:
        raise PolicyError("census plan bytes differ from the sealed context")
    plan = _strict_json(plan_raw, "census plan input")
    if type(plan) is not dict or plan.get("operation_label") != "current-v4-source-census":
        raise PolicyError("census plan does not carry the fixed current-v4 operation label")
    inputs = plan.get("inputs") if type(plan) is dict else None
    if type(inputs) is not list or len(inputs) > 320:
        raise PolicyError("census plan input roster is malformed")
    paths: set[Path] = set()
    for row in inputs:
        if type(row) is not dict or set(row) != {"path", "bytes", "sha256"}:
            raise PolicyError("census plan input row is malformed")
        path = Path(row["path"]) if type(row["path"]) is str else Path(".")
        if not path.is_absolute() or Path(os.path.normpath(str(path))) != path:
            raise PolicyError("census plan input path is not canonical and absolute")
        if type(row["bytes"]) is not int or row["bytes"] < 0 or type(row["sha256"]) is not str or _HEX_64.fullmatch(row["sha256"]) is None:
            raise PolicyError("census plan input binding is malformed")
        paths.add(path)
    package_paths = {
        package / "census-preflight/plan.json",
        package / "census-run/record.json",
        package / "census-run/producer.stdout.raw",
        package / "census-run/producer.stderr.raw",
        package / "static-local-manifest.json",
    }
    return paths | package_paths


def extra_inputs(mode: str, label: str, repo: Path) -> tuple[Path, ...]:
    """Return fixed operation files and every sealed predecessor byte input."""
    root = _canonical_repo(repo)
    stage, _, _ = _label_parts(mode, label)
    doc, _raw, _digest = _context(root, mode, label)
    _validate_context_dependencies(doc, root)
    paths = _fixed_operation_inputs(stage, root)
    paths.add(_context_path(root, label))
    paths.update(_census_input_paths(doc))
    resolved = _resolve_predecessors(doc, root)
    for binding in resolved.values():
        paths.update(_completion_binding_paths(binding))
    # The selected context and predecessor artifacts are already validated by
    # no-follow readers; require every fixed file input to be a nonsymlink file.
    checked: set[Path] = set()
    for path in paths:
        if path == GIT and path.is_symlink():
            if path.resolve(strict=True) != GIT_TARGET or GIT_TARGET not in paths or not GIT_TARGET.is_file() or GIT_TARGET.is_symlink():
                raise PolicyError("fixed Git symlink or resolved executable differs from the reviewed target")
            checked.add(path)
            continue
        if path.is_symlink() or not path.is_file():
            raise PolicyError(f"fixed current-v4 input is missing or symlinked: {path}")
        checked.add(path)
    return tuple(sorted(checked, key=str))


def _validate_census_artifact(repo: Path, head: str, attempt: int) -> Any:
    module = _load_fixed_module(
        repo,
        "tools/candidate/current_v4_census_validation.py",
        "census",
        1024 * 1024,
    )
    artifact = module.validate_census(repo, head, attempt)
    package, plan, record, _stdout, _stderr, manifest = _fixed_census_paths(head, attempt)
    expected_paths = (package, plan, record, manifest)
    if tuple(getattr(artifact, name, None) for name in ("package", "plan_path", "record_path", "manifest_path")) != expected_paths:
        raise PolicyError("census validator returned paths outside the derived package")
    if getattr(artifact, "head", None) != head:
        raise PolicyError("census validator returned a different HEAD")
    if getattr(artifact, "pin", None) != (PIN_VERSION, PIN_COMMIT, PIN_TREE):
        raise PolicyError("census validator returned a different pinned Crystal identity")
    for field in ("manifest_sha256", "closure_sha256", "plan_sha256", "record_sha256"):
        if type(getattr(artifact, field, None)) is not str or _HEX_64.fullmatch(getattr(artifact, field)) is None:
            raise PolicyError(f"census validator returned malformed {field}")
    if type(getattr(artifact, "member_count", None)) is not int or not 1 <= artifact.member_count <= MAX_MEMBERS:
        raise PolicyError("census validator returned a dynamic member count outside the fixed cap")
    return artifact


def _validate_context_dependencies(doc: dict[str, Any], repo: Path) -> None:
    """Recompose the census and schema identities sealed into a context.

    Context JSON is a request, not proof that its referenced census or schema
    still matches.  Re-run the dedicated census boundary and schema loader at
    each consuming boundary, then compare their returned identities with the
    immutable values carried by the context.
    """
    if type(doc) is not dict:
        raise PolicyError("current-v4 context dependency check requires an object")
    census = _validate_census_artifact(repo, doc.get("head"), doc.get("census_attempt"))
    census_bindings = {
        "census_package": str(census.package),
        "plan_path": str(census.plan_path),
        "plan_sha256": census.plan_sha256,
        "record_path": str(census.record_path),
        "record_sha256": census.record_sha256,
        "manifest_path": str(census.manifest_path),
        "manifest_sha256": census.manifest_sha256,
        "closure_sha256": census.closure_sha256,
        "member_count": census.member_count,
        "head": census.head,
        "pin": {"version": census.pin[0], "commit": census.pin[1], "tree": census.pin[2]},
    }
    for key, value in census_bindings.items():
        if doc.get(key) != value:
            raise PolicyError(f"current-v4 context census binding changed at {key}")

    schema_module = _load_fixed_module(
        repo,
        SCHEMA_LOADER_RELATIVE,
        "schema",
        256 * 1024,
    )
    schema, schema_sha256 = schema_module.load_verified_schema_binding(
        repo,
        Path(doc.get("schema_path", "")),
    )
    if type(schema) is not dict:
        raise PolicyError("current-v4 schema loader returned a malformed schema object")
    if schema_sha256 != doc.get("schema_sha256"):
        raise PolicyError("current-v4 schema-map bytes differ from the sealed context")


def create_context(
    stage: Stage,
    *,
    census_attempt: int,
    operation_attempt: int,
    run_date: str,
    view_attempt: int | None = None,
    view_run_date: str | None = None,
    capture_attempt: int | None = None,
    capture_run_date: str | None = None,
) -> ContextArtifact:
    """Validate current census/predecessors and publish one no-clobber context."""
    selectors = validate_selectors(StageSelectors(
        stage, census_attempt, operation_attempt, run_date,
        view_attempt, view_run_date, capture_attempt, capture_run_date,
    ))
    root = _canonical_repo(REPO)
    live = _git_state(root)
    if live.get("git_status_bytes") != 0 or live.get("git_status_sha256") != EMPTY_SHA256:
        raise CurrentStateError("context creation requires an empty Git status", live)
    head = live.get("head")
    if type(head) is not str or _HEX_40.fullmatch(head) is None:
        raise CurrentStateError("context creation requires an exact Git HEAD", live)
    census = _validate_census_artifact(root, head, selectors.census_attempt)
    modules = _load_modules(root)
    verified = modules.manifest.load_verified_manifest(
        census.manifest_path,
        root,
        expected_manifest_sha256=census.manifest_sha256,
        expected_closure_sha256=census.closure_sha256,
        expected_head=head,
        expected_pin=(PIN_VERSION, PIN_COMMIT, PIN_TREE),
    )
    schema, schema_sha = modules.schema.load_verified_schema_binding(root, root / SCHEMA_RELATIVE)
    if type(schema) is not dict:
        raise PolicyError("current-v4 schema loader returned a malformed schema object")
    if len(verified.members) != census.member_count:
        raise PolicyError("source manifest member count differs from validated census inventory")
    label = stage_label(stage, selectors.run_date, selectors.operation_attempt)
    run_dir = _run_dir(root, label)
    context_path = _context_path(root, label)
    document: dict[str, Any] = {
        "schema": CONTEXT_SCHEMA,
        "status": "PREPARED_ONLY",
        "stage": stage.name,
        "mode": stage.value,
        "label": label,
        "run_date": selectors.run_date,
        "operation_attempt": selectors.operation_attempt,
        "head": head,
        "census_attempt": selectors.census_attempt,
        "census_package": str(census.package),
        "plan_path": str(census.plan_path),
        "plan_sha256": census.plan_sha256,
        "record_path": str(census.record_path),
        "record_sha256": census.record_sha256,
        "manifest_path": str(census.manifest_path),
        "manifest_sha256": census.manifest_sha256,
        "closure_sha256": census.closure_sha256,
        "member_count": census.member_count,
        "pin": {"version": PIN_VERSION, "commit": PIN_COMMIT, "tree": PIN_TREE},
        "schema_path": str(root / SCHEMA_RELATIVE),
        "schema_sha256": schema_sha,
        "context_path": str(context_path),
        "run_dir": str(run_dir),
        "expected_outputs": [str(path) for path in expected_outputs(stage.value, label, run_dir, root)],
        "predecessors": {},
    }
    if stage in (Stage.CAPTURE, Stage.REPLAY):
        desc, _ = _completion_for(Stage.VIEW, selectors.view_run_date, selectors.view_attempt, document, root)
        document["predecessors"]["view"] = desc
    if stage is Stage.REPLAY:
        desc, capture_context = _completion_for(Stage.CAPTURE, selectors.capture_run_date, selectors.capture_attempt, document, root)
        if capture_context["predecessors"].get("view") != document["predecessors"].get("view"):
            raise PolicyError("REPLAY capture predecessor does not bind the same selected view")
        document["predecessors"]["capture"] = desc
    _validate_context_shape(root, document, stage.value, label)
    # Recheck after manifest/schema/predecessor validation; this is the state
    # boundary that the gate will repeat before and immediately before launch.
    after = _git_state(root)
    if after.get("head") != head or after.get("git_status_bytes") != 0 or after.get("git_status_sha256") != EMPTY_SHA256:
        raise CurrentStateError("repository changed during current-v4 context validation", after)
    _ensure_directories(_run_root(root), "gate run root")
    _ensure_directories(_context_root(root), "context parent")
    if not _safe_absent(context_path, "context destination") or not _safe_absent(run_dir, "operation run directory"):
        raise PolicyError("context or operation output already exists; choose a fresh bounded attempt")
    _ensure_directories(context_path.parent, "context parent")
    raw = (json.dumps(document, sort_keys=True, indent=2, ensure_ascii=False) + "\n").encode("utf-8")
    if len(raw) > MAX_CONTEXT_BYTES:
        raise PolicyError("sealed current-v4 context exceeds its byte cap")
    _write_exclusive(context_path, raw)
    return ContextArtifact(label, context_path, run_dir, _sha(raw), document)
