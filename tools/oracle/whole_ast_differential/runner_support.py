"""Small process, input-integrity, and cleanup helpers for the AST runner."""
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import resource
import shutil
import signal
import stat
import subprocess
import tempfile
import time
from typing import Any, Sequence


MAX_LOG_BYTES = 64 * 1024 * 1024
DEFAULT_TIMEOUT_SECONDS = 900
PIN_SOURCE_FILES = (
    "src/compiler/crystal/syntax/parser.cr",
    "src/compiler/crystal/syntax/lexer.cr",
    "src/compiler/crystal/syntax/ast.cr",
)
RESULT_SCHEMA = "common-control-ast-diff-result/v2"
FIXTURE_COUNT = 122
CHILD_PATH = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/opt/homebrew/opt/llvm/bin"
COMPARISON_OUTCOMES = {
    "match",
    "ast_shape_mismatch",
    "candidate_accepts_pin_syntax_error",
    "both_refused_distinctly",
    "incomparable",
    "unsupported_gap",
    "rejection_disagreement",
    "candidate_budget_exceeded",
}


class RunnerError(RuntimeError):
    pass


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def sha256_bytes(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def read_json(path: Path) -> dict[str, Any]:
    value = json.loads(path.read_text(encoding="utf-8"))
    if type(value) is not dict:
        raise RunnerError(f"expected JSON object: {path}")
    return value


def canonical_file(path: Path, label: str, *, allow_symlink: bool = False) -> Path:
    requested = path.expanduser()
    if requested.is_symlink() and not allow_symlink:
        raise RunnerError(f"{label} path must not be a symlink: {requested}")
    try:
        resolved = requested.resolve(strict=True)
    except OSError as error:
        raise RunnerError(f"{label} is unavailable: {requested}: {error}") from error
    if not resolved.is_file() or not stat.S_ISREG(resolved.stat().st_mode):
        raise RunnerError(f"{label} must resolve to a regular file: {resolved}")
    return resolved


def validate_tool_inputs(manifest: dict[str, Any], fixture_root: Path) -> list[Path]:
    if manifest.get("status") != "FROZEN_FIXTURE_CORPUS":
        raise RunnerError("fixture manifest is not frozen")
    rows = manifest.get("fixtures")
    if type(rows) is not list or len(rows) != FIXTURE_COUNT:
        raise RunnerError(f"expected the frozen {FIXTURE_COUNT}-fixture corpus")

    root = fixture_root.resolve(strict=True)
    fixture_paths: list[Path] = []
    ids: set[str] = set()
    seen_paths: set[str] = set()
    for row in rows:
        if type(row) is not dict:
            raise RunnerError("fixture row must be an object")
        fixture_id = row.get("id")
        relative = row.get("path")
        if type(fixture_id) is not str or not fixture_id or fixture_id in ids:
            raise RunnerError("fixture IDs must be nonempty and unique")
        ids.add(fixture_id)
        comparison_role = row.get("comparison_role")
        if type(comparison_role) is not str or comparison_role not in {"common_control", "admitted_match_candidate", "coverage_gap"}:
            raise RunnerError(f"unknown comparison role for fixture {fixture_id}")
        if type(relative) is not str or not relative:
            raise RunnerError(f"fixture path must be a nonempty string: {relative!r}")
        rel = PurePosixPath(relative)
        if rel.is_absolute() or any(part in ("", ".", "..") for part in rel.parts):
            raise RunnerError(f"fixture path must be a safe relative path: {relative!r}")
        if relative in seen_paths:
            raise RunnerError(f"duplicate fixture path: {relative}")
        seen_paths.add(relative)

        candidate = root
        for part in rel.parts:
            candidate = candidate / part
            if candidate.is_symlink():
                raise RunnerError(f"fixture path contains a symlink: {relative}")
        try:
            path = candidate.resolve(strict=True)
            path.relative_to(root)
        except (OSError, ValueError) as error:
            raise RunnerError(f"fixture is missing or escapes packet root: {relative}") from error
        if not path.is_file() or not stat.S_ISREG(path.stat().st_mode):
            raise RunnerError(f"fixture must be a regular file: {relative}")
        raw = path.read_bytes()
        if len(raw) != row.get("bytes") or sha256_bytes(raw) != row.get("sha256"):
            raise RunnerError(f"fixture bytes differ from manifest: {fixture_id}")
        fixture_paths.append(path)
    return fixture_paths


def crystal_source_root(binary: Path) -> Path:
    if binary.parent.name != ".build":
        raise RunnerError("--crystal must be the built binary under its Pin source .build directory")
    source = binary.parent.parent.resolve(strict=True)
    if not (source / PIN_SOURCE_FILES[0]).is_file():
        raise RunnerError("--crystal source root does not contain the Pin parser")
    if not (source / "lib").is_dir() or not (source / "src").is_dir():
        raise RunnerError("--crystal source root lacks src/ or lib/")
    return source


def repo_crystal_files(repo_root: Path) -> list[Path]:
    files: list[Path] = []
    for relative_root in ("src", "bin"):
        root = repo_root / relative_root
        if not root.exists():
            continue
        for current, directories, names in os.walk(root, followlinks=False):
            current_path = Path(current)
            for name in directories:
                if (current_path / name).is_symlink():
                    raise RunnerError(f"symlink directory in Crystal source roots: {current_path / name}")
            for name in names:
                path = current_path / name
                if path.suffix != ".cr":
                    continue
                if path.is_symlink() or not path.is_file():
                    raise RunnerError(f"unexpected Crystal source entry: {path}")
                files.append(path)
    return sorted(files)


def _git_head(repo_root: Path) -> str | None:
    git = shutil.which("git")
    if git is None:
        return None
    try:
        result = subprocess.run(
            [git, "-C", str(repo_root), "rev-parse", "HEAD"],
            check=False, capture_output=True, text=True, timeout=10,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    return result.stdout.strip() if result.returncode == 0 else None


def snapshot_inputs(
    *,
    repo_root: Path,
    packet: Path,
    runner: Path,
    manifest_path: Path,
    oracle_manifest: Path,
    prepare_oracle: Path,
    crystal: Path,
    pin_source: Path,
    python: Path,
) -> dict[str, Any]:
    manifest = read_json(manifest_path)
    fixture_paths = validate_tool_inputs(manifest, packet)
    files: dict[str, Path] = {
        "runner": runner,
        "runner_support": packet / "runner_support.py",
        "oracle_manifest": oracle_manifest,
        "prepare_oracle": prepare_oracle,
        "fixture_manifest": manifest_path,
        "pin_probe": packet / "pin_normalized_ast_probe.cr",
        "candidate_probe": packet / "candidate_normalized_ast_probe.cr",
        "comparator": packet / "compare_normalized_ast.py",
        "comparator_tests": packet / "test_compare_normalized_ast.py",
        "runner_tests": packet / "test_runner_policy.py",
        "contract": packet / "contract.md",
        "crystal_executable": crystal,
        "python_executable": python,
    }
    lsof = shutil.which("lsof")
    git = shutil.which("git")
    if lsof is None or git is None:
        raise RunnerError("git and lsof must be available for input/cleanup verification")
    files["lsof_executable"] = canonical_file(Path(lsof), "lsof", allow_symlink=True)
    files["git_executable"] = canonical_file(Path(git), "git", allow_symlink=True)
    for path in fixture_paths:
        files[f"fixture:{path.relative_to(packet).as_posix()}"] = path
    for relative in PIN_SOURCE_FILES:
        files[f"pin_source:{relative}"] = pin_source / relative
    for label, path in files.items():
        if not path.is_file() or path.is_symlink():
            raise RunnerError(f"input is missing or not a regular file: {label} ({path})")

    source_map = {
        str(path.relative_to(repo_root)): sha256_file(path)
        for path in repo_crystal_files(repo_root)
    }
    return {
        "observed_git_head": _git_head(repo_root),
        "child_path_sha256": sha256_bytes(CHILD_PATH.encode()),
        "repo_crystal_source_count": len(source_map),
        "repo_crystal_source_sha256": source_map,
        "tool_input_sha256": {
            label: sha256_file(path) for label, path in sorted(files.items())
        },
    }


def private_run_root(temp_root_arg: Path, repo_root: Path) -> tuple[Path, Path, Path]:
    requested = temp_root_arg.expanduser()
    if requested.is_symlink():
        raise RunnerError("--temp-root must not be a symlink")
    try:
        temp_root = requested.resolve(strict=True)
    except OSError as error:
        raise RunnerError(f"--temp-root must already exist: {error}") from error
    if not temp_root.is_dir() or not stat.S_ISDIR(temp_root.stat().st_mode):
        raise RunnerError("--temp-root must be a real directory")
    try:
        temp_root.relative_to(repo_root.resolve(strict=True))
    except ValueError:
        pass
    else:
        raise RunnerError("--temp-root must be outside the repository")
    parent_info = temp_root.stat()
    if parent_info.st_uid != os.getuid():
        raise RunnerError("--temp-root must be owned by the current user")

    run_root = Path(tempfile.mkdtemp(prefix="whole-ast-diff-", dir=temp_root))
    try:
        os.chmod(run_root, 0o700)
        info = run_root.lstat()
        if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_dev != parent_info.st_dev:
            raise RunnerError("created run root failed ownership/device checks")
        runtime = run_root / "runtime"
        runtime.mkdir(mode=0o700)
        for name in ("home", "tmp", "cache", "xdg", "out"):
            (runtime / name).mkdir(mode=0o700)
        return temp_root, run_root, runtime
    except Exception:
        info = run_root.lstat()
        if stat.S_ISDIR(info.st_mode) and info.st_uid == os.getuid() and info.st_dev == parent_info.st_dev:
            shutil.rmtree(run_root)
        raise


def child_env(runtime: Path, crystal_path: str | None, path_value: str | None = None) -> dict[str, str]:
    path = path_value if path_value is not None else CHILD_PATH
    env = {
        "PATH": os.pathsep.join(part for part in path.split(os.pathsep) if part),
        "LANG": "C",
        "LC_ALL": "C",
        "HOME": str(runtime / "home"),
        "TMPDIR": str(runtime / "tmp"),
        "TMP": str(runtime / "tmp"),
        "TEMP": str(runtime / "tmp"),
        "CRYSTAL_CACHE_DIR": str(runtime / "cache"),
        "XDG_CACHE_HOME": str(runtime / "xdg"),
        "CRYSTAL_WORKERS": "1",
    }
    if crystal_path:
        env["CRYSTAL_PATH"] = crystal_path
    return env


def _limit_stage_log_files() -> None:
    """Cap combined stdout/stderr at the audited per-stage log limit."""
    per_file = MAX_LOG_BYTES // 2
    resource.setrlimit(resource.RLIMIT_FSIZE, (per_file, per_file))


def _group_alive(pgid: int) -> bool:
    try:
        os.killpg(pgid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError as error:
        raise RunnerError(f"cannot verify process group {pgid}: {error}") from error


def _signal_group(pgid: int, sig: int) -> None:
    try:
        os.killpg(pgid, sig)
    except ProcessLookupError:
        pass


def _stop_group(pgid: int, process: subprocess.Popen[bytes] | None) -> dict[str, Any]:
    sent_term = _group_alive(pgid)
    if sent_term:
        _signal_group(pgid, signal.SIGTERM)
    if process is not None:
        try:
            process.wait(timeout=2)
        except subprocess.TimeoutExpired:
            pass
    deadline = time.monotonic() + 2
    while _group_alive(pgid) and time.monotonic() < deadline:
        time.sleep(0.05)
    sent_kill = _group_alive(pgid)
    if sent_kill:
        _signal_group(pgid, signal.SIGKILL)
        deadline = time.monotonic() + 2
        while _group_alive(pgid) and time.monotonic() < deadline:
            time.sleep(0.05)
    if process is not None and process.poll() is None:
        process.wait()
    return {
        "sent_sigterm": sent_term,
        "sent_sigkill": sent_kill,
        "group_empty": not _group_alive(pgid),
    }


def _log_record(path: Path) -> dict[str, Any]:
    return {"path": path.name, "bytes": path.stat().st_size, "sha256": sha256_file(path)}


def run_stage(
    name: str,
    argv: Sequence[str],
    *,
    cwd: Path,
    env: dict[str, str],
    run_root: Path,
    receipt: dict[str, Any],
    timeout: int = DEFAULT_TIMEOUT_SECONDS,
    allowed_returncodes: tuple[int, ...] = (0,),
) -> dict[str, Any]:
    """Run one bounded process group and append its record before reporting failure."""
    if os.name != "posix":
        raise RunnerError("this runner requires POSIX process groups")
    stdout_path = run_root / f"{name}.stdout.log"
    stderr_path = run_root / f"{name}.stderr.log"
    started = time.time()
    stage: dict[str, Any] = {
        "name": name,
        "argv": list(argv),
        "cwd": str(cwd),
        "started_unix": started,
        "timeout_seconds": timeout,
        "allowed_returncodes": list(allowed_returncodes),
        "returncode": None,
        "timed_out": False,
        "process_group_cleanup": None,
    }
    process: subprocess.Popen[bytes] | None = None
    launch_error: str | None = None
    try:
        with stdout_path.open("wb") as out, stderr_path.open("wb") as err:
            try:
                process = subprocess.Popen(
                    list(argv), cwd=cwd, env=env, stdout=out, stderr=err,
                    start_new_session=True, preexec_fn=_limit_stage_log_files,
                )
            except OSError as error:
                launch_error = str(error)
            if process is not None:
                try:
                    process.wait(timeout=timeout)
                except subprocess.TimeoutExpired:
                    stage["timed_out"] = True
                    stage["process_group_cleanup"] = _stop_group(process.pid, process)
                else:
                    if _group_alive(process.pid):
                        stage["process_group_cleanup"] = _stop_group(process.pid, process)
                stage["returncode"] = process.returncode
    except OSError as error:
        launch_error = str(error)

    stage["wall_seconds"] = time.time() - started
    stage["stdout"] = _log_record(stdout_path) if stdout_path.exists() else None
    stage["stderr"] = _log_record(stderr_path) if stderr_path.exists() else None
    if process is not None and stdout_path.stat().st_size + stderr_path.stat().st_size > MAX_LOG_BYTES:
        stage["log_limit_exceeded"] = MAX_LOG_BYTES
    if launch_error is not None:
        stage["launch_error"] = launch_error
    receipt.setdefault("stages", []).append(stage)

    failure: str | None = None
    if launch_error is not None:
        failure = f"could not run stage {name}: {launch_error}"
    elif stage["timed_out"]:
        failure = f"stage {name} timed out after {timeout}s"
    elif stage["process_group_cleanup"] and not stage["process_group_cleanup"]["group_empty"]:
        failure = f"{name} left a live process group after termination"
    elif stage["process_group_cleanup"] and stage["process_group_cleanup"]["sent_sigterm"]:
        failure = f"{name} left child processes after its leader exited"
    elif stage.get("log_limit_exceeded"):
        failure = f"{name} exceeded the {MAX_LOG_BYTES}-byte log limit"
    elif stage["returncode"] not in allowed_returncodes:
        failure = f"stage {name} exited {stage['returncode']}"
    if failure:
        raise RunnerError(failure)
    return stage


def comparison_exit_code(returncode: int, result: Any, expected_ids: list[str]) -> int:
    if type(result) is not dict or result.get("schema") != RESULT_SCHEMA:
        raise RunnerError("comparator returned an invalid result object")
    rows = result.get("results")
    summary = result.get("summary")
    if type(rows) is not list or not rows or type(summary) is not dict:
        raise RunnerError("comparator result must contain nonempty rows and a summary")
    ids = [row.get("fixture") if type(row) is dict else None for row in rows]
    if ids != expected_ids:
        raise RunnerError("comparator result fixture roster/order differs from the frozen manifest")
    counted: dict[str, int] = {}
    for row in rows:
        outcome = row.get("outcome")
        if type(outcome) is not str or outcome not in COMPARISON_OUTCOMES:
            raise RunnerError("comparator row has an unknown outcome")
        counted[outcome] = counted.get(outcome, 0) + 1
    if summary != counted:
        raise RunnerError("comparator summary does not match result rows")
    all_match = all(row["outcome"] == "match" for row in rows)
    if returncode == 0 and all_match:
        return 0
    if returncode == 1 and not all_match:
        return 1
    raise RunnerError("comparator exit status contradicts its result rows")


def runtime_inventory(runtime: Path) -> dict[str, Any]:
    paths = list(runtime.rglob("*"))
    if any(path.is_symlink() for path in paths):
        raise RunnerError("unexpected symlink in private runtime")
    files = [path for path in paths if path.is_file()]
    return {
        "file_count": len(files),
        "logical_bytes": sum(path.stat().st_size for path in files),
        "bc_count": sum(path.suffix == ".bc" for path in files),
        "object_count": sum(path.suffix == ".o" for path in files),
        "output_binaries": {
            path.relative_to(runtime).as_posix(): sha256_file(path)
            for path in files if path.parent.name == "out" and os.access(path, os.X_OK)
        },
    }


def guard_runtime_open_files(runtime: Path, run_root: Path, lsof: Path) -> dict[str, Any]:
    stdout_path = run_root / "lsof.stdout.log"
    stderr_path = run_root / "lsof.stderr.log"
    try:
        result = subprocess.run(
            [str(lsof), "+D", str(runtime)], check=False,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=30,
            env={"PATH": CHILD_PATH, "LANG": "C", "LC_ALL": "C"},
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        raise RunnerError(f"lsof runtime guard failed: {error}") from error
    stdout_path.write_bytes(result.stdout)
    stderr_path.write_bytes(result.stderr)
    if result.returncode not in (0, 1) or result.stdout or result.stderr:
        raise RunnerError(f"lsof reported open files or failed (rc={result.returncode})")
    return {
        "returncode": result.returncode,
        "stdout": _log_record(stdout_path),
        "stderr": _log_record(stderr_path),
    }


def remove_runtime(runtime: Path, run_root: Path, temp_root: Path) -> dict[str, Any]:
    if runtime.parent != run_root or run_root.parent != temp_root:
        raise RunnerError("refusing to remove runtime outside this owned run root")
    info = runtime.lstat()
    if runtime.is_symlink() or not stat.S_ISDIR(info.st_mode):
        raise RunnerError("refusing to remove unexpected runtime filesystem node")
    root_info = run_root.lstat()
    if run_root.is_symlink() or not stat.S_ISDIR(root_info.st_mode):
        raise RunnerError("refusing to remove runtime through an unexpected run root")
    if (info.st_uid != os.getuid() or info.st_dev != root_info.st_dev
            or root_info.st_uid != os.getuid() or temp_root.stat().st_dev != root_info.st_dev):
        raise RunnerError("runtime owner/device does not match owned run root")
    shutil.rmtree(runtime)
    if runtime.exists() or runtime.is_symlink():
        raise RunnerError("owned runtime directory remains after cleanup")
    return {"removed": True, "path": "runtime"}


def write_receipt(path: Path, receipt: dict[str, Any]) -> None:
    temporary = path.with_suffix(".tmp")
    temporary.write_text(json.dumps(receipt, sort_keys=True, indent=2) + "\n", encoding="utf-8")
    os.chmod(temporary, 0o600)
    temporary.replace(path)
