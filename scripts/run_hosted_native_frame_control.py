#!/usr/bin/env python3
"""Exercise the scoped hosted native frame C ABI through the product CLI."""

from __future__ import annotations

import argparse
import json
import os
import signal
import sys
import time
from collections.abc import Callable
from functools import partial
from pathlib import Path

sys.dont_write_bytecode = True

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools/candidate"))

from compare_native_slice import (  # noqa: E402
    ComparisonError,
    fixed_environment,
    read_json,
    run_bounded,
    validate_macho,
    validate_native_manifest,
)
from native_crash_report import clean_crash_report  # noqa: E402
from run_hosted_borrowed_bytes_control import diagnostic_location_is_on_marker  # noqa: E402
from run_hosted_scalar_export_control import generated_artifacts  # noqa: E402
from test import (  # noqa: E402
    LauncherError,
    canonical_temp_root,
    cleanup_owned_environment,
    make_owned_environment,
)

FIXTURE_DIR = ROOT / "spec/native/fixtures/hosted_native_frame"
SOURCE = FIXTURE_DIR / "frame.adm"
CALLER_C = FIXTURE_DIR / "hosted_native_frame_test.c"
CALLER_CPP = FIXTURE_DIR / "hosted_native_frame_test.cpp"
OVERFLOW_SOURCE = FIXTURE_DIR / "overflow_after_stage.adm"
OVERFLOW_CALLER = FIXTURE_DIR / "overflow_after_stage_test.c"


def decode_response(response: str, label: str) -> dict:
    try:
        value = json.loads(response)
    except json.JSONDecodeError as error:
        raise ComparisonError(f"{label} response is not JSON: {error}") from error
    if not isinstance(value, dict):
        raise ComparisonError(f"{label} response must be a JSON object: {value!r}")
    return value


def run_control(
    options: argparse.Namespace,
    work: Path,
    private_env: dict[str, str],
    cancelled: Callable[[], bool],
) -> None:
    adamas = options.adamas.resolve(strict=True)
    manifest_path = options.toolchain_manifest.resolve(strict=True)
    manifest = read_json(manifest_path, "native toolchain manifest")
    target = manifest["target"]
    clang_path = Path(manifest["tools"]["clang"]["path"])
    env = fixed_environment(os.environ | private_env, manifest, Path(private_env["CRYSTAL_CACHE_DIR"]))
    run_command = partial(run_bounded, cwd=work, env=env, cancelled=cancelled)
    _, _, tools = validate_native_manifest(
        manifest_path,
        manifest,
        repo=ROOT,
        target=target,
        llvm_tool_dir=clang_path.parent,
        env=env,
        cancelled=cancelled,
    )
    clang = str(tools["clang"])
    nm = str(Path(clang).parent / "llvm-nm")
    link_flags = manifest["link_arguments"]
    compile_flags = [flag for flag in link_flags if not flag.startswith("-fuse-ld=")]

    def compile_command(source: Path, output: Path, mode: str) -> list[str]:
        return [
            str(adamas),
            "--project-root",
            str(source.parent),
            "--source",
            str(source),
            "--experimental-adamas",
            "--output-dir",
            str(output),
            "--toolchain-manifest",
            str(manifest_path),
            "--target",
            target,
            "--mode",
            mode,
        ]

    def run(
        command: list[str],
        label: str,
        *,
        expected_code: int = 0,
        expected_stdout: str | None = None,
        timeout: int = 60,
    ) -> str:
        started_ns = time.time_ns()
        result = run_command(command, timeout=timeout, label=label)
        if result.returncode < 0:
            clean_crash_report(Path(command[0]), started_ns)
        if result.returncode != expected_code:
            raise ComparisonError(
                f"{label} expected exit {expected_code}, got {result.returncode}\n"
                f"stdout={result.stdout!r}\nstderr={result.stderr!r}"
            )
        if expected_stdout is not None and result.stdout != expected_stdout:
            raise ComparisonError(
                f"{label} wrote unexpected stdout: expected {expected_stdout!r}, got {result.stdout!r}"
            )
        if result.stderr:
            raise ComparisonError(f"{label} wrote unexpected stderr: {result.stderr!r}")
        return result.stdout.strip()

    def compile_product(source: Path, label: str, mode: str) -> tuple[Path, Path]:
        output = work / f"{label}-output"
        if output.exists():
            raise ComparisonError(f"{label} output directory already exists before product compilation")
        response = run(
            compile_command(source, output, mode),
            f"product CLI compile {label}",
            timeout=120,
        )
        object_path, _ = generated_artifacts(output, response, label)
        return output, object_path

    def require_only_export(object_path: Path, label: str) -> None:
        definitions = run(
            [nm, "--format=posix", "--extern-only", "--defined-only", str(object_path)],
            f"inspect {label} object definitions",
        )
        definition_rows = [line.split()[:2] for line in definitions.splitlines() if line.split()]
        if definition_rows != [["_adamas_decode_frame", "T"]]:
            raise ComparisonError(
                f"{label} object must define only _adamas_decode_frame (T): {definitions!r}"
            )
        imports = run(
            [nm, "--format=posix", "--extern-only", "--undefined-only", str(object_path)],
            f"inspect {label} object imports",
        )
        if imports:
            raise ComparisonError(f"{label} object must have no undefined external symbols: {imports!r}")

    def compile_caller(
        object_path: Path,
        output: Path,
        mode: str,
        *,
        caller: Path = CALLER_C,
    ) -> Path:
        cxx = caller.suffix == ".cpp"
        label = f"{mode}-native-frame-cpp" if cxx else f"{mode}-native-frame-c"
        caller_object = work / f"{label}.o"
        language_flags = (
            ["-x", "c++", "-std=c++17"] if cxx else ["-std=c11"]
        )
        run(
            [clang, *compile_flags, *language_flags, "-Wall", "-Wextra", "-Werror",
             "-I", str(output), "-c", str(caller), "-o", str(caller_object)],
            f"compile independent {'C++' if cxx else 'C'} caller {label}",
        )
        undefined = run(
            [nm, "--format=posix", "--extern-only", "--undefined-only", str(caller_object)],
            f"inspect {label} caller reference",
        )
        undefined_rows = [line.split()[:2] for line in undefined.splitlines() if line.split()]
        if ["_adamas_decode_frame", "U"] not in undefined_rows:
            raise ComparisonError(
                f"{label} does not reference the unmangled C export: {undefined!r}"
            )
        executable = work / label
        run(
            [clang, *link_flags, str(caller_object), str(object_path), "-o", str(executable)],
            f"link independent {'C++' if cxx else 'C'} caller {label}",
        )
        validate_macho(executable, manifest)
        return executable

    def assert_refused_before_publication(
        name: str,
        authored: str,
        mode: str,
        *,
        expected_code: str,
        expected_message: str,
        marker: str,
    ) -> None:
        source = work / f"refusal-{name}-{mode}.adm"
        source.write_text(authored, encoding="utf-8")
        output = work / f"refusal-{name}-{mode}-output"
        children = set(work.iterdir())
        result = run_command(
            compile_command(source, output, mode),
            timeout=120,
            label=f"{mode} refusal {name}",
        )
        if result.returncode != 1 or result.stderr:
            raise ComparisonError(
                f"{mode} refusal {name} expected exit 1 with JSON only; "
                f"got {result.returncode}, stdout={result.stdout!r}, stderr={result.stderr!r}"
            )
        response = decode_response(result.stdout, f"{mode} refusal {name}")
        diagnostics = response.get("diagnostics")
        if (
            response.get("schema_version") != 1
            or response.get("status") != "refused"
            or response.get("executable_path") is not None
            or not isinstance(diagnostics, list)
            or len(diagnostics) != 1
            or output.exists()
            or set(work.iterdir()) != children
        ):
            raise ComparisonError(
                f"{mode} refusal {name} published an artifact or returned an unexpected result: "
                f"{response!r}"
            )
        diagnostic = diagnostics[0]
        if (
            not isinstance(diagnostic, dict)
            or diagnostic.get("phase") != "native"
            or diagnostic.get("code") != expected_code
            or diagnostic.get("message") != expected_message
        ):
            raise ComparisonError(
                f"{mode} refusal {name} has the wrong diagnostic: {diagnostic!r}"
            )
        diagnostic_location_is_on_marker(
            authored.encode("utf-8"),
            diagnostic.get("location"),
            source,
            marker,
            f"{mode} refusal {name}",
        )
        print(f"{mode} refusal {name}: no artifacts published", flush=True)

    source_text = SOURCE.read_text(encoding="utf-8")
    signature = "fun adamas_decode_frame(bytes : BorrowedBytes, output : FrameOutput) : FrameStatus no alloc no raise"
    if source_text.count(signature) != 1:
        raise ComparisonError("expected one frame export with both effect promises")
    for helper in ("read_header", "decode"):
        declaration = (
            f"def {helper}(bytes : BorrowedBytes, output : FrameOutput) "
            ": FrameStatus fails FrameError no alloc"
        )
        if source_text.count(declaration) != 1:
            raise ComparisonError(f"the authored no-alloc {helper} declaration is not unique")
    overflow_source = OVERFLOW_SOURCE.read_text(encoding="utf-8")
    overflow_signature = signature.replace("no alloc no raise", "no raise")
    overflow_operation = "ByteCount.new(0_u64) - bytes.size"
    if overflow_source.count(overflow_signature) != 1 or overflow_source.count(overflow_operation) != 1:
        raise ComparisonError("expected one no-raise export and one nested overflow operation")
    stage = "output.stage(kind, payload_size)"
    payload_guard = "  if ByteCount.new(payload_size.to_u64) > payload.size\n    fail => FrameError::TruncatedPayload"
    if source_text.count(stage) != 1 or source_text.count(payload_guard) != 1:
        raise ComparisonError("the staged result or payload boundary no longer has one source site")

    # The same object checker must reject a real, otherwise valid export with an
    # unknown import. This control deliberately leaves the symbol unresolved.
    unknown_source = work / "unknown-frame-import.c"
    unknown_source.write_text(
        "extern void adamas_no_alloc_unknown(void);\n"
        "void adamas_decode_frame(void) { adamas_no_alloc_unknown(); }\n",
        encoding="utf-8",
    )
    for mode in ("debug", "release"):
        label = f"{mode}-native-frame"
        output, object_path = compile_product(SOURCE, label, mode)
        require_only_export(object_path, label)
        unknown_object = work / f"{mode}-unknown-frame-import.o"
        run(
            [clang, *compile_flags, "-std=c11", "-O0" if mode == "debug" else "-O2",
             "-c", str(unknown_source), "-o", str(unknown_object)],
            f"compile {mode} unknown-import control",
        )
        try:
            require_only_export(unknown_object, f"{mode}-unknown-frame-import")
        except ComparisonError as error:
            if (
                "must have no undefined external symbols" not in str(error)
                or "_adamas_no_alloc_unknown" not in str(error)
            ):
                raise
        else:
            raise ComparisonError(f"{mode} object checker accepted the unknown import")
        print(
            f"{mode}: no-alloc frame has no undefined symbols; unknown-import control rejected",
            flush=True,
        )
        c_executable = compile_caller(object_path, output, mode)
        run(
            [str(c_executable)],
            f"independent C frame cases {mode}",
            expected_stdout="hosted native frame checks passed (13 cases)\n",
            timeout=30,
        )
        cpp_executable = compile_caller(object_path, output, mode, caller=CALLER_CPP)
        run([str(cpp_executable)], f"independent C++ frame ABI check {mode}", timeout=30)
        print(f"{mode}: C and C++ frame ABI checks passed", flush=True)

        overflow_label = f"{mode}-overflow-after-stage"
        overflow_output, overflow_object = compile_product(OVERFLOW_SOURCE, overflow_label, mode)
        require_only_export(overflow_object, overflow_label)
        overflow_executable = compile_caller(
            overflow_object, overflow_output, overflow_label, caller=OVERFLOW_CALLER,
        )
        run(
            [str(overflow_executable)],
            f"{mode} nested overflow after staging output",
            expected_stdout="",
            timeout=30,
        )
        print(f"{mode}: nested overflow trapped without changing the C buffer", flush=True)

    invalid_signature = source_text.replace(
        signature,
        "fun adamas_decode_frame(output : FrameOutput, bytes : BorrowedBytes) : FrameStatus no alloc no raise",
    )
    invalid_stage = source_text.replace(stage, "output.stage(kind, payload_size.to_u64)")
    if invalid_signature == source_text or invalid_stage == source_text:
        raise ComparisonError("could not construct the invalid-signature and invalid-stage controls")
    for mode in ("debug", "release"):
        signature_marker = "fun adamas_decode_frame(output : FrameOutput, bytes : BorrowedBytes) : FrameStatus"
        assert_refused_before_publication(
            "invalid-signature",
            invalid_signature,
            mode,
            expected_code="UnsupportedSyntax",
            expected_message=(
                "hosted frame C export requires BorrowedBytes and FrameOutput parameters, "
                "in that order, and a FrameStatus result"
            ),
            marker=signature_marker,
        )
        assert_refused_before_publication(
            "unknown-unwind",
            overflow_source.replace(overflow_operation, "unverified(bytes)"),
            mode,
            expected_code="NoRaiseUnproven",
            expected_message=(
                "cannot prove no raise for adamas_decode_frame -> decode -> read_count: "
                "unknown unwinding effect of call 'unverified' "
                "(no captured top-level free function named unverified)"
            ),
            marker="unverified(bytes)",
        )
        stage_marker = "output.stage(kind, payload_size.to_u64)"
        assert_refused_before_publication(
            "invalid-stage",
            invalid_stage,
            mode,
            expected_code="InvalidType",
            expected_message="stage requires a FrameOutput receiver and two UInt32 fields",
            marker=stage_marker,
        )

        handling = next(line.strip() for line in source_text.splitlines() if "handle(decode(" in line)
        for status in ("Ok", "InvalidArgument", "TruncatedPayload"):
            invalid = handling.replace("FrameStatus::TruncatedHeader", f"FrameStatus::{status}")
            assert_refused_before_publication(
                f"invalid-mapping-{status}",
                source_text.replace(handling, invalid),
                mode,
                expected_code="InvalidType",
                expected_message="frame errors require distinct, non-reserved FrameStatus values",
                marker=invalid,
            )

    relaxed_threshold = source_text.replace(
        payload_guard,
        "  if ByteCount.new(payload_size.to_u64 - 1_u64) > payload.size\n    fail => FrameError::TruncatedPayload",
    )
    if relaxed_threshold == source_text:
        raise ComparisonError("could not construct the one-byte relaxed payload threshold control")
    relaxed_path = work / "relaxed-payload-threshold.adm"
    relaxed_path.write_text(relaxed_threshold, encoding="utf-8")
    relaxed_output, relaxed_object = compile_product(relaxed_path, "relaxed-payload-threshold", "debug")
    relaxed_caller = compile_caller(relaxed_object, relaxed_output, "relaxed-threshold")
    threshold_probe = run_command(
        [str(relaxed_caller), "--threshold-probe"],
        timeout=30,
        label="one-byte relaxed payload threshold sensitivity control",
    )
    if threshold_probe.returncode != 1 or "one-byte-short frame" not in threshold_probe.stderr:
        raise ComparisonError(
            "the one-byte relaxed payload threshold was not detected by the C control: "
            f"exit={threshold_probe.returncode}, stdout={threshold_probe.stdout!r}, "
            f"stderr={threshold_probe.stderr!r}"
        )
    print("one-byte relaxed payload threshold: detected", flush=True)

    # The old three-byte assumption admits an incomplete header and counts one
    # header byte as payload. Both boundary inputs must expose that error.
    baseline_path = FIXTURE_DIR / "legacy_header.adm"
    output, obj = compile_product(baseline_path, "legacy-correct-header", "debug")
    baseline_caller = compile_caller(obj, output, "legacy-correct-header")
    run(
        [str(baseline_caller)],
        "legacy four-byte header passes the same boundary cases",
        expected_stdout="hosted native frame checks passed (13 cases)\n",
        timeout=30,
    )
    baseline = baseline_path.read_text(encoding="utf-8")
    original = "header_size = ByteCount.new(4_u64)"
    if baseline.count(original) != 1:
        raise ComparisonError("the legacy decoder lost its independent header-size constant")
    legacy_path = work / "legacy-three-byte-header.adm"
    legacy_path.write_text(baseline.replace(original, "header_size = ByteCount.new(3_u64)"), encoding="utf-8")
    legacy_output, legacy_object = compile_product(legacy_path, "legacy-three-byte-header", "debug")
    legacy_caller = compile_caller(legacy_object, legacy_output, "legacy-three-byte-header")
    run([str(legacy_caller), "--legacy-header-probe"], "legacy header accepts both truncated frames", timeout=30)
    print("legacy three-byte header: incorrect success detected for both boundary inputs", flush=True)

    repeated_stage = source_text.replace(
        stage,
        f"{stage}\n    output.stage(0x12345678_u32, 0x9abcdef0_u32)",
    )
    if repeated_stage == source_text:
        raise ComparisonError("could not construct the repeated-stage replacement control")
    repeated_path = work / "repeated-output-stage.adm"
    repeated_path.write_text(repeated_stage, encoding="utf-8")
    repeated_output, repeated_object = compile_product(
        repeated_path, "repeated-output-stage", "debug",
    )
    repeated_caller = compile_caller(repeated_object, repeated_output, "repeated-stage")
    run(
        [str(repeated_caller), "--stage-replacement-probe"],
        "repeated stage replaces both staged fields",
        timeout=30,
    )
    print("repeated stage: last staged pair observed by C", flush=True)

    payload_read = "  payload_size, payload = try after_kind.take_u16_be(FrameError::TruncatedHeader)\n"
    stage_before_failure = source_text.replace(payload_read, payload_read + "  staged = output\n")
    stage_before_failure = stage_before_failure.replace(
        payload_guard,
        "  if ByteCount.new(payload_size.to_u64) > payload.size\n"
        "    staged.stage(kind, payload_size)\n"
        "    fail => FrameError::TruncatedPayload",
    )
    if stage_before_failure == source_text or stage_before_failure.count("staged = output") != 1:
        raise ComparisonError("could not construct the stage-before-failure control")
    staged_path = work / "stage-before-failure.adm"
    staged_path.write_text(stage_before_failure, encoding="utf-8")
    staged_output, staged_object = compile_product(staged_path, "stage-before-failure", "debug")
    staged_caller = compile_caller(staged_object, staged_output, "stage-before-failure")
    run(
        [str(staged_caller)],
        "staging before TruncatedPayload keeps C output unchanged",
        expected_stdout="hosted native frame checks passed (13 cases)\n",
        timeout=30,
    )
    print("staging through an alias before failure: C output remains unchanged", flush=True)

    missing_stage = source_text.replace(f"  {stage}\n  FrameStatus::Ok", "  FrameStatus::Ok")
    if missing_stage == source_text:
        raise ComparisonError("could not construct the missing-stage trap control")
    missing_stage_path = work / "missing-output-stage.adm"
    missing_stage_path.write_text(missing_stage, encoding="utf-8")
    missing_output, missing_object = compile_product(
        missing_stage_path, "missing-output-stage", "debug",
    )
    trap_label = f"frame-trap-{work.name.removeprefix('adamas-test-')}"
    missing_caller = compile_caller(missing_object, missing_output, trap_label)
    started_ns = time.time_ns()
    try:
        missing_result = run_command(
            [str(missing_caller)],
            timeout=30,
            label="missing staged output trap control",
        )
    except InterruptedError:
        clean_crash_report(missing_caller, started_ns)
        raise
    if missing_result.returncode < 0:
        clean_crash_report(missing_caller, started_ns)
    if (
        missing_result.returncode != -signal.SIGTRAP
        or missing_result.stdout
        or missing_result.stderr
    ):
        raise ComparisonError(
            "Ok without FrameOutput.stage must trap with SIGTRAP before returning to C; "
            f"got exit={missing_result.returncode}, stdout={missing_result.stdout!r}, "
            f"stderr={missing_result.stderr!r}"
        )
    print("missing output stage: trapped with SIGTRAP", flush=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--adamas", type=Path, required=True, help="built Adamas product CLI")
    parser.add_argument(
        "--toolchain-manifest",
        type=Path,
        default=ROOT / "tools/native/toolchain-manifest.json",
    )
    parser.add_argument("--temp-root", help="parent for the private control build directory")
    options = parser.parse_args()

    interrupted: int | None = None

    def mark_interrupted(signum: int, _frame: object) -> None:
        # Let the bounded runner reap its separate process group before exiting.
        nonlocal interrupted
        if interrupted is None:
            interrupted = signum

    for signum in (signal.SIGINT, signal.SIGTERM):
        signal.signal(signum, mark_interrupted)
    try:
        root = canonical_temp_root(options.temp_root)
        work, env = make_owned_environment(root)
        print(f"Owned scratch: {work}", flush=True)
        try:
            run_control(options, work, env, lambda: interrupted is not None)
        finally:
            cleanup_owned_environment(work, root)
    except InterruptedError:
        if interrupted is not None:
            return 128 + interrupted
        print("hosted native frame control: interrupted", file=sys.stderr)
        return 1
    except (ComparisonError, LauncherError, OSError, KeyError, json.JSONDecodeError) as error:
        print(f"hosted native frame control: {error}", file=sys.stderr)
        return 1
    return 128 + interrupted if interrupted is not None else 0


if __name__ == "__main__":
    raise SystemExit(main())
