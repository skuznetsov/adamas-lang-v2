#!/usr/bin/env python3
"""Compare the bounded Adamas native slice with pinned Crystal outcomes."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import shlex
import signal
import struct
import subprocess
import sys
import tempfile
import threading
import time
from collections.abc import Callable


PIN = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
TREE = "730a7bb495489de56f9d9681e2f6fbcf86d64794"
MAX_FIXTURES = 100
MAX_FUNCTION_FIXTURES = 100
MAX_SOURCE_BYTES = 64 * 1024
MAX_CAPTURE_BYTES = 1024 * 1024
TOOL_TIMEOUT_SECONDS = 15
BUILD_TIMEOUT_SECONDS = 120
PROGRAM_TIMEOUT_SECONDS = 15
LC_BUILD_VERSION = 0x32
MH_EXECUTE = 2
CPU_TYPE_ARM64 = 0x0100000C
PLATFORM_MACOS = 1


class ComparisonError(RuntimeError):
    pass


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def stop_process_group(process: subprocess.Popen[bytes]) -> None:
    # The leader can exit on TERM while an owned grandchild ignores it and
    # keeps stdout/stderr open. Always send KILL to the original process group
    # after the grace window; waiting only for the leader is not group cleanup.
    try:
        os.killpg(process.pid, signal.SIGTERM)
    except ProcessLookupError:
        pass
    except OSError:
        try:
            process.terminate()
        except OSError:
            pass
    try:
        process.wait(timeout=1.0)
    except subprocess.TimeoutExpired:
        pass
    try:
        os.killpg(process.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    except OSError:
        try:
            if process.poll() is None:
                process.kill()
        except OSError:
            pass
    try:
        process.wait(timeout=2.0)
    except subprocess.TimeoutExpired:
        pass


def run_bounded(
    command: list[str],
    *,
    cwd: Path,
    env: dict[str, str],
    timeout: int,
    label: str,
    cancelled: Callable[[], bool] | None = None,
) -> subprocess.CompletedProcess[str]:
    """Run one owned process tree with wall-time and combined-output caps."""
    if cancelled is not None and cancelled():
        raise InterruptedError(f"{label}: interrupted")
    try:
        process = subprocess.Popen(
            command,
            cwd=cwd,
            env=env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            start_new_session=True,
        )
    except OSError as exc:
        raise ComparisonError(f"{label}: could not start {shlex.join(command)}: {exc}") from exc

    buffers = {"stdout": bytearray(), "stderr": bytearray()}
    total = [0]
    lock = threading.Lock()
    output_limit = threading.Event()
    reader_errors: list[str] = []

    def drain(name: str, stream) -> None:
        try:
            while chunk := stream.read(65536):
                with lock:
                    room = MAX_CAPTURE_BYTES - total[0]
                    if room > 0:
                        buffers[name].extend(chunk[:room])
                    total[0] += len(chunk)
                    if total[0] > MAX_CAPTURE_BYTES:
                        output_limit.set()
        except OSError as exc:
            reader_errors.append(f"{name} reader: {exc}")
        finally:
            stream.close()

    assert process.stdout is not None and process.stderr is not None
    readers = [
        threading.Thread(target=drain, args=("stdout", process.stdout), daemon=True),
        threading.Thread(target=drain, args=("stderr", process.stderr), daemon=True),
    ]
    for reader in readers:
        reader.start()

    deadline = time.monotonic() + timeout
    timed_out = False
    while process.poll() is None:
        if output_limit.is_set() or (cancelled is not None and cancelled()):
            stop_process_group(process)
            break
        if time.monotonic() >= deadline:
            timed_out = True
            stop_process_group(process)
            break
        time.sleep(0.025)

    try:
        process.wait(timeout=2.0)
    except subprocess.TimeoutExpired:
        stop_process_group(process)

    for reader in readers:
        reader.join(timeout=1.0)
    if any(reader.is_alive() for reader in readers):
        # A grandchild may have inherited a pipe after the direct child exited.
        stop_process_group(process)
        for reader in readers:
            reader.join(timeout=1.0)

    stdout = buffers["stdout"].decode("utf-8", errors="replace")
    stderr = buffers["stderr"].decode("utf-8", errors="replace")
    if cancelled is not None and cancelled():
        raise InterruptedError(f"{label}: interrupted")
    if timed_out:
        raise ComparisonError(f"{label}: exceeded {timeout}s: {shlex.join(command)}")
    if output_limit.is_set():
        raise ComparisonError(f"{label}: exceeded {MAX_CAPTURE_BYTES} captured output bytes")
    if any(reader.is_alive() for reader in readers):
        raise ComparisonError(f"{label}: an owned output pipe did not close")
    if reader_errors:
        raise ComparisonError(f"{label}: {'; '.join(reader_errors)}")
    return subprocess.CompletedProcess(command, process.returncode, stdout, stderr)


def verify_owned_process_group_cleanup(cwd: Path) -> None:
    """Exercise cleanup when the direct child exits before a pipe-owning child."""
    with tempfile.TemporaryDirectory(prefix="adamas-process-group-check-") as temporary:
        root = Path(temporary)
        group_file = root / "owned-pgid"
        child_source = "import signal,time; signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(60)"
        leader_source = (
            "import os,subprocess,sys; "
            f"open({str(group_file)!r}, 'w').write(str(os.getpgrp())); "
            f"subprocess.Popen([sys.executable, '-c', {child_source!r}], "
            "stdout=sys.stdout, stderr=sys.stderr)"
        )
        started = time.monotonic()
        probe: subprocess.CompletedProcess[str] | None = None
        try:
            probe = run_bounded(
                [sys.executable, "-c", leader_source],
                cwd=cwd,
                env=os.environ.copy(),
                timeout=5,
                label="owned process-group cleanup probe",
            )
        finally:
            # Keep the regression probe self-cleaning even if cleanup breaks
            # again. The PGID is written only by the owned session leader.
            if group_file.is_file():
                try:
                    os.killpg(int(group_file.read_text(encoding="ascii")), signal.SIGKILL)
                except (ProcessLookupError, OSError, ValueError):
                    pass
        elapsed = time.monotonic() - started
        if probe is None or probe.returncode != 0 or elapsed >= 5:
            raise ComparisonError("owned process-group cleanup probe did not close its inherited pipes")


def read_json(path: Path, label: str) -> dict:
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        raise ComparisonError(f"cannot read {label} at {path}: {exc}") from exc
    if not isinstance(value, dict):
        raise ComparisonError(f"{label} root must be a JSON object")
    return value


FUNCTION_REQUIRED = {
    "function-declaration-only",
    "function-trailing-definition",
    "function-zero-arity",
    "function-same-line-definition-call",
    "function-trailing-comma-call",
    "function-multiple-typed-arguments",
    "function-call-before-definition",
    "function-mutual-recursion",
    "function-recursive-frame-preserves-local",
    "function-same-named-local-call",
    "function-same-named-parameter-call",
    "function-dead-branch-overflow-call",
    "function-argument-local-effect-order",
    "function-nested-overflow",
    "function-unused-bool-mismatch-lazy",
    "function-dead-branch-bool-mismatch-static-demand",
    "function-unused-unknown-call-lazy",
    "function-unused-unknown-type-lazy",
    "function-top-level-capture-rejected",
    "function-parameter-does-not-leak",
    "function-reached-duplicate-name-unsupported",
    "function-wrong-arity",
    "function-empty-body-unused",
    "function-empty-body-called",
}


def join_function_source_parts(row: dict, label: str) -> tuple[str, list[dict]]:
    if "source" in row:
        raise ComparisonError(f"{label}: function fixture must not include a conflicting source field")
    parts = row.get("source_parts")
    if not isinstance(parts, list) or not parts:
        raise ComparisonError(f"{label}: source_parts must be a nonempty ordered list")
    normalized: list[dict] = []
    chunks: list[str] = []
    for index, part in enumerate(parts):
        if not isinstance(part, dict) or set(part) != {"role", "source"}:
            raise ComparisonError(f"{label}: source_parts[{index}] must contain only role and source")
        role = part.get("role")
        source = part.get("source")
        if not isinstance(role, str) or role not in {"definition", "main"} or not isinstance(source, str):
            raise ComparisonError(f"{label}: source_parts[{index}] has an invalid role or source")
        normalized.append({"role": role, "source": source})
        chunks.append(source)
    joined = "".join(chunks)
    if len(joined.encode("utf-8")) > MAX_SOURCE_BYTES:
        raise ComparisonError(f"{label}: joined source exceeds {MAX_SOURCE_BYTES} bytes")
    return joined, normalized


def validate_fixture(path: Path, profile: str = "core") -> tuple[dict, list[dict]]:
    fixture = read_json(path, "fixture")
    if fixture.get("schema") != 1:
        raise ComparisonError("fixture schema must be 1")
    if profile == "functions":
        if fixture.get("profile") != "functions":
            raise ComparisonError("function fixture must declare profile functions")
    elif profile == "core":
        if "profile" in fixture:
            raise ComparisonError("the core fixture must not declare a separate profile")
    else:
        raise ComparisonError(f"unknown fixture profile: {profile}")
    oracle = fixture.get("oracle")
    if oracle != {"version": "1.21.1", "commit": PIN}:
        raise ComparisonError("fixture must name the pinned Crystal 1.21.1 oracle")
    cases = fixture.get("cases")
    cap = MAX_FUNCTION_FIXTURES if profile == "functions" else MAX_FIXTURES
    if not isinstance(cases, list) or not cases or len(cases) > cap:
        raise ComparisonError(f"fixture cases must contain 1..{cap} rows")

    names: set[str] = set()
    normalized_cases: list[dict] = []
    for original_row in cases:
        row = original_row
        if not isinstance(row, dict):
            raise ComparisonError("each fixture case must be an object")
        name = row.get("name")
        if profile == "functions":
            source, source_parts = join_function_source_parts(row, str(name))
            row = dict(row)
            row["source"] = source
            row["source_parts"] = source_parts
        else:
            source = row.get("source")
        candidate = row.get("candidate")
        upstream = row.get("oracle")
        if (
            not isinstance(name, str)
            or not name
            or not name[0].islower()
            or any(character not in "abcdefghijklmnopqrstuvwxyz0123456789-" for character in name)
            or name in names
        ):
            raise ComparisonError(f"fixture has an empty or duplicate case name: {name!r}")
        names.add(name)
        if not isinstance(source, str) or len(source.encode("utf-8")) > MAX_SOURCE_BYTES:
            raise ComparisonError(f"{name}: source must be UTF-8 text no larger than {MAX_SOURCE_BYTES} bytes")
        if not isinstance(candidate, dict) or not isinstance(upstream, dict):
            raise ComparisonError(f"{name}: candidate and oracle expectations must be objects")

        compile_expectation = candidate.get("compile")
        oracle_product = upstream.get("product")
        if compile_expectation == "success":
            tag = candidate.get("harness")
            oracle_tag = upstream.get("harness")
            product = candidate.get("product")
            if not valid_harness_tag(tag):
                raise ComparisonError(f"{name}: invalid candidate harness expectation {tag!r}")
            if oracle_tag != tag:
                raise ComparisonError(f"{name}: candidate/oracle harness expectations differ")
            if (
                not isinstance(product, str)
                or product not in {"silent-success", "silent-failure"}
                or oracle_product != product
            ):
                raise ComparisonError(f"{name}: candidate/oracle product expectations must match")
            if (tag == "OVERFLOW") != (product == "silent-failure"):
                raise ComparisonError(f"{name}: only OVERFLOW rows may expect product failure")
        elif compile_expectation == "diagnostic":
            if (
                set(candidate) != {"compile"}
                or not isinstance(oracle_product, str)
                or oracle_product not in {
                    "diagnostic", "silent-success", "silent-failure", "observed-output"
                }
            ):
                raise ComparisonError(f"{name}: invalid diagnostic expectation")
            if "harness" in upstream and not valid_harness_tag(upstream["harness"]):
                raise ComparisonError(f"{name}: invalid pinned harness expectation {upstream['harness']!r}")
            if oracle_product == "diagnostic" and ("harness" in upstream or "stdout" in upstream):
                raise ComparisonError(f"{name}: pin-invalid rows cannot claim runtime outcomes")
            if oracle_product == "observed-output":
                if not isinstance(upstream.get("stdout"), str):
                    raise ComparisonError(f"{name}: observed-output rows require exact pinned stdout")
            elif "stdout" in upstream:
                raise ComparisonError(f"{name}: pinned stdout is only valid for observed-output rows")
        else:
            raise ComparisonError(f"{name}: unsupported candidate compile expectation {compile_expectation!r}")
        normalized_cases.append(row)

    if profile == "functions":
        required = FUNCTION_REQUIRED
    else:
        required = {
        "empty-source",
        "trivia-and-empty-statement",
        "zero-is-a-value",
        "operator-precedence",
        "reassignment-reads-old-value",
        "locals-preserve-source-order",
        "int32-maximum",
        "safe-square",
        "add-overflow",
        "multiply-overflow",
        "add-overflow-not-masked-by-later-value",
        "multiply-overflow-not-masked-by-later-value",
        "nested-overflow-is-not-masked-by-zero",
        "assignment-missing-rhs",
        "self-initialization",
        "positive-leading-zero",
        "signed-leading-zero-after-plus",
        "signed-leading-zero-after-equality",
        "signed-leading-zero-assignment",
        "unicode-syntax-diagnostic",
        "subtraction-basic",
        "signed-int32-minimum",
        "signed-int32-positive-maximum",
        "unary-minus-spaced",
        "unary-plus-spaced",
        "subtraction-negative-result",
        "subtraction-compact",
        "subtraction-negative-signed-rhs",
        "multiply-negative-signed-rhs",
        "comparison-positive-signed-rhs",
        "negating-int32-minimum-overflows",
        "subtracting-from-int32-minimum-overflows",
        "positive-int64-outside-slice",
        "negative-int64-outside-slice",
        "positive-signed-int64-outside-slice",
        "spaced-unary-int64-outside-slice",
        "bool-addition-is-invalid",
        "bool-subtraction-is-invalid",
        "unary-minus-bool-is-invalid",
        "unary-plus-bool-is-invalid",
        "signed-minus-implicit-argument-outside-slice",
        "signed-plus-implicit-argument-outside-slice",
        "unary-plus-minimum-local",
        "spaced-double-negation",
        "addition-spaced-negative-rhs",
        "subtraction-spaced-positive-rhs",
        "nested-assignment-rhs-outside-parser-slice",
        "subtraction-minimum-minus-negative-one",
        "subtraction-positive-boundary-overflow",
        "unary-negate-minimum-local-overflow",
        "untaken-negation-overflow-arm",
        "selected-negation-overflow-arm",
        "parenthesized-relational-equality",
        "pin-rejects-mixed-relational-equality-rhs",
        "guarded-equality-relational-comparison-chain",
        "guarded-bool-relational-comparison-chain",
        "guarded-repeated-equality-comparison-chain",
        "guarded-repeated-relational-comparison-chain",
        "comparison-chain-four-relational-edges",
        "comparison-chain-rhs-nonflattening-invalid-tail",
        "comparison-chain-dead-invalid-tail-is-typed",
        "comparison-chain-skips-overflow-after-false-prefix",
        "comparison-chain-reaches-overflow-after-true-prefix",
        "comparison-chain-grouped-middle",
        "comparison-chain-if-middle-evaluates-once",
        "rhs-if-assignment-preserves-left-to-right-value",
        "parenthesized-comparison-chain-is-not-guarded",
        "unresolved-bare-call",
        "factorial-control-flow",
        "zero-condition-is-truthy",
        "bool-condition-and-result",
        "bool-result-true",
        "comparison-condition",
        "comparison-less-equal",
        "comparison-greater",
        "comparison-greater-equal",
        "equality-condition",
        "comparison-not-equal",
        "nested-branch-loop-side-effects",
        "loop-expression-has-no-value",
        "same-type-join",
        "untaken-overflow-arm-is-not-evaluated",
        "selected-overflow-arm-fails",
        "pin-rejects-bool-ordering",
        "pin-rejects-unresolved-name-in-dead-arm",
        "valid-if-without-else-is-outside-native-slice",
        "valid-elsif-is-outside-native-slice",
        "valid-mixed-arm-union-is-outside-native-slice",
        "valid-local-widening-is-outside-native-slice",
        "valid-new-control-local-is-outside-native-slice",
        "valid-empty-control-arm-is-outside-native-slice",
        "valid-control-condition-binding-is-outside-native-slice",
        "valid-same-line-if-is-outside-native-slice",
        "valid-same-line-while-is-outside-native-slice",
        "valid-puts-call-is-outside-native-slice",
        }
    missing = required - names
    if missing:
        raise ComparisonError(f"fixture omits required native slice cases: {', '.join(sorted(missing))}")
    return fixture, normalized_cases


def valid_harness_tag(value: object) -> bool:
    if not isinstance(value, str):
        return False
    if value in {"NO_VALUE", "OVERFLOW", "VALUE_BOOL true", "VALUE_BOOL false"}:
        return True
    if not value.startswith("VALUE "):
        return False
    integer = value[6:]
    return integer.isdigit() or (integer.startswith("-") and integer[1:].isdigit())


def fixed_environment(base: dict[str, str], manifest: dict, cache: Path) -> dict[str, str]:
    env = base.copy()
    env.pop("LDFLAGS", None)
    env.pop("CPPFLAGS", None)
    env["LC_ALL"] = "C"
    env["SDKROOT"] = manifest["sdk"]["path"]
    env["DEVELOPER_DIR"] = manifest["sdk"]["developer_dir"]
    env["CRYSTAL_CACHE_DIR"] = str(cache)
    return env


def validate_native_manifest(
    manifest_path: Path,
    manifest: dict,
    *,
    repo: Path,
    target: str,
    llvm_tool_dir: Path,
    env: dict[str, str],
    cancelled: Callable[[], bool] | None = None,
) -> tuple[Path, dict, dict[str, Path]]:
    if manifest.get("schema") != 1:
        raise ComparisonError("native toolchain manifest schema must be 1")
    if target != manifest.get("target"):
        raise ComparisonError(f"requested target {target!r} differs from manifest target {manifest.get('target')!r}")
    if platform.system() != "Darwin" or platform.machine() not in {"arm64", "aarch64"}:
        raise ComparisonError("the selected native-slice executable target requires an arm64 macOS test host")

    oracle_ref = manifest.get("oracle_manifest", {})
    oracle_manifest_path = (repo / oracle_ref.get("path", "")).resolve()
    if not oracle_manifest_path.is_file():
        raise ComparisonError(f"oracle manifest is missing: {oracle_manifest_path}")
    if sha256_file(oracle_manifest_path) != oracle_ref.get("sha256"):
        raise ComparisonError("native toolchain manifest's pinned oracle manifest hash differs")
    oracle_manifest = read_json(oracle_manifest_path, "oracle manifest")
    oracle_meta = oracle_manifest.get("oracle", {})
    if (oracle_meta.get("version"), oracle_meta.get("commit"), oracle_meta.get("tree")) != (
        "1.21.1",
        PIN,
        TREE,
    ):
        raise ComparisonError("oracle manifest does not identify pinned Crystal 1.21.1 source")

    expected_oracle_manifest = repo / "tools/oracle/oracle-manifest.json"
    if oracle_manifest_path != expected_oracle_manifest.resolve():
        raise ComparisonError("native comparisons must use the repository's immutable oracle manifest")

    sdk = manifest.get("sdk", {})
    settings_path = Path(sdk.get("settings_path", ""))
    if not settings_path.is_file() or sha256_file(settings_path) != sdk.get("settings_sha256"):
        raise ComparisonError("SDKSettings.json is missing or differs from the native manifest")
    if not Path(sdk.get("path", "")).is_dir() or not Path(sdk.get("developer_dir", "")).is_dir():
        raise ComparisonError("manifested SDK or developer directory is missing")
    tools = manifest.get("tools", {})
    resolved_linker = manifest.get("resolved_linker")
    if not isinstance(resolved_linker, dict):
        raise ComparisonError("native manifest lacks the resolved_linker profile")
    resolver = Path(resolved_linker.get("resolver", ""))
    resolver_args = resolved_linker.get("resolver_args")
    expected_resolved_path = Path(resolved_linker.get("path", ""))
    expected_developer_linker = Path(sdk["developer_dir"]) / "usr/bin/ld"
    if (
        str(resolver) != "/usr/bin/xcrun"
        or resolver_args != ["--find", "ld"]
        or expected_resolved_path.resolve() != expected_developer_linker.resolve()
    ):
        raise ComparisonError("resolved_linker must identify the DeveloperDir linker selected by xcrun")
    if not resolver.is_file() or not expected_resolved_path.is_file():
        raise ComparisonError("resolved linker resolver or executable is missing")
    resolved_hash = resolved_linker.get("sha256")
    if not isinstance(resolved_hash, str) or sha256_file(expected_resolved_path) != resolved_hash:
        raise ComparisonError("resolved linker executable hash differs from the native manifest")
    resolution = run_bounded(
        [str(resolver), *resolver_args],
        cwd=repo,
        env=env,
        timeout=TOOL_TIMEOUT_SECONDS,
        label="resolved linker path probe",
        cancelled=cancelled,
    )
    if resolution.returncode != 0:
        raise ComparisonError(f"xcrun could not resolve the declared linker: {resolution.stderr.strip()}")
    try:
        actual_resolved_path = Path(resolution.stdout.strip()).resolve(strict=True)
    except (OSError, RuntimeError) as exc:
        raise ComparisonError(f"xcrun returned an invalid resolved linker path: {resolution.stdout.strip()!r}") from exc
    if actual_resolved_path != expected_resolved_path.resolve():
        raise ComparisonError(
            f"xcrun resolved {actual_resolved_path}, expected {expected_resolved_path.resolve()}"
        )
    resolved_version_args = resolved_linker.get("version_args")
    version_marker = resolved_linker.get("version_contains")
    if not isinstance(resolved_version_args, list) or not isinstance(version_marker, str) or not version_marker:
        raise ComparisonError("resolved_linker lacks its version probe contract")
    resolved_version = run_bounded(
        [str(expected_resolved_path), *resolved_version_args],
        cwd=repo,
        env=env,
        timeout=TOOL_TIMEOUT_SECONDS,
        label="resolved linker version probe",
        cancelled=cancelled,
    )
    resolved_version_text = resolved_version.stdout + resolved_version.stderr
    if resolved_version.returncode != 0 or version_marker not in resolved_version_text:
        raise ComparisonError(f"resolved linker version differs from the native manifest: {resolved_version_text.strip()}")

    linker_entry = tools.get("linker", {})
    expected_link_args = [
        "-target",
        target,
        "-isysroot",
        sdk.get("path"),
        "-mmacosx-version-min=" + manifest.get("minimum_macos_version", ""),
        "-fuse-ld=" + linker_entry.get("path", ""),
    ]
    if manifest.get("link_arguments") != expected_link_args:
        raise ComparisonError("native link arguments do not match target, SDK, deployment version, and linker")

    tool_paths: dict[str, Path] = {}
    expected_llvm_dir = llvm_tool_dir.resolve()
    for key in ("llvm_as", "opt", "llc", "clang", "linker"):
        tool = tools.get(key)
        if not isinstance(tool, dict):
            raise ComparisonError(f"native manifest lacks tool entry {key}")
        path = Path(tool.get("path", ""))
        if not path.is_file():
            raise ComparisonError(f"manifested tool is missing: {key}={path}")
        if sha256_file(path) != tool.get("sha256"):
            raise ComparisonError(f"manifested tool hash differs: {key}={path}")
        if key != "linker" and path.resolve().parent != expected_llvm_dir:
            raise ComparisonError(f"--llvm-tool-dir does not match manifested {key} path {path}")
        version_command = [str(path), *tool.get("version_args", [])]
        version = run_bounded(
            version_command,
            cwd=repo,
            env=env,
            timeout=TOOL_TIMEOUT_SECONDS,
            label=f"{key} version probe",
            cancelled=cancelled,
        )
        combined = version.stdout + version.stderr
        if version.returncode != 0 or tool.get("version_contains", "") not in combined:
            raise ComparisonError(f"manifested {key} version probe did not match: {combined.strip()}")
        tool_paths[key] = path.resolve()

    for item in manifest.get("link_inputs", []):
        path = Path(item.get("path", ""))
        if not path.is_file() or sha256_file(path) != item.get("sha256"):
            raise ComparisonError(f"native link input is missing or changed: {item.get('name', path)}")

    mach_o = manifest.get("mach_o", {})
    if mach_o != {
        "cpu_type": "arm64",
        "platform": "macOS",
        "minimum_version": "26.0",
        "sdk_version": "26.5",
    }:
        raise ComparisonError("native Mach-O expectations differ from the approved slice target")
    if manifest.get("minimum_macos_version") != "26.0" or manifest.get("llvm_version") != "22.1.8":
        raise ComparisonError("native target minimum or LLVM version differs from the approved slice")
    return oracle_manifest_path, oracle_manifest, tool_paths


def parse_version(value: int) -> tuple[int, int, int]:
    return value >> 16, (value >> 8) & 0xFF, value & 0xFF


def expected_version(text: str) -> tuple[int, int, int]:
    parts = [int(part) for part in text.split(".")]
    if len(parts) > 3:
        raise ComparisonError(f"invalid dotted version in manifest: {text}")
    return tuple((parts + [0, 0, 0])[:3])  # type: ignore[return-value]


def validate_macho(path: Path, manifest: dict) -> None:
    try:
        data = path.read_bytes()
    except OSError as exc:
        raise ComparisonError(f"cannot read generated executable {path}: {exc}") from exc
    if len(data) < 32 or len(data) > 128 * 1024 * 1024:
        raise ComparisonError(f"generated executable has invalid size: {len(data)} bytes")
    magic, cpu_type, _subtype, filetype, ncmds, sizeofcmds, _flags, _reserved = struct.unpack_from("<IiiIIIII", data)
    if magic != 0xFEEDFACF or cpu_type != CPU_TYPE_ARM64 or filetype != MH_EXECUTE:
        raise ComparisonError(f"generated executable is not a thin arm64 Mach-O executable: {path}")
    if ncmds > 10000 or sizeofcmds > len(data) - 32:
        raise ComparisonError("Mach-O load command table is out of bounds")
    cursor = 32
    command_end = cursor + sizeofcmds
    build_versions: list[tuple[int, int, int]] = []
    for _ in range(ncmds):
        if cursor + 8 > command_end:
            raise ComparisonError("Mach-O load command header is truncated")
        command, size = struct.unpack_from("<II", data, cursor)
        if size < 8 or cursor + size > command_end:
            raise ComparisonError("Mach-O load command size is invalid")
        if command == LC_BUILD_VERSION:
            if size < 24:
                raise ComparisonError("LC_BUILD_VERSION is truncated")
            _cmd, _cmdsize, platform_id, minimum, sdk, _tools = struct.unpack_from("<IIIIII", data, cursor)
            if platform_id != PLATFORM_MACOS:
                raise ComparisonError(f"Mach-O platform is not macOS: {platform_id}")
            build_versions.append((minimum, sdk, platform_id))
        cursor += size
    if cursor != command_end or len(build_versions) != 1:
        raise ComparisonError("Mach-O must contain exactly one well-formed LC_BUILD_VERSION command")
    minimum, sdk, _platform = build_versions[0]
    expected_min = expected_version(manifest["minimum_macos_version"])
    expected_sdk = expected_version(manifest["sdk"]["version"])
    if parse_version(minimum) != expected_min or parse_version(sdk) != expected_sdk:
        raise ComparisonError(
            f"Mach-O build version mismatch: min={parse_version(minimum)}, sdk={parse_version(sdk)}"
        )


def parse_cli_result(result: subprocess.CompletedProcess[str], label: str) -> dict:
    try:
        value = json.loads(result.stdout)
    except json.JSONDecodeError as exc:
        raise ComparisonError(f"{label}: stdout is not exactly one JSON object: {result.stdout[:500]!r}") from exc
    if not isinstance(value, dict) or set(value) != {"success", "executable_path", "diagnostic"}:
        raise ComparisonError(f"{label}: CLI JSON fields do not match the stable contract")
    if not isinstance(value["success"], bool):
        raise ComparisonError(f"{label}: success must be boolean")
    if value["executable_path"] is not None and not isinstance(value["executable_path"], str):
        raise ComparisonError(f"{label}: executable_path must be a string or null")
    if value["diagnostic"] is not None and not isinstance(value["diagnostic"], str):
        raise ComparisonError(f"{label}: diagnostic must be a string or null")
    return value


def poison_environment(root: Path, marker: Path) -> tuple[dict[str, str], Path]:
    poison_dir = root / "poison-bin"
    poison_dir.mkdir(parents=True, exist_ok=True)
    shim = poison_dir / "crystal"
    quoted = shlex.quote(str(marker))
    shim.write_text(f"#!/bin/sh\nprintf invoked > {quoted}\nexit 97\n", encoding="utf-8")
    shim.chmod(0o755)
    env = os.environ.copy()
    env.pop("LDFLAGS", None)
    env.pop("CPPFLAGS", None)
    env["PATH"] = os.pathsep.join(
        [str(poison_dir), "/opt/homebrew/bin", "/opt/homebrew/opt/llvm/bin", "/usr/bin", "/bin"]
    )
    return env, shim


def assert_no_crystal_spawn(marker: Path, label: str) -> None:
    if marker.exists():
        raise ComparisonError(f"{label}: candidate invoked a PATH-resolved `crystal` executable")


def candidate_command(
    candidate: Path,
    source: Path,
    output_dir: Path,
    manifest_path: Path,
    target: str,
    mode: str,
    *,
    harness: bool,
) -> list[str]:
    command = [
        str(candidate),
        "--source",
        str(source),
        "--output-dir",
        str(output_dir),
        "--toolchain-manifest",
        str(manifest_path),
        "--target",
        target,
        "--mode",
        mode,
    ]
    if harness:
        command.append("--harness")
    return command


def verify_artifact_directory(output_dir: Path, executable_path: str, manifest: dict, label: str) -> Path:
    if not output_dir.is_dir():
        raise ComparisonError(f"{label}: successful compile did not publish its output directory")
    required = {"program", "module.ll", "module.bc", "module.opt.bc", "module.o"}
    missing = sorted(name for name in required if not (output_dir / name).is_file())
    if missing:
        raise ComparisonError(f"{label}: published output is missing artifacts: {', '.join(missing)}")
    unexpected = sorted(path.name for path in output_dir.iterdir() if path.name not in required)
    if unexpected:
        raise ComparisonError(f"{label}: published output contains unexpected entries: {', '.join(unexpected)}")
    executable = Path(executable_path)
    if not executable.is_absolute():
        executable = output_dir / executable
    executable = executable.resolve()
    expected = (output_dir / "program").resolve()
    if executable != expected or not executable.is_file() or not os.access(executable, os.X_OK):
        raise ComparisonError(f"{label}: executable_path does not identify the published program")
    validate_macho(executable, manifest)
    return executable


def check_candidate_case(
    *,
    case: dict,
    source_path: Path,
    candidate: Path,
    manifest_path: Path,
    manifest: dict,
    target: str,
    mode: str,
    root: Path,
    poison_marker: Path,
) -> int:
    expectation = case["candidate"]
    name = case["name"]
    source = source_path
    if expectation["compile"] == "diagnostic":
        output_parent = root / f"{name}-{mode}-diagnostic-parent"
        output_parent.mkdir()
        destination = output_parent / "published"
        env, _ = poison_environment(root / f"{name}-{mode}-poison", poison_marker)
        poison_marker.unlink(missing_ok=True)
        result = run_bounded(
            candidate_command(candidate, source, destination, manifest_path, target, mode, harness=False),
            cwd=root,
            env=env,
            timeout=BUILD_TIMEOUT_SECONDS,
            label=f"candidate {name} {mode} diagnostic compile",
        )
        assert_no_crystal_spawn(poison_marker, f"candidate {name} {mode}")
        document = parse_cli_result(result, f"candidate {name} {mode}")
        if result.returncode != 1 or document["success"] or document["executable_path"] is not None:
            raise ComparisonError(f"candidate {name} {mode}: expected a nonzero diagnostic result")
        if not isinstance(document["diagnostic"], str) or not document["diagnostic"].strip():
            raise ComparisonError(f"candidate {name} {mode}: failure omitted its diagnostic")
        if list(output_parent.iterdir()):
            raise ComparisonError(f"candidate {name} {mode}: failure left output or staging artifacts")
        return 1

    for harness in (False, True):
        label = f"candidate {name} {mode} {'harness' if harness else 'product'}"
        output_parent = root / f"{name}-{mode}-{'harness' if harness else 'product'}-parent"
        output_parent.mkdir()
        destination = output_parent / "published"
        env, _ = poison_environment(root / f"{name}-{mode}-poison", poison_marker)
        poison_marker.unlink(missing_ok=True)
        result = run_bounded(
            candidate_command(candidate, source, destination, manifest_path, target, mode, harness=harness),
            cwd=root,
            env=env,
            timeout=BUILD_TIMEOUT_SECONDS,
            label=label,
        )
        assert_no_crystal_spawn(poison_marker, label)
        document = parse_cli_result(result, label)
        if result.returncode != 0 or not document["success"] or document["diagnostic"] is not None:
            raise ComparisonError(f"{label}: successful compile did not return the success JSON contract")
        if not isinstance(document["executable_path"], str):
            raise ComparisonError(f"{label}: successful compile omitted executable_path")
        executable = verify_artifact_directory(destination, document["executable_path"], manifest, label)
        if set(path.name for path in output_parent.iterdir()) != {"published"}:
            raise ComparisonError(f"{label}: output parent contains unexpected staging artifacts")

        program_env, _ = poison_environment(root / f"{name}-{mode}-program-poison", poison_marker)
        poison_marker.unlink(missing_ok=True)
        program = run_bounded(
            [str(executable)],
            cwd=root,
            env=program_env,
            timeout=PROGRAM_TIMEOUT_SECONDS,
            label=f"run {label}",
        )
        assert_no_crystal_spawn(poison_marker, f"run {label}")
        if harness:
            expected_stdout = expectation["harness"] + "\n"
            if program.returncode != 0 or program.stdout != expected_stdout or program.stderr:
                raise ComparisonError(
                    f"{label}: expected exit 0, stdout {expected_stdout!r}, and empty stderr; "
                    f"got exit {program.returncode}, stdout {program.stdout!r}, stderr {program.stderr[:300]!r}"
                )
        elif expectation["product"] == "silent-success":
            if program.returncode != 0 or program.stdout:
                raise ComparisonError(
                    f"{label}: product must exit 0 silently; got exit {program.returncode}, stdout {program.stdout!r}"
                )
        elif program.returncode == 0 or program.stdout:
            raise ComparisonError(
                f"{label}: overflow product must fail silently; got exit {program.returncode}, stdout {program.stdout!r}"
            )
    return 2


def oracle_wrapper(source: str) -> str:
    # The fixture grammar excludes block delimiters and declarations; wrapping
    # it in begin/end preserves its value while keeping the harness oracle-only.
    return (
        "begin\n"
        "  __adamas_oracle_value = begin\n"
        + source
        + "\n  end\n"
        "  case __adamas_oracle_value\n"
        "  when Nil\n"
        "    puts \"NO_VALUE\"\n"
        "  when Int32\n"
        "    puts \"VALUE #{__adamas_oracle_value}\"\n"
        "  when Bool\n"
        "    puts \"VALUE_BOOL #{__adamas_oracle_value}\"\n"
        "  else\n"
        "    raise \"fixture produced an unsupported harness value\"\n"
        "  end\n"
        "rescue ex : OverflowError\n"
        "  puts \"OVERFLOW\"\n"
        "end\n"
    )


def oracle_function_wrapper(source_parts: list[dict]) -> str:
    # Only explicit fixture tags may place declarations outside the main-value
    # wrapper. The source itself is never scanned or rewritten.
    definitions = "".join(part["source"] for part in source_parts if part["role"] == "definition")
    main = "".join(part["source"] for part in source_parts if part["role"] == "main")
    return definitions + "\n" + oracle_wrapper(main)


def crystal_build_command(crystal: Path, source_path: Path, executable_path: Path, mode: str) -> list[str]:
    command = [str(crystal), "build"]
    if mode == "release":
        command.append("--release")
    command.extend([str(source_path), "-o", str(executable_path)])
    return command


def run_pinned_executable(executable: Path, *, cwd: Path, env: dict[str, str], label: str) -> subprocess.CompletedProcess[str]:
    return run_bounded(
        [str(executable)],
        cwd=cwd,
        env=env,
        timeout=PROGRAM_TIMEOUT_SECONDS,
        label=label,
    )


def check_oracle_case(
    *,
    case: dict,
    source_path: Path,
    crystal: Path,
    mode: str,
    cwd: Path,
    env: dict[str, str],
    wrapper_dir: Path,
) -> None:
    name = case["name"]
    expectation = case["oracle"]
    product_executable = wrapper_dir / f"{name}-{mode}-product"
    product_build = run_bounded(
        crystal_build_command(crystal, source_path, product_executable, mode),
        cwd=cwd,
        env=env,
        timeout=BUILD_TIMEOUT_SECONDS,
        label=f"pinned Crystal {name} {mode} product build",
    )
    expected_product = expectation["product"]
    if expected_product == "diagnostic":
        if product_build.returncode == 0 or product_build.stdout or not product_build.stderr.strip():
            raise ComparisonError(
                f"pinned Crystal {name} {mode}: expected a compile diagnostic; "
                f"got exit {product_build.returncode}, stdout={product_build.stdout!r}, "
                f"stderr={product_build.stderr[:300]!r}"
            )
        if product_executable.exists():
            raise ComparisonError(f"pinned Crystal {name} {mode}: diagnostic build left an executable")
        return
    if product_build.returncode != 0 or not product_executable.is_file():
        raise ComparisonError(
            f"pinned Crystal {name} {mode}: expected a successful product build; "
            f"got exit {product_build.returncode}, stdout={product_build.stdout!r}, "
            f"stderr={product_build.stderr[:300]!r}"
        )

    product = run_pinned_executable(
        product_executable,
        cwd=cwd,
        env=env,
        label=f"pinned Crystal {name} {mode} product run",
    )
    if expected_product == "silent-success":
        if product.returncode != 0 or product.stdout or product.stderr:
            raise ComparisonError(
                f"pinned Crystal {name} {mode}: expected silent success; got exit {product.returncode}, "
                f"stdout={product.stdout!r}, stderr={product.stderr[:300]!r}"
            )
    elif expected_product == "silent-failure":
        if (
            product.returncode == 0
            or product.stdout
            or "OverflowError" not in product.stderr
            or "Arithmetic overflow" not in product.stderr
        ):
            raise ComparisonError(
                f"pinned Crystal {name} {mode}: expected an overflow failure; got exit {product.returncode}, "
                f"stdout={product.stdout!r}, stderr={product.stderr[:300]!r}"
            )
    elif expected_product == "observed-output":
        expected_stdout = expectation["stdout"]
        if product.returncode != 0 or product.stdout != expected_stdout or product.stderr:
            raise ComparisonError(
                f"pinned Crystal {name} {mode}: expected stdout {expected_stdout!r}; "
                f"got exit {product.returncode}, stdout={product.stdout!r}, stderr={product.stderr[:300]!r}"
            )
    else:
        raise ComparisonError(f"{name}: unknown pinned product expectation {expected_product!r}")

    expected_tag = expectation.get("harness")
    if expected_tag is None:
        return
    wrapper_path = wrapper_dir / f"{name}-{mode}.cr"
    wrapper_executable = wrapper_dir / f"{name}-{mode}-harness"
    wrapper_source = (
        oracle_function_wrapper(case["source_parts"])
        if "source_parts" in case
        else oracle_wrapper(case["source"])
    )
    wrapper_path.write_text(wrapper_source, encoding="utf-8")
    wrapper_build = run_bounded(
        crystal_build_command(crystal, wrapper_path, wrapper_executable, mode),
        cwd=cwd,
        env=env,
        timeout=BUILD_TIMEOUT_SECONDS,
        label=f"pinned Crystal {name} {mode} harness build",
    )
    if wrapper_build.returncode != 0 or not wrapper_executable.is_file():
        raise ComparisonError(
            f"pinned Crystal {name} {mode}: harness build failed; "
            f"stdout={wrapper_build.stdout!r}, stderr={wrapper_build.stderr[:300]!r}"
        )
    wrapper = run_pinned_executable(
        wrapper_executable,
        cwd=cwd,
        env=env,
        label=f"pinned Crystal {name} {mode} harness run",
    )
    expected_stdout = expected_tag + "\n"
    if wrapper.returncode != 0 or wrapper.stdout != expected_stdout:
        raise ComparisonError(
            f"pinned Crystal {name} {mode}: expected harness {expected_stdout!r}; "
            f"got exit {wrapper.returncode}, stdout={wrapper.stdout!r}"
        )


def check_existing_destination(
    *,
    candidate: Path,
    source_path: Path,
    manifest_path: Path,
    manifest: dict,
    target: str,
    mode: str,
    root: Path,
    poison_marker: Path,
) -> None:
    for kind in ("file", "directory"):
        parent = root / f"existing-destination-{kind}-parent"
        parent.mkdir()
        destination = parent / "published"
        sentinel = destination if kind == "file" else destination / "sentinel.txt"
        if kind == "file":
            sentinel.write_text("preserve me\n", encoding="utf-8")
        else:
            destination.mkdir()
            sentinel.write_text("preserve me\n", encoding="utf-8")
        before = sentinel.read_bytes()
        env, _ = poison_environment(root / f"existing-destination-{kind}-poison", poison_marker)
        poison_marker.unlink(missing_ok=True)
        result = run_bounded(
            candidate_command(candidate, source_path, destination, manifest_path, target, mode, harness=False),
            cwd=root,
            env=env,
            timeout=BUILD_TIMEOUT_SECONDS,
            label=f"existing {kind} destination guard",
        )
        assert_no_crystal_spawn(poison_marker, f"existing {kind} destination guard")
        document = parse_cli_result(result, f"existing {kind} destination guard")
        if result.returncode != 1 or document["success"] or document["executable_path"] is not None:
            raise ComparisonError(f"candidate accepted an existing {kind} output destination")
        if not isinstance(document["diagnostic"], str) or not document["diagnostic"].strip():
            raise ComparisonError(f"candidate omitted the existing-destination diagnostic ({kind})")
        if not sentinel.is_file() or sentinel.read_bytes() != before:
            raise ComparisonError(f"candidate changed existing {kind} destination contents")
        if set(parent.iterdir()) != {destination}:
            raise ComparisonError(f"candidate left staging artifacts beside existing {kind} destination")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--candidate", type=Path, required=True)
    parser.add_argument("--crystal", type=Path, required=True)
    parser.add_argument("--fixtures", type=Path, required=True)
    parser.add_argument("--profile", choices=("core", "functions"), default="core")
    parser.add_argument("--target", required=True)
    parser.add_argument("--llvm-tool-dir", type=Path, required=True)
    parser.add_argument("--modes", default="debug,release")
    parser.add_argument("--manifest", type=Path, default=Path("tools/native/toolchain-manifest.json"))
    args = parser.parse_args()

    repo = Path(__file__).resolve().parents[2]
    candidate = args.candidate.resolve()
    if not candidate.is_file() or not os.access(candidate, os.X_OK):
        raise ComparisonError(f"candidate CLI is not an executable file: {candidate}")
    verify_owned_process_group_cleanup(repo)
    manifest_path = args.manifest.resolve()
    manifest = read_json(manifest_path, "native toolchain manifest")
    fixture_path = args.fixtures.resolve()
    _fixture_doc, cases = validate_fixture(fixture_path, args.profile)
    modes = [mode.strip() for mode in args.modes.split(",") if mode.strip()]
    if not modes or len(set(modes)) != len(modes) or any(mode not in {"debug", "release"} for mode in modes):
        raise ComparisonError("--modes must be a comma-separated, duplicate-free selection of debug,release")
    if set(modes) != {"debug", "release"}:
        raise ComparisonError("the native slice comparison requires both debug and release modes")

    with tempfile.TemporaryDirectory(prefix="adamas-native-compare-") as temporary:
        root = Path(temporary)
        cache = root / "crystal-cache"
        cache.mkdir()
        base_env = fixed_environment(os.environ, manifest, cache)
        oracle_manifest_path, oracle_manifest, _tool_paths = validate_native_manifest(
            manifest_path,
            manifest,
            repo=repo,
            target=args.target,
            llvm_tool_dir=args.llvm_tool_dir,
            env=base_env,
        )
        pin = oracle_manifest["oracle"]
        source_root = repo / ".cache" / "oracle" / f"crystal-{PIN}" / "source"
        expected_crystal = (source_root / ".build/crystal").resolve()
        crystal = args.crystal.resolve()
        if crystal != expected_crystal or not crystal.is_file() or not os.access(crystal, os.X_OK):
            raise ComparisonError(f"--crystal must be the canonical pinned compiler artifact: {expected_crystal}")

        verify = run_bounded(
            [
                sys.executable,
                str(repo / "scripts/prepare_oracle.py"),
                "--verify",
                "--manifest",
                str(oracle_manifest_path),
            ],
            cwd=repo,
            env=base_env,
            timeout=BUILD_TIMEOUT_SECONDS,
            label="pinned Crystal oracle verification",
        )
        if verify.returncode != 0:
            raise ComparisonError(f"pinned oracle verification failed: {verify.stdout[-1000:]}{verify.stderr[-1000:]}")

        version = run_bounded(
            [str(crystal), "--version"],
            cwd=repo,
            env=base_env,
            timeout=TOOL_TIMEOUT_SECONDS,
            label="pinned Crystal version",
        )
        if version.returncode != 0 or not version.stdout.startswith("Crystal 1.21.1 "):
            raise ComparisonError(f"canonical Crystal artifact reports unexpected version: {version.stdout.strip()}")

        source_dir = root / "fixture-sources"
        source_dir.mkdir()
        wrapper_dir = root / "oracle-wrappers"
        wrapper_dir.mkdir()
        sources: dict[str, Path] = {}
        for case in cases:
            source_path = source_dir / f"{case['name']}.cr"
            source_path.write_text(case["source"], encoding="utf-8")
            sources[case["name"]] = source_path

        oracle_env = base_env.copy()
        oracle_env["CRYSTAL_PATH"] = f"{source_root / 'lib'}:{source_root / 'src'}"
        oracle_env["CRYSTAL_LIBRARY_PATH"] = oracle_manifest["toolchain"]["crystal_library_path"]
        oracle_env["PATH"] = "/opt/homebrew/bin:/opt/homebrew/opt/llvm/bin:/usr/bin:/bin"
        oracle_env["CRYSTAL_CACHE_DIR"] = str(cache)

        poison_marker = root / "crystal-invoked.marker"
        source_reject = (
            next(case for case in cases if case["name"] == "zero-is-a-value")
            if args.profile == "core"
            else next(case for case in cases if case["candidate"]["compile"] == "success")
        )
        check_existing_destination(
            candidate=candidate,
            source_path=sources[source_reject["name"]],
            manifest_path=manifest_path,
            manifest=manifest,
            target=args.target,
            mode="debug",
            root=root,
            poison_marker=poison_marker,
        )

        candidate_case_checks = 0
        candidate_case_builds = 0
        for mode in modes:
            for case in cases:
                candidate_case_builds += check_candidate_case(
                    case=case,
                    source_path=sources[case["name"]],
                    candidate=candidate,
                    manifest_path=manifest_path,
                    manifest=manifest,
                    target=args.target,
                    mode=mode,
                    root=root,
                    poison_marker=poison_marker,
                )
                candidate_case_checks += 1
                check_oracle_case(
                    case=case,
                    source_path=sources[case["name"]],
                    crystal=crystal,
                    mode=mode,
                    cwd=repo,
                    env=oracle_env,
                    wrapper_dir=wrapper_dir,
                )

        oracle_product_checks = len(cases) * len(modes)
        oracle_harness_checks = sum("harness" in case["oracle"] for case in cases) * len(modes)

        comparison_label = "native slice" if args.profile == "core" else "native functions"
        print(
            f"{comparison_label} comparison passed: {len(cases)} fixtures, {','.join(modes)} modes; "
            f"{candidate_case_checks} candidate case-mode checks / {candidate_case_builds} case builds; "
            f"{oracle_product_checks} pinned Crystal product outcome checks and "
            f"{oracle_harness_checks} harness outcome checks; "
            f"target {args.target}; existing-destination and Crystal-PATH poison guards passed."
        )
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except ComparisonError as exc:
        print(f"native slice comparison failed: {exc}", file=sys.stderr)
        raise SystemExit(1)
