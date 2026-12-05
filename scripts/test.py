#!/usr/bin/env python3
"""Run the pinned Crystal specs and the native test controls."""

from __future__ import annotations

import argparse
import hashlib
import os
import platform
import re
import shlex
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Sequence


ROOT = Path(__file__).resolve().parents[1]
PINNED_CRYSTAL_VERSION = "1.21.1"
PINNED_CRYSTAL_COMMIT = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
DEFAULT_CRYSTAL = (
    ROOT
    / ".cache"
    / "oracle"
    / f"crystal-{PINNED_CRYSTAL_COMMIT}"
    / "source"
    / ".build"
    / "crystal"
)
DEFAULT_TOOLCHAIN_MANIFEST = ROOT / "tools" / "native" / "toolchain-manifest.json"
VERSION_RE = re.compile(r"(?m)^Crystal\s+(\d+\.\d+\.\d+)(?:\s|$)")


class LauncherError(Exception):
    """A preflight or owned-environment setup failure."""


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def parse_args(argv: Sequence[str] | None = None) -> tuple[argparse.Namespace, list[str]]:
    parser = argparse.ArgumentParser(
        description=(
            "Run Crystal specs with the repository's pinned Crystal version. "
            "Unfiltered POSIX runs first check native crash-report cleanup. "
            "Unfiltered runs on macOS arm64 also run the hosted C/C++ frame control. "
            "Arguments after -- are passed unchanged to `crystal spec`."
        )
    )
    parser.add_argument(
        "--crystal",
        help="Crystal executable override (default: the repository's pinned oracle)",
    )
    parser.add_argument(
        "--temp-root",
        help="parent for this run's private HOME/TMP/cache (default: .cache/test-runs)",
    )
    parser.add_argument(
        "--toolchain-manifest",
        help=(
            "test-only native toolchain manifest override "
            "(default: tools/native/toolchain-manifest.json)"
        ),
    )
    parser.add_argument("spec_args", nargs=argparse.REMAINDER)
    options = parser.parse_args(argv)
    passthrough = list(options.spec_args)
    if passthrough and passthrough[0] == "--":
        passthrough.pop(0)
    return options, passthrough


def choose_crystal(override: str | None) -> Path:
    selected = override or os.environ.get("ADAMAS_CRYSTAL")
    candidate = Path(selected).expanduser() if selected else DEFAULT_CRYSTAL
    try:
        binary = candidate.resolve(strict=True)
    except OSError as exc:
        raise LauncherError(f"Crystal executable does not exist: {candidate}: {exc}") from exc
    if not binary.is_file() or not os.access(binary, os.X_OK):
        raise LauncherError(f"Crystal executable is not an executable file: {binary}")
    return binary


def choose_toolchain_manifest(override: str | None) -> tuple[Path, str]:
    configured = override
    if configured is None:
        configured = os.environ.get("ADAMAS_TEST_TOOLCHAIN_MANIFEST")
    candidate = (
        Path(configured).expanduser()
        if configured is not None
        else DEFAULT_TOOLCHAIN_MANIFEST
    )
    if not candidate.is_absolute():
        candidate = ROOT / candidate
    try:
        manifest = candidate.resolve(strict=True)
    except FileNotFoundError as exc:
        raise LauncherError(f"toolchain manifest does not exist: {candidate}") from exc
    except OSError as exc:
        raise LauncherError(f"cannot resolve toolchain manifest {candidate}: {exc}") from exc

    try:
        mode = manifest.stat().st_mode
    except OSError as exc:
        raise LauncherError(f"toolchain manifest is not a readable file: {manifest}: {exc}") from exc
    if not stat.S_ISREG(mode) or mode & 0o444 == 0 or not os.access(manifest, os.R_OK):
        raise LauncherError(f"toolchain manifest is not a readable file: {manifest}")
    try:
        digest = sha256_file(manifest)
    except OSError as exc:
        raise LauncherError(f"toolchain manifest is not a readable file: {manifest}: {exc}") from exc
    return manifest, digest


def observed_version(binary: Path) -> tuple[str, str]:
    try:
        result = subprocess.run(
            [str(binary), "--version"],
            cwd=ROOT,
            env=os.environ.copy(),
            check=False,
            capture_output=True,
            text=True,
            timeout=10,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise LauncherError(f"could not query Crystal version: {exc}") from exc

    output = "\n".join(part for part in (result.stdout, result.stderr) if part).strip()
    if result.returncode != 0:
        raise LauncherError(
            f"Crystal --version exited {result.returncode}: {output or '(no output)'}"
        )
    match = VERSION_RE.search(output)
    if match is None:
        raise LauncherError(f"could not parse Crystal version from: {output or '(no output)'}")
    return match.group(1), output


def canonical_temp_root(override: str | None) -> Path:
    configured = override or os.environ.get("ADAMAS_TEST_ROOT")
    candidate = Path(configured).expanduser() if configured else ROOT / ".cache" / "test-runs"
    try:
        candidate.mkdir(parents=True, exist_ok=True)
        resolved = candidate.resolve(strict=True)
    except OSError as exc:
        raise LauncherError(f"cannot prepare temp root {candidate}: {exc}") from exc
    if not resolved.is_dir():
        raise LauncherError(f"temp root is not a directory: {resolved}")
    return resolved


def make_owned_environment(temp_root: Path) -> tuple[Path, dict[str, str]]:
    run_root: Path | None = None
    try:
        run_root = Path(tempfile.mkdtemp(prefix="adamas-test-", dir=temp_root))
        os.chmod(run_root, 0o700)
        paths = {
            "HOME": run_root / "home",
            "TMPDIR": run_root / "tmp",
            "TMP": run_root / "tmp",
            "TEMP": run_root / "tmp",
            "CRYSTAL_CACHE_DIR": run_root / "crystal-cache",
            "XDG_CACHE_HOME": run_root / "xdg-cache",
        }
        for path in set(paths.values()):
            path.mkdir(mode=0o700)
        env_values = {name: str(path) for name, path in paths.items()}
    except OSError as exc:
        cleanup_error = None
        if run_root is not None:
            try:
                cleanup_owned_environment(run_root, temp_root)
            except (OSError, LauncherError) as cleanup_exc:
                cleanup_error = f"; partial cleanup failed: {cleanup_exc}"
        raise LauncherError(
            f"cannot create private run environment: {exc}{cleanup_error or ''}"
        ) from exc
    assert run_root is not None
    return run_root, env_values


def source_root_for(binary: Path) -> Path | None:
    if binary.parent.name == ".build":
        source = binary.parent.parent.resolve(strict=True)
        if (source / "lib").is_dir() and (source / "src").is_dir():
            return source
    return None


def cleanup_owned_environment(run_root: Path, temp_root: Path) -> None:
    """Remove only the private directory created directly below our resolved root."""
    if run_root.parent != temp_root or run_root.name == "":
        raise LauncherError(f"refusing to clean a run directory outside {temp_root}: {run_root}")
    try:
        info = run_root.lstat()
    except FileNotFoundError:
        return
    if run_root.is_symlink() or not stat.S_ISDIR(info.st_mode):
        raise LauncherError(f"refusing to clean an unexpected filesystem node: {run_root}")
    shutil.rmtree(run_root)


def signal_child(process: subprocess.Popen[bytes], signum: int) -> None:
    try:
        if os.name == "posix":
            os.killpg(process.pid, signum)
        else:
            process.send_signal(signum)
    except ProcessLookupError:
        return


def kill_remaining_group(process: subprocess.Popen[bytes]) -> None:
    if os.name != "posix":
        process.kill()
        return
    if not hasattr(signal, "SIGKILL"):
        process.terminate()
        return
    try:
        os.killpg(process.pid, signal.SIGKILL)
    except ProcessLookupError:
        return
    except PermissionError:
        time.sleep(0.02)
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            return
        except PermissionError:
            raise


def run_test_step(
    command: list[str], env: dict[str, str], label: str, *, interrupt_grace: int = 3
) -> int:
    print(f"Command: {shlex.join(command)}", file=sys.stderr, flush=True)
    print(f"Working directory: {ROOT}", file=sys.stderr, flush=True)

    caught_signal: list[int] = []
    process: subprocess.Popen[bytes] | None = None
    group_kill_attempted = False

    def escalate_group_once() -> None:
        nonlocal group_kill_attempted
        if group_kill_attempted:
            return
        group_kill_attempted = True
        kill_remaining_group(process)

    def forward(signum: int, _frame: object) -> None:
        if not caught_signal:
            caught_signal.append(signum)
        if process is not None:
            signal_child(process, signum)

    def wait_for_child() -> int:
        while True:
            if caught_signal:
                try:
                    returncode = process.wait(timeout=interrupt_grace)
                except subprocess.TimeoutExpired:
                    escalate_group_once()
                    return process.wait()
                return returncode
            try:
                returncode = process.wait(timeout=0.1)
            except subprocess.TimeoutExpired:
                continue
            return returncode

    prior_handlers: dict[int, object] = {}
    try:
        for signum in (signal.SIGINT, signal.SIGTERM):
            prior_handlers[signum] = signal.signal(signum, forward)
        try:
            process = subprocess.Popen(
                command,
                cwd=ROOT,
                env=env,
                start_new_session=(os.name == "posix"),
            )
        except OSError as exc:
            print(f"could not start {label}: {exc}", file=sys.stderr)
            return 128 + caught_signal[0] if caught_signal else 2
        if caught_signal:
            signal_child(process, caught_signal[0])
        returncode = wait_for_child()
    finally:
        for signum, handler in prior_handlers.items():
            signal.signal(signum, handler)

    group_cleanup_failed = False
    if caught_signal and not group_kill_attempted:
        try:
            # The leader can exit on TERM while a descendant ignores it.
            # Escalate once after the leader exits; timeout handling marks the
            # same attempt so this path cannot signal the group a second time.
            escalate_group_once()
        except OSError as exc:
            group_cleanup_failed = True
            print(f"could not terminate {label} process group: {exc}", file=sys.stderr)

    if group_cleanup_failed:
        return 2
    if caught_signal:
        return 128 + caught_signal[0]
    if returncode < 0:
        return 128 + -returncode
    return returncode


def run_frame_control(
    binary: Path, manifest: Path, run_root: Path, env: dict[str, str]
) -> int:
    label = "Hosted native frame C/C++ control"
    adamas = run_root / "adamas-v2"
    status = run_test_step(
        [str(binary), "build", "bin/adamas-v2.cr", "-o", str(adamas)],
        env,
        "Adamas CLI build",
    )
    if status != 0:
        print(f"{label}: CLI build failed (exit {status})", file=sys.stderr, flush=True)
        return status

    status = run_test_step(
        [
            sys.executable, "-B", str(ROOT / "scripts" / "run_hosted_native_frame_control.py"),
            "--adamas", str(adamas),
            "--toolchain-manifest", str(manifest),
            "--temp-root", str(run_root),
        ],
        env,
        label,
        interrupt_grace=6,
    )
    result = "passed" if status == 0 else f"failed (exit {status})"
    print(f"{label}: {result}", file=sys.stderr, flush=True)
    return status


def main(argv: Sequence[str] | None = None) -> int:
    options, spec_args = parse_args(argv)
    try:
        binary = choose_crystal(options.crystal)
        version, raw_version = observed_version(binary)
        if version != PINNED_CRYSTAL_VERSION:
            raise LauncherError(
                f"expected Crystal {PINNED_CRYSTAL_VERSION}, observed Crystal {version}; refusing to compile"
            )
        binary_hash = sha256_file(binary)
        toolchain_manifest, toolchain_manifest_hash = choose_toolchain_manifest(
            options.toolchain_manifest
        )
        temp_root = canonical_temp_root(options.temp_root)
        run_root, overrides = make_owned_environment(temp_root)
    except LauncherError as exc:
        print(f"test launcher: {exc}", file=sys.stderr)
        return 2
    except OSError as exc:
        print(f"test launcher: {exc}", file=sys.stderr)
        return 2

    returncode = 0
    cleanup_failed = False
    try:
        child_env = os.environ.copy()
        child_env.update(overrides)
        child_env["ADAMAS_TEST_TOOLCHAIN_MANIFEST"] = str(toolchain_manifest)
        source = source_root_for(binary)
        if source is not None:
            child_env["CRYSTAL_PATH"] = os.pathsep.join((str(source / "lib"), str(source / "src")))

        print(f"Crystal executable: {binary}", file=sys.stderr)
        print(f"Crystal version: {version} ({raw_version})", file=sys.stderr)
        print(f"Crystal binary SHA-256: {binary_hash}", file=sys.stderr)
        print(f"Toolchain manifest: {toolchain_manifest}", file=sys.stderr)
        print(f"Toolchain manifest SHA-256: {toolchain_manifest_hash}", file=sys.stderr)
        print(f"Owned scratch: {run_root}", file=sys.stderr)
        if not spec_args and os.name == "posix":
            returncode = run_test_step(
                [sys.executable, "-B", str(ROOT / "scripts" / "native_crash_report_test.py")],
                child_env,
                "native crash report cleanup test",
            )
        if returncode == 0:
            returncode = run_test_step([str(binary), "spec", *spec_args], child_env, "Crystal specs")
        if returncode == 0 and not spec_args:
            if platform.system() == "Darwin" and platform.machine() in {"arm64", "aarch64"}:
                returncode = run_frame_control(binary, toolchain_manifest, run_root, child_env)
            else:
                print(
                    "Hosted native frame C/C++ control: skipped (requires macOS arm64)",
                    file=sys.stderr,
                    flush=True,
                )
    finally:
        try:
            cleanup_owned_environment(run_root, temp_root)
        except (OSError, LauncherError) as exc:
            cleanup_failed = True
            print(f"test launcher: cleanup failed for {run_root}: {exc}", file=sys.stderr)
    if cleanup_failed and returncode == 0:
        return 2
    return returncode


if __name__ == "__main__":
    raise SystemExit(main())
