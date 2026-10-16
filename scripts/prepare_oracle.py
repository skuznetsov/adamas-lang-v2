#!/usr/bin/env python3
"""Fetch, build, and verify the pinned upstream Crystal oracle."""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
import platform
import posixpath
import selectors
import shutil
import signal
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any


ROOT = Path(__file__).resolve().parents[1]
PIN = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
TREE = "730a7bb495489de56f9d9681e2f6fbcf86d64794"
ARCHIVE_SHA256 = "93a628891ec19e3f8055940910be1903fd89097b31a847bf672751241fdc6b57"
ARCHIVE_BYTES = 4_232_663
MAKEFILE_SHA256 = "e13db8798cdb5307a9c71699e88cc15f32be70ff729c121863994619ec2e1012"
DEFAULT_MANIFEST = ROOT / "tools/oracle/oracle-manifest.json"
CACHE_ROOT = ROOT / ".cache/oracle"
DESTINATION = CACHE_ROOT / f"crystal-{PIN}"
API_URL = f"https://api.github.com/repos/crystal-lang/crystal/commits/{PIN}"
EXPECTED_URL = f"https://codeload.github.com/crystal-lang/crystal/tar.gz/{PIN}"


class OracleError(RuntimeError):
    pass


class ResourceLimitExceeded(OracleError):
    def __init__(self, reason: str, stats: dict[str, Any]):
        super().__init__(reason)
        self.reason = reason
        self.stats = stats


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def read_manifest(path: Path) -> dict[str, Any]:
    try:
        manifest = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise OracleError(f"cannot read manifest {path}: {exc}") from exc
    if not isinstance(manifest, dict):
        raise OracleError("manifest root must be a JSON object")
    require_manifest_pin(manifest)
    return manifest


def require_manifest_pin(manifest: dict[str, Any]) -> None:
    oracle = manifest.get("oracle", {})
    expected = {
        "version": "1.21.1",
        "commit": PIN,
        "tree": TREE,
        "archive_url": EXPECTED_URL,
        "archive_sha256": ARCHIVE_SHA256,
        "archive_bytes": ARCHIVE_BYTES,
        "makefile_sha256": MAKEFILE_SHA256,
    }
    for key, value in expected.items():
        if oracle.get(key) != value:
            raise OracleError(f"manifest oracle.{key} does not match the pinned source")
    if manifest.get("schema") != 1:
        raise OracleError("unsupported oracle manifest schema")
    limits = manifest.get("limits", {})
    if limits.get("jobs") != 1 or limits.get("threads") != 1:
        raise OracleError("the oracle build is restricted to one job and one compiler thread")


def ensure_cache_ignored() -> None:
    cache_path = ROOT / ".cache"
    ignore_probe = ".cache" if cache_path.is_symlink() else ".cache/oracle/probe"
    result = subprocess.run(
        ["git", "check-ignore", "-q", ignore_probe],
        cwd=ROOT,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.PIPE,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        raise OracleError(".cache/oracle is not ignored; refusing to write generated oracle files")


def run_capture(command: list[str], *, cwd: Path, env: dict[str, str], timeout: int = 30) -> str:
    private_parent = Path(env.get("TMPDIR", CACHE_ROOT)).resolve()
    private_parent.mkdir(parents=True, exist_ok=True)
    private_root = Path(tempfile.mkdtemp(prefix=".oracle-command-", dir=private_parent))
    private_env = dict(env)
    private_paths = {
        "HOME": private_root / "home",
        "TMPDIR": private_root / "tmp",
        "TMP": private_root / "tmp",
        "TEMP": private_root / "tmp",
        "CRYSTAL_CACHE_DIR": private_root / "crystal-cache",
    }
    for path in {private_paths["HOME"], private_paths["TMPDIR"], private_paths["CRYSTAL_CACHE_DIR"]}:
        path.mkdir(mode=0o700)
    private_env.update({key: str(path) for key, path in private_paths.items()})
    try:
        result = subprocess.run(
            command,
            cwd=cwd,
            env=private_env,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=timeout,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise OracleError(f"command failed to run: {command[0]}: {exc}") from exc
    finally:
        shutil.rmtree(private_root, ignore_errors=True)
    if result.returncode != 0:
        raise OracleError(f"command exited {result.returncode}: {' '.join(command)}\n{result.stdout[-4000:]}")
    return result.stdout.strip()


def validate_llvm_dylib(toolchain: dict[str, Any]) -> dict[str, str]:
    load_name = Path(toolchain["llvm_dylib_load_name"])
    canonical_path = Path(toolchain["llvm_dylib_canonical_path"])
    if not load_name.is_absolute() or not canonical_path.is_absolute():
        raise OracleError("LLVM dylib load name and canonical path must be absolute")
    try:
        canonical_resolved = canonical_path.resolve(strict=True)
        load_resolved = load_name.resolve(strict=True)
    except OSError as exc:
        raise OracleError(f"pinned LLVM dylib path is missing or unreadable: {exc}") from exc
    if canonical_resolved != canonical_path:
        raise OracleError("manifest LLVM dylib canonical path does not resolve to itself")
    if load_resolved != canonical_path:
        raise OracleError(
            f"versioned LLVM dylib load name resolves to unexpected target: {load_resolved}"
        )
    observed_sha256 = sha256_file(canonical_resolved)
    if observed_sha256 != toolchain["llvm_dylib_sha256"]:
        raise OracleError("installed LLVM dylib SHA-256 differs from the manifest")
    return {
        "load_name": str(load_name),
        "canonical_path": str(canonical_path),
        "sha256": observed_sha256,
    }


def validate_llvm_load_entry(otool_output: str, toolchain: dict[str, Any]) -> str:
    expected = toolchain["llvm_dylib_load_name"]
    entries: list[str] = []
    lines = otool_output.splitlines()
    for line in lines[1:]:
        entry = line.strip().split(" (", 1)[0]
        if entry.startswith(("/", "@")) and Path(entry).name.startswith("libLLVM"):
            entries.append(entry)
    if entries != [expected]:
        raise OracleError(
            f"compiler LLVM load entry differs from the pinned versioned dylib: {entries}"
        )
    return expected


def validate_binary_llvm_load(
    binary: Path, env: dict[str, str], cwd: Path, toolchain: dict[str, Any]
) -> str:
    validate_llvm_dylib(toolchain)
    output = run_capture(["/usr/bin/otool", "-L", str(binary)], cwd=cwd, env=env)
    return validate_llvm_load_entry(output, toolchain)


def validate_toolchain(manifest: dict[str, Any]) -> dict[str, str]:
    toolchain = manifest["toolchain"]
    if platform.system() != toolchain["os"] or platform.machine() != toolchain["architecture"]:
        raise OracleError(
            f"native host profile mismatch: expected {toolchain['os']}/{toolchain['architecture']}, "
            f"observed {platform.system()}/{platform.machine()}"
        )
    for key in (
        "sdkroot",
        "developer_dir",
        "seed_crystal",
        "llvm_config",
        "llvm_dylib_load_name",
        "llvm_dylib_canonical_path",
    ):
        if not Path(toolchain[key]).exists():
            raise OracleError(f"required pinned toolchain path is missing: {key}={toolchain[key]}")
    library_paths = [Path(path) for path in toolchain["crystal_library_path"].split(os.pathsep)]
    if not library_paths or any(not path.is_absolute() or not path.is_dir() for path in library_paths):
        raise OracleError("CRYSTAL_LIBRARY_PATH must contain existing absolute directories")
    if sha256_file(Path(toolchain["seed_crystal"])) != toolchain["seed_sha256"]:
        raise OracleError("installed seed Crystal executable hash differs from the manifest")
    if sha256_file(Path(toolchain["llvm_config"])) != toolchain["llvm_config_sha256"]:
        raise OracleError("installed llvm-config executable hash differs from the manifest")
    llvm_dylib = validate_llvm_dylib(toolchain)
    env = {
        "PATH": f"{Path(toolchain['llvm_config']).parent}:/opt/homebrew/bin:/usr/bin:/bin",
        "LC_ALL": "C",
        "SDKROOT": toolchain["sdkroot"],
        "DEVELOPER_DIR": toolchain["developer_dir"],
    }
    seed_version = run_capture([toolchain["seed_crystal"], "--version"], cwd=ROOT, env=env)
    llvm_version = run_capture([toolchain["llvm_config"], "--version"], cwd=ROOT, env=env)
    if not seed_version.startswith(f"Crystal {toolchain['seed_version']} "):
        raise OracleError("installed seed Crystal version differs from the manifest")
    if llvm_version != toolchain["llvm_version"]:
        raise OracleError("installed LLVM version differs from the manifest")
    if toolchain["target"] not in seed_version:
        raise OracleError("installed seed Crystal target differs from the manifest")
    return {
        "seed_version_output": seed_version,
        "llvm_version": llvm_version,
        "llvm_dylib_canonical_path": llvm_dylib["canonical_path"],
        "llvm_dylib_sha256": llvm_dylib["sha256"],
    }


def build_environment(manifest: dict[str, Any], stage: Path, source: Path) -> dict[str, str]:
    toolchain = manifest["toolchain"]
    seed = toolchain["seed_crystal"]
    epoch = int(dt.datetime.fromisoformat(manifest["oracle"]["commit_date"].replace("Z", "+00:00")).timestamp())
    stage.mkdir(mode=0o700, parents=True, exist_ok=True)
    private_home = stage / "home"
    private_tmp = stage / "tmp"
    private_home.mkdir(mode=0o700, exist_ok=True)
    private_tmp.mkdir(mode=0o700, exist_ok=True)
    cache = stage / "seed-cache"
    cache.mkdir(mode=0o700, exist_ok=True)
    return {
        "PATH": f"{Path(toolchain['llvm_config']).parent}:/opt/homebrew/bin:/usr/bin:/bin",
        "HOME": str(private_home),
        "TMPDIR": str(private_tmp),
        "TMP": str(private_tmp),
        "TEMP": str(private_tmp),
        "LC_ALL": "C",
        "SDKROOT": toolchain["sdkroot"],
        "DEVELOPER_DIR": toolchain["developer_dir"],
        "CRYSTAL_CACHE_DIR": str(cache),
        "CRYSTAL_PATH": f"{source / 'lib'}:{source / 'src'}",
        "CRYSTAL_LIBRARY_PATH": toolchain["crystal_library_path"],
        "CRYSTAL": seed,
        "LLVM_CONFIG": toolchain["llvm_config"],
        "CC": "/usr/bin/clang",
        "CXX": "/usr/bin/clang++",
        "CRYSTAL_CONFIG_BUILD_COMMIT": PIN,
        "SOURCE_DATE_EPOCH": str(epoch),
        "BASE_CRYSTAL_VERSION": manifest["toolchain"]["seed_version"],
    }


def group_rows(pgid: int) -> list[tuple[int, int]]:
    try:
        result = subprocess.run(
            ["/bin/ps", "-o", "pgid=,rss=", "-g", str(pgid)],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            timeout=2,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise OracleError(f"cannot sample process-group RSS with metadata-only ps: {exc}") from exc
    if result.returncode != 0 and result.stdout.strip():
        raise OracleError(f"metadata-only ps rejected process-group sampling: {result.stderr.strip()}")
    if result.returncode not in (0, 1) or result.stderr.strip():
        raise OracleError(f"metadata-only ps rejected process-group sampling: {result.stderr.strip()}")
    rows: list[tuple[int, int]] = []
    for line in result.stdout.splitlines():
        fields = line.split()
        if len(fields) != 2:
            continue
        row_pgid, rss_kib = int(fields[0]), int(fields[1])
        if row_pgid == pgid:
            rows.append((row_pgid, rss_kib * 1024))
    return rows


def process_group_rss_bytes(pgid: int) -> int:
    return sum(rss for _, rss in group_rows(pgid))


def group_pids(pgid: int) -> list[int]:
    try:
        result = subprocess.run(
            ["/bin/ps", "-o", "pid=,pgid=", "-g", str(pgid)],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            timeout=2,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise OracleError(f"cannot verify owned process-group completion: {exc}") from exc
    if result.returncode not in (0, 1) or result.stderr.strip():
        raise OracleError(f"metadata-only ps rejected process-group check: {result.stderr.strip()}")
    pids: list[int] = []
    for line in result.stdout.splitlines():
        fields = line.split()
        if len(fields) == 2 and fields[0].isdigit() and fields[1].isdigit() and int(fields[1]) == pgid:
            pids.append(int(fields[0]))
    return pids


def tree_bytes(root: Path) -> int:
    total = 0
    if not root.exists():
        return total
    for current, dirs, files in os.walk(root, followlinks=False):
        dirs[:] = [name for name in dirs if not Path(current, name).is_symlink()]
        for name in files:
            path = Path(current, name)
            try:
                total += path.lstat().st_size
            except FileNotFoundError:
                continue
    return total


def signal_owned_group(pgid: int, signum: int) -> bool:
    """Signal the fresh owned group, with a PGID-verified PID fallback on EPERM."""
    try:
        os.killpg(pgid, signum)
        return False
    except ProcessLookupError:
        return False
    except PermissionError:
        pids = group_pids(pgid)
        if not pids:
            try:
                os.kill(pgid, 0)
            except ProcessLookupError:
                return False
            except PermissionError as exc:
                raise OracleError(f"cannot verify denied owned PGID {pgid}: {exc}") from exc
            raise OracleError(f"PGID {pgid} leader remains but metadata-only ps found no owned members")
        errors: list[str] = []
        for pid in pids:
            try:
                os.kill(pid, signum)
            except ProcessLookupError:
                continue
            except PermissionError as exc:
                errors.append(f"pid {pid}: {exc}")
        if errors:
            raise OracleError(f"cannot signal owned PGID {pgid} members: {'; '.join(errors)}")
        return True


def terminate_group(process: subprocess.Popen[bytes], grace_seconds: float) -> bool:
    pgid = process.pid
    fallback_used = False
    cleanup_errors: list[Exception] = []
    try:
        try:
            fallback_used = signal_owned_group(pgid, signal.SIGTERM)
        except Exception as exc:
            cleanup_errors.append(exc)
        deadline = time.monotonic() + max(0.0, grace_seconds)
        while time.monotonic() < deadline:
            try:
                if not group_pids(pgid):
                    break
            except Exception as exc:
                # A failed observation must not prevent the unconditional KILL.
                cleanup_errors.append(exc)
                break
            time.sleep(min(0.05, max(0.0, deadline - time.monotonic())))
    finally:
        try:
            fallback_used = signal_owned_group(pgid, signal.SIGKILL) or fallback_used
        except Exception as exc:
            cleanup_errors.append(exc)
        try:
            process.wait(timeout=max(1.0, grace_seconds))
        except subprocess.TimeoutExpired:
            try:
                process.kill()
            except ProcessLookupError:
                pass
            try:
                process.wait()
            except Exception as exc:
                cleanup_errors.append(exc)
        except Exception as exc:
            cleanup_errors.append(exc)

    final_deadline = time.monotonic() + 2.0
    remaining: list[int] = []
    verification_error: Exception | None = None
    while time.monotonic() < final_deadline:
        try:
            remaining = group_pids(pgid)
        except Exception as exc:
            verification_error = exc
            break
        if not remaining:
            return fallback_used
        time.sleep(0.05)
    if verification_error is not None:
        previous = "; ".join(str(error) for error in cleanup_errors)
        detail = f"; earlier cleanup error: {previous}" if previous else ""
        raise OracleError(
            f"could not verify owned process group {pgid} disappeared after SIGKILL: "
            f"{verification_error}{detail}"
        ) from verification_error
    if remaining:
        previous = "; ".join(str(error) for error in cleanup_errors)
        detail = f"; cleanup errors: {previous}" if previous else ""
        raise OracleError(f"owned process group {pgid} remains after SIGKILL: {remaining}{detail}")
    return fallback_used


def run_bounded(
    command: list[str],
    *,
    cwd: Path,
    env: dict[str, str],
    log_path: Path,
    limits: dict[str, Any],
    output_root: Path | None = None,
    poll_interval: float | None = None,
) -> dict[str, Any]:
    """Run one owned process group and stop it on observed wall/output/RSS limits."""
    interval = poll_interval or float(limits["sample_interval_seconds"])
    wall_limit = float(limits["wall_seconds"])
    log_limit = int(limits["log_bytes"])
    tree_limit = int(limits["tree_bytes"])
    rss_limit = int(limits["sampled_group_rss_bytes"])
    grace = float(limits["term_grace_seconds"])
    log_path.parent.mkdir(parents=True, exist_ok=True)
    start = time.monotonic()
    log_bytes = 0
    max_tree = 0
    max_rss = 0
    rss_samples = 0
    stop_reason: str | None = None
    group_stopped = False
    process = subprocess.Popen(
        command,
        cwd=cwd,
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        start_new_session=True,
    )
    assert process.stdout is not None
    selector = selectors.DefaultSelector()
    selector.register(process.stdout, selectors.EVENT_READ)
    try:
        with log_path.open("wb") as log:
            last_tree_sample = 0.0
            last_rss_sample = 0.0
            while True:
                now = time.monotonic()
                elapsed = now - start
                if elapsed >= wall_limit:
                    stop_reason = "wall_seconds"
                    break
                for key, _ in selector.select(timeout=min(interval, max(0.0, wall_limit - elapsed))):
                    data = os.read(key.fd, 64 * 1024)
                    if not data:
                        selector.unregister(key.fileobj)
                        continue
                    available = max(0, log_limit - log_bytes)
                    if len(data) > available:
                        if available:
                            log.write(data[:available])
                            log.flush()
                            log_bytes += available
                        stop_reason = "log_bytes"
                        break
                    log.write(data)
                    log.flush()
                    log_bytes += len(data)
                now = time.monotonic()
                elapsed = now - start
                if elapsed >= wall_limit:
                    stop_reason = "wall_seconds"
                    break
                if stop_reason:
                    break
                if now - last_tree_sample >= max(1.0, interval) and output_root is not None:
                    last_tree_sample = now
                    max_tree = max(max_tree, tree_bytes(output_root))
                    if max_tree > tree_limit:
                        stop_reason = "tree_bytes"
                        break
                if now - last_rss_sample >= interval:
                    last_rss_sample = now
                    rss = process_group_rss_bytes(process.pid)
                    rss_samples += 1
                    max_rss = max(max_rss, rss)
                    if max_rss > rss_limit:
                        stop_reason = "sampled_group_rss_bytes"
                        break
                if process.poll() is not None and not selector.get_map():
                    break
            if stop_reason:
                # Keep the log at or below its declared hard byte cap. The
                # stop reason and counters are returned in structured output.
                pass
        if stop_reason:
            stats = {
                "pid": process.pid,
                "pgid": process.pid,
                "elapsed_seconds": round(time.monotonic() - start, 3),
                "log_bytes": log_bytes,
                "max_tree_bytes": max_tree,
                "max_sampled_group_rss_bytes": max_rss,
                "rss_samples": rss_samples,
                "stop_reason": stop_reason,
            }
            termination_fallback = terminate_group(process, grace)
            stats["termination_fallback"] = termination_fallback
            group_stopped = True
            raise ResourceLimitExceeded(stop_reason, stats)
        code = process.wait()
        # A child process that outlives the direct recipe remains inside this owned group.
        leftovers = group_pids(process.pid)
        if leftovers:
            terminate_group(process, grace)
            raise OracleError(f"recipe exited with leftover owned process-group PIDs: {leftovers}")
        return {
            "pid": process.pid,
            "pgid": process.pid,
            "exit_code": code,
            "elapsed_seconds": round(time.monotonic() - start, 3),
            "log_bytes": log_bytes,
            "max_tree_bytes": max_tree,
            "max_sampled_group_rss_bytes": max_rss,
            "rss_samples": rss_samples,
            "stop_reason": None,
        }
    except BaseException:
        if not group_stopped:
            terminate_group(process, grace)
        raise
    finally:
        selector.close()
        process.stdout.close()


def verify_commit_api(manifest: dict[str, Any], stage: Path) -> dict[str, Any]:
    request = urllib.request.Request(
        API_URL,
        headers={"Accept": "application/vnd.github+json", "User-Agent": "Adamas-Crystal-Oracle/1"},
    )
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            body = response.read(2 * 1024 * 1024)
    except (OSError, urllib.error.URLError) as exc:
        raise OracleError(f"could not retrieve the pinned official GitHub commit metadata: {exc}") from exc
    try:
        data = json.loads(body)
        commit = data["commit"]
        verification = commit["verification"]
        observed = {
            "sha": data["sha"],
            "tree": commit["tree"]["sha"],
            "date": commit["committer"]["date"],
            "signature_verified": verification["verified"],
        }
    except (KeyError, TypeError, json.JSONDecodeError) as exc:
        raise OracleError(f"official GitHub commit metadata response is malformed: {exc}") from exc
    expected = manifest["oracle"]
    if (
        observed["sha"] != PIN
        or observed["tree"] != TREE
        or observed["date"] != expected["commit_date"]
        or observed["signature_verified"] is not True
    ):
        raise OracleError(f"official GitHub commit metadata does not match the pinned manifest: {observed}")
    (stage / "commit-api.json").write_text(json.dumps(observed, indent=2) + "\n", encoding="utf-8")
    return observed


def verify_archive(path: Path, manifest: dict[str, Any]) -> None:
    if path.stat().st_size != ARCHIVE_BYTES:
        raise OracleError(f"archive byte count mismatch: {path.stat().st_size}")
    digest = sha256_file(path)
    if digest != ARCHIVE_SHA256:
        raise OracleError(f"archive SHA-256 mismatch: observed {digest}")


def download_archive(manifest: dict[str, Any], destination: Path) -> None:
    request = urllib.request.Request(
        EXPECTED_URL,
        headers={"User-Agent": "Adamas-Crystal-Oracle/1", "Accept": "application/gzip"},
    )
    try:
        with urllib.request.urlopen(request, timeout=60) as response, destination.open("wb") as output:
            while chunk := response.read(1024 * 1024):
                output.write(chunk)
                if output.tell() > ARCHIVE_BYTES:
                    raise OracleError("download exceeded the pinned archive byte count")
    except (OSError, urllib.error.URLError) as exc:
        raise OracleError(f"could not download the pinned public source archive: {exc}") from exc
    verify_archive(destination, manifest)


def source_digest(source: Path) -> str:
    digest = hashlib.sha256()
    for path in sorted(source.rglob("*"), key=lambda item: item.relative_to(source).as_posix()):
        relative = path.relative_to(source)
        if relative.parts and relative.parts[0] in {".build", "seed-cache"}:
            continue
        if path.is_dir() and not path.is_symlink():
            continue
        rel = relative.as_posix().encode("utf-8")
        digest.update(b"L" if path.is_symlink() else b"F")
        digest.update(len(rel).to_bytes(4, "big"))
        digest.update(rel)
        if path.is_symlink():
            data = os.readlink(path).encode("utf-8")
        else:
            data = path.read_bytes()
        digest.update(len(data).to_bytes(8, "big"))
        digest.update(data)
    return digest.hexdigest()


def extract_source(archive: Path, stage: Path) -> Path:
    extraction = stage / "extract"
    extraction.mkdir()
    try:
        with tarfile.open(archive, "r:gz") as tar:
            members = tar.getmembers()
            if not members:
                raise OracleError("source archive is empty")
            root_name = f"crystal-{PIN}"
            for member in members:
                parts = Path(member.name).parts
                if Path(member.name).is_absolute() or ".." in parts:
                    raise OracleError(f"unsafe archive member path: {member.name}")
                if not parts or parts[0] != root_name:
                    raise OracleError(f"unexpected archive member outside pinned source root: {member.name}")
                if member.issym():
                    target = Path(member.linkname)
                    resolved = posixpath.normpath(posixpath.join(posixpath.dirname(member.name), member.linkname))
                    if target.is_absolute() or resolved != root_name and not resolved.startswith(root_name + "/"):
                        raise OracleError(f"unsafe archive link: {member.name} -> {member.linkname}")
                elif member.islnk():
                    target = Path(member.linkname)
                    if target.is_absolute() or ".." in target.parts or not member.linkname.startswith(root_name + "/"):
                        raise OracleError(f"unsafe archive hard link: {member.name} -> {member.linkname}")
            tar.extractall(extraction, filter="data")
    except (OSError, tarfile.TarError) as exc:
        raise OracleError(f"could not safely extract the pinned source archive: {exc}") from exc
    source = extraction / f"crystal-{PIN}"
    if not source.is_dir():
        raise OracleError("archive did not contain the expected pinned source root")
    shutil.move(str(source), str(stage / "source"))
    shutil.rmtree(extraction)
    return stage / "source"


def validate_source(source: Path) -> str:
    version_path = source / "src/VERSION"
    makefile = source / "Makefile"
    if not version_path.is_file() or version_path.read_text(encoding="utf-8").strip() != "1.21.1":
        raise OracleError("extracted src/VERSION does not equal the pinned Crystal version")
    if sha256_file(makefile) != MAKEFILE_SHA256:
        raise OracleError("extracted Makefile SHA-256 does not match the pinned source")
    return source_digest(source)


def compiler_identity(
    binary: Path, source: Path, temp: Path, manifest: dict[str, Any]
) -> dict[str, Any]:
    identity_env = build_environment(manifest, temp / "identity-env", source)
    llvm_load_entry = validate_binary_llvm_load(binary, identity_env, source, manifest["toolchain"])
    version = run_capture([str(binary), "--version"], cwd=source, env=identity_env)
    lines = version.splitlines()
    if not lines or not lines[0].startswith("Crystal 1.21.1 "):
        raise OracleError("built compiler does not report the pinned Crystal version")
    if "LLVM: 22.1.8" not in version or "Default target: aarch64-apple-darwin25.6.0" not in version:
        raise OracleError("built compiler LLVM or native target differs from the manifest")
    smoke_source = temp / "oracle-smoke.cr"
    smoke_source.write_text(
        'require "json"\n'
        'require "compiler/crystal/syntax"\n'
        'puts Crystal::VERSION\n'
        'puts Crystal::Parser.parse("1/2").class\n',
        encoding="utf-8",
    )
    smoke_binary = temp / "oracle-smoke"
    smoke_compile_env = build_environment(manifest, temp / "smoke-compile-env", source)
    smoke_compile_env["CRYSTAL_PATH"] = f"{source / 'lib'}:{source / 'src'}"
    smoke_compile_env["CRYSTAL"] = str(binary)
    smoke_compile_stats = run_bounded(
        [str(binary), "build", "--error-trace", str(smoke_source), "-o", str(smoke_binary)],
        cwd=source,
        env=smoke_compile_env,
        log_path=temp / "smoke-compile.log",
        output_root=temp,
        limits={
            "wall_seconds": 120,
            "term_grace_seconds": 2,
            "log_bytes": 2 * 1024 * 1024,
            "tree_bytes": 1024**3,
            "sample_interval_seconds": 0.1,
            "sampled_group_rss_bytes": 6 * 1024**3,
        },
    )
    if smoke_compile_stats["exit_code"] != 0:
        tail = (temp / "smoke-compile.log").read_text(encoding="utf-8", errors="replace")[-4000:]
        raise OracleError(f"built compiler stdlib/parser smoke compilation failed\n{tail}")
    smoke_run_env = build_environment(manifest, temp / "smoke-run-env", source)
    smoke_run_stats = run_bounded(
        [str(smoke_binary)],
        cwd=source,
        env=smoke_run_env,
        log_path=temp / "smoke-run.log",
        output_root=None,
        limits={
            "wall_seconds": 120,
            "term_grace_seconds": 2,
            "log_bytes": 2 * 1024 * 1024,
            "tree_bytes": 1024**3,
            "sample_interval_seconds": 0.1,
            "sampled_group_rss_bytes": 6 * 1024**3,
        },
    )
    if smoke_run_stats["exit_code"] != 0:
        tail = (temp / "smoke-run.log").read_text(encoding="utf-8", errors="replace")[-4000:]
        raise OracleError(f"built compiler stdlib/parser smoke executable failed\n{tail}")
    smoke_output = (temp / "smoke-run.log").read_text(encoding="utf-8").strip().splitlines()
    if smoke_output != ["1.21.1", "Crystal::Call"]:
        raise OracleError(f"built compiler used an unexpected source stdlib in smoke check: {smoke_output}")
    return {
        "sha256": sha256_file(binary),
        "version_output": version,
        "llvm_load_entry": llvm_load_entry,
        "path": str(binary.relative_to(source)),
        "source_stdlib": "source/src; vendored shards source/lib via CRYSTAL_PATH",
        "smoke_output": smoke_output,
        "smoke_compile_stats": smoke_compile_stats,
        "smoke_run_stats": smoke_run_stats,
    }


def validate_install(manifest_path: Path, manifest: dict[str, Any]) -> dict[str, Any]:
    if not DESTINATION.is_dir():
        raise OracleError(f"pinned oracle cache does not exist: {DESTINATION}")
    evidence_path = DESTINATION / "oracle-build.json"
    if not evidence_path.is_file():
        raise OracleError("pinned oracle cache lacks oracle-build.json")
    try:
        evidence = json.loads(evidence_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise OracleError(f"cannot read pinned oracle build evidence: {exc}") from exc
    if evidence.get("pin") != PIN or evidence.get("manifest_sha256") != sha256_file(manifest_path):
        raise OracleError("oracle cache pin or manifest digest differs; refusing to use the cache")
    source = DESTINATION / "source"
    archive = DESTINATION / "source-archive.tar.gz"
    if not source.is_dir() or not archive.is_file():
        raise OracleError("oracle cache is missing pinned source or its verified archive")
    verify_archive(archive, manifest)
    source_digest_observed = validate_source(source)
    if source_digest_observed != evidence.get("source_tree_sha256"):
        raise OracleError("extracted pinned source content differs from recorded clean archive contents")
    binary = source / ".build/crystal"
    if not binary.is_file() or sha256_file(binary) != evidence.get("compiler", {}).get("sha256"):
        raise OracleError("pinned oracle executable is missing or has changed")
    with tempfile.TemporaryDirectory(prefix="verify-", dir=CACHE_ROOT) as verify_tmp:
        verify_env = build_environment(manifest, Path(verify_tmp), source)
        llvm_load_entry = validate_binary_llvm_load(binary, verify_env, source, manifest["toolchain"])
        version = run_capture([str(binary), "--version"], cwd=source, env=verify_env)
    if version != evidence.get("compiler", {}).get("version_output"):
        raise OracleError("pinned oracle compiler identity output has changed")
    if llvm_load_entry != evidence.get("compiler", {}).get("llvm_load_entry"):
        raise OracleError("pinned oracle compiler LLVM load entry differs from its build receipt")
    return evidence


def prepare(manifest_path: Path, manifest: dict[str, Any], archive_copy: Path | None) -> dict[str, Any]:
    ensure_cache_ignored()
    validate_toolchain(manifest)
    CACHE_ROOT.mkdir(parents=True, exist_ok=True)
    if DESTINATION.exists():
        evidence = validate_install(manifest_path, manifest)
        return {"already_prepared": True, "evidence": evidence}
    stage = Path(tempfile.mkdtemp(prefix=f".stage-{PIN[:8]}-", dir=CACHE_ROOT))
    try:
        api_metadata = verify_commit_api(manifest, stage)
        archive = stage / "source-archive.tar.gz"
        if archive_copy:
            shutil.copyfile(archive_copy, archive)
            verify_archive(archive, manifest)
        else:
            download_archive(manifest, archive)
        source = extract_source(archive, stage)
        digest_before = validate_source(source)
        env = build_environment(manifest, stage, source)
        stats = run_bounded(
            ["make", "-j1", "crystal", "threads=1"],
            cwd=source,
            env=env,
            log_path=stage / "build.log",
            output_root=stage,
            limits=manifest["limits"],
        )
        if stats["exit_code"] != 0:
            tail = (stage / "build.log").read_text(encoding="utf-8", errors="replace")[-4000:]
            raise OracleError(f"pinned source build exited {stats['exit_code']}\n{tail}")
        digest_after = validate_source(source)
        if digest_after != digest_before:
            raise OracleError("the compiler build modified files outside the expected .build directory")
        binary = source / ".build/crystal"
        if not binary.is_file():
            raise OracleError("pinned build exited successfully but did not produce .build/crystal")
        compiler = compiler_identity(binary, source, stage, manifest)
        for generated_env in (
            "seed-cache",
            "tmp",
            "home",
            "identity-env",
            "smoke-compile-env",
            "smoke-run-env",
        ):
            shutil.rmtree(stage / generated_env, ignore_errors=True)
        (stage / "oracle-build.json").write_text(
            json.dumps(
                {
                    "schema": 1,
                    "pin": PIN,
                    "tree": TREE,
                    "manifest_sha256": sha256_file(manifest_path),
                    "archive": {
                        "url": EXPECTED_URL,
                        "sha256": ARCHIVE_SHA256,
                        "bytes": ARCHIVE_BYTES,
                    },
                    "commit_api": api_metadata,
                    "source_tree_sha256": digest_after,
                    "toolchain": {
                        "seed_crystal_sha256": manifest["toolchain"]["seed_sha256"],
                        "llvm_config_sha256": manifest["toolchain"]["llvm_config_sha256"],
                        "crystal_library_path": manifest["toolchain"]["crystal_library_path"],
                        "llvm_dylib_load_name": manifest["toolchain"]["llvm_dylib_load_name"],
                        "llvm_dylib_canonical_path": manifest["toolchain"]["llvm_dylib_canonical_path"],
                        "llvm_dylib_sha256": manifest["toolchain"]["llvm_dylib_sha256"],
                        "sdkroot": manifest["toolchain"]["sdkroot"],
                        "developer_dir": manifest["toolchain"]["developer_dir"],
                        "target": manifest["toolchain"]["target"],
                    },
                    "build": {
                        "command": ["make", "-j1", "crystal", "threads=1"],
                        "explicit_build_commit": PIN,
                        "environment_allowlist": sorted(env.keys()),
                        "excluded_ambient_flags": ["LDFLAGS", "CPPFLAGS", "CFLAGS", "LIBRARY_PATH"],
                        "stats": stats,
                    },
                    "compiler": compiler,
                },
                indent=2,
                sort_keys=True,
            )
            + "\n",
            encoding="utf-8",
        )
        os.replace(stage, DESTINATION)
    except BaseException:
        # The stage path was created by this invocation and did not exist at preflight.
        if stage.exists():
            shutil.rmtree(stage)
        raise
    return {"already_prepared": False, "evidence": json.loads((DESTINATION / "oracle-build.json").read_text())}


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, default=DEFAULT_MANIFEST)
    parser.add_argument("--verify", action="store_true", help="verify the existing pinned cache without rebuilding")
    parser.add_argument("--archive-file", type=Path, help="use a local copy of the exact pinned source archive")
    args = parser.parse_args(argv)
    try:
        manifest_path = args.manifest.resolve()
        manifest = read_manifest(manifest_path)
        if args.verify:
            ensure_cache_ignored()
            validate_toolchain(manifest)
            evidence = validate_install(manifest_path, manifest)
            print(json.dumps({"verified": True, "compiler": evidence["compiler"], "build": evidence["build"]["stats"]}, sort_keys=True))
        else:
            result = prepare(manifest_path, manifest, args.archive_file.resolve() if args.archive_file else None)
            evidence = result["evidence"]
            print(
                json.dumps(
                    {
                        "prepared": True,
                        "already_prepared": result["already_prepared"],
                        "cache": str(DESTINATION),
                        "compiler": evidence["compiler"],
                        "build": evidence["build"]["stats"],
                    },
                    sort_keys=True,
                )
            )
    except ResourceLimitExceeded as exc:
        print(json.dumps({"resource_limit": exc.reason, "stats": exc.stats}, sort_keys=True), file=sys.stderr)
        return 2
    except (OracleError, OSError, ValueError, KeyError) as exc:
        print(f"prepare_oracle: {exc}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
