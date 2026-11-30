"""Exercise borrowed read-only bytes through the hosted product C boundary."""

from __future__ import annotations

import argparse
import json
import os
import pwd
import re
import signal
import stat
import sys
import time
from pathlib import Path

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
from run_hosted_scalar_export_control import generated_artifacts as authenticate_artifacts  # noqa: E402
from test import (  # noqa: E402
    LauncherError,
    canonical_temp_root,
    cleanup_owned_environment,
    make_owned_environment,
)

FIXTURE_DIR = ROOT / "spec/native/fixtures/hosted_borrowed_bytes"
EXPORT_FIXTURE = FIXTURE_DIR / "export.adm"
CALLER_FIXTURE = FIXTURE_DIR / "borrowed_bytes_test.c"
ONE_BYTE_ADVERSARY = FIXTURE_DIR / "one_byte_guard_adversary.c"
CRASH_REPORT_WAIT_SECONDS = 3.0

NEGATIVE_CASES = (
    (
        "wrong_unit",
        "InvalidType",
        "ByteCount.new(cursor)",
        "read_u16_be requires a BorrowedBytes receiver, a ByteOffset, and a UInt32 fallback",
    ),
    ("offset_plus_offset", "InvalidType", "bytes.start + bytes.start", None),
    ("raw_pointer_parameter", "UnsupportedSyntax", "Pointer(UInt8)", None),
    ("raw_index", "UnsupportedSyntax", "bytes[cursor]", None),
    ("construct_view", "UnsupportedSyntax", "BorrowedBytes.new", None),
    ("return_view", "UnsupportedSyntax", ": BorrowedBytes", None),
    ("second_borrowed_input", "UnsupportedSyntax", "second : BorrowedBytes", None),
)


def clean_crash_report(executable: Path, started_ns: int) -> None:
    """Remove only a fresh macOS crash report named for our private process."""
    uid = os.getuid()
    reports = Path(pwd.getpwuid(uid).pw_dir) / "Library/Logs/DiagnosticReports"
    deadline = time.monotonic() + CRASH_REPORT_WAIT_SECONDS
    while True:
        for report in reports.glob(f"{executable.name}-*.ips"):
            try:
                info = report.lstat()
                if stat.S_ISREG(info.st_mode) and info.st_uid == uid and info.st_mtime_ns >= started_ns:
                    report.unlink()
                    return
            except FileNotFoundError:
                continue
        if time.monotonic() >= deadline:
            return
        time.sleep(0.05)


def require_borrowed_prototype(header_path: Path, label: str) -> None:
    header = header_path.read_text(encoding="utf-8")
    prototype = re.compile(
        r"(?m)^\s*uint32_t\s+adamas_read_u16_be\s*\(\s*"
        r"const\s+uint8_t\s*\*\s*(?:[A-Za-z_]\w*)?\s*,\s*"
        r"uint64_t(?:\s+[A-Za-z_]\w*)?\s*,\s*"
        r"uint64_t(?:\s+[A-Za-z_]\w*)?\s*\)\s*;"
    )
    if len(prototype.findall(header)) != 1:
        raise ComparisonError(
            f"{label} header must declare exactly "
            "uint32_t adamas_read_u16_be(const uint8_t *, uint64_t, uint64_t)"
        )


def diagnostic_location_is_on_marker(
    source: bytes, location: object, path: Path, marker: str, label: str,
) -> None:
    if not isinstance(location, dict):
        raise ComparisonError(f"{label} refusal has no source location")
    start = location.get("start_byte")
    end = location.get("end_byte")
    if location.get("path") != str(path.resolve(strict=True)):
        raise ComparisonError(f"{label} refusal does not point to its source file: {location!r}")
    if not isinstance(start, int) or not isinstance(end, int) or not (0 <= start < end <= len(source)):
        raise ComparisonError(f"{label} refusal has an invalid source byte range: {location!r}")
    marker_bytes = marker.encode("utf-8")
    marker_start = source.find(marker_bytes)
    if marker_start < 0:
        raise ComparisonError(f"{label} marker is absent from its fixture")
    marker_end = marker_start + len(marker_bytes)
    if end <= marker_start or start >= marker_end:
        raise ComparisonError(f"{label} diagnostic range misses {marker!r}: {location!r}")


def run_control(options: argparse.Namespace, work: Path, private_env: dict[str, str]) -> None:
    adamas = options.adamas.resolve(strict=True)
    fixture = EXPORT_FIXTURE.resolve(strict=True)
    manifest_path = options.toolchain_manifest.resolve(strict=True)
    manifest = read_json(manifest_path, "native toolchain manifest")
    target = manifest["target"]
    clang_path = Path(manifest["tools"]["clang"]["path"])
    env = fixed_environment(os.environ | private_env, manifest, Path(private_env["CRYSTAL_CACHE_DIR"]))
    _, _, tools = validate_native_manifest(
        manifest_path,
        manifest,
        repo=ROOT,
        target=target,
        llvm_tool_dir=clang_path.parent,
        env=env,
    )

    def run(
        command: list[str],
        label: str,
        *,
        expected_code: int = 0,
        expected_stdout: str | None = None,
        timeout: int = 60,
    ) -> str:
        started_ns = time.time_ns()
        result = run_bounded(command, cwd=work, env=env, timeout=timeout, label=label)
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

    def compile_command(source: Path, project: Path, output: Path, mode: str) -> list[str]:
        return [
            str(adamas),
            "--project-root",
            str(project),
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

    for name, code, marker, message in NEGATIVE_CASES:
        authored = (FIXTURE_DIR / f"{name}.adm").read_text(encoding="utf-8")
        source_path = work / f"refusal-{name}.adm"
        source_path.write_text(authored, encoding="utf-8")
        source_bytes = authored.encode("utf-8")
        output = work / f"refusal-{name}-output"
        children = set(work.iterdir())
        for mode in ("debug", "release"):
            result = run_bounded(
                compile_command(source_path, work, output, mode),
                cwd=work,
                env=env,
                timeout=120,
                label=f"{mode} refusal {name}",
            )
            if result.returncode != 1 or result.stderr:
                raise ComparisonError(
                    f"{mode} refusal {name} expected exit 1 with JSON only; "
                    f"got {result.returncode}, stdout={result.stdout!r}, stderr={result.stderr!r}"
                )
            try:
                response = json.loads(result.stdout)
            except json.JSONDecodeError as error:
                raise ComparisonError(f"{mode} refusal {name} response is not JSON: {error}") from error
            diagnostics = response.get("diagnostics") if isinstance(response, dict) else None
            if (
                not isinstance(response, dict)
                or response.get("schema_version") != 1
                or response.get("status") != "refused"
                or response.get("executable_path") is not None
                or not isinstance(diagnostics, list)
                or len(diagnostics) != 1
            ):
                raise ComparisonError(
                    f"{mode} refusal {name} returned an unexpected product result: {response!r}"
                )
            diagnostic = diagnostics[0]
            if (
                not isinstance(diagnostic, dict)
                or diagnostic.get("phase") != "native"
                or diagnostic.get("code") != code
                or not isinstance(diagnostic.get("message"), str)
                or not diagnostic["message"]
            ):
                raise ComparisonError(f"{mode} refusal {name} has the wrong diagnostic: {diagnostic!r}")
            if message is not None and message not in diagnostic["message"]:
                raise ComparisonError(
                    f"{mode} refusal {name} lost its cause-specific diagnostic: {diagnostic!r}"
                )
            diagnostic_location_is_on_marker(
                source_bytes, diagnostic.get("location"), source_path, marker, f"{mode} refusal {name}",
            )
            if set(work.iterdir()) != children or output.exists():
                raise ComparisonError(f"{mode} refusal {name} left a published or staging path")
        print(f"refusal {name}: {code}, source-ranged, no artifacts", flush=True)

    clang = str(tools["clang"])
    nm = str(Path(clang).parent / "llvm-nm")
    link_flags = manifest["link_arguments"]
    compile_flags = [flag for flag in link_flags if not flag.startswith("-fuse-ld=")]
    caller_objects: list[Path] = []

    for mode in ("debug", "release"):
        label = f"{mode}-borrowed-bytes"
        output = work / label
        if output.exists():
            raise ComparisonError(f"{label} output directory already exists before product compilation")
        response = run(
            compile_command(fixture, ROOT, output, mode),
            f"product CLI compile {label}",
            timeout=120,
        )
        object_path, header_path = authenticate_artifacts(output, response, label)
        require_borrowed_prototype(header_path, label)

        definitions = run(
            [nm, "--format=posix", "--extern-only", "--defined-only", str(object_path)],
            f"inspect {label} object definitions",
        )
        definition_rows = [line.split()[:2] for line in definitions.splitlines() if line.split()]
        if definition_rows != [["_adamas_read_u16_be", "T"]]:
            raise ComparisonError(
                f"{label} object must define only _adamas_read_u16_be (T): {definitions!r}"
            )
        imports = run(
            [nm, "--format=posix", "--extern-only", "--undefined-only", str(object_path)],
            f"inspect {label} object imports",
        )
        if imports:
            raise ComparisonError(f"{label} object must have no undefined external symbols: {imports!r}")

        caller_object = work / f"{label}-caller.o"
        run(
            [
                clang,
                *compile_flags,
                "-std=c11",
                "-Wall",
                "-Wextra",
                "-Werror",
                "-I",
                str(output),
                "-c",
                str(CALLER_FIXTURE),
                "-o",
                str(caller_object),
            ],
            f"compile independent C caller {label}",
        )
        undefined = run(
            [nm, "--format=posix", "--extern-only", "--undefined-only", str(caller_object)],
            f"inspect {label} C caller reference",
        )
        undefined_rows = [line.split()[:2] for line in undefined.splitlines() if line.split()]
        if ["_adamas_read_u16_be", "U"] not in undefined_rows:
            raise ComparisonError(f"{label} C caller does not reference the exported function: {undefined!r}")

        executable = work / f"{label}-caller"
        run(
            [clang, *link_flags, str(caller_object), str(object_path), "-o", str(executable)],
            f"link independent C caller {label}",
        )
        validate_macho(executable, manifest)
        result = run(
            [str(executable)],
            f"C borrowed-byte boundary checks {mode}",
            expected_stdout=(
                "before guard-page call\n"
                "guard page fallback ok\n"
                "borrowed byte checks ok\n"
            ),
            timeout=30,
        )
        print(f"{mode}: {result.replace(chr(10), '; ')}", flush=True)

        cpp_object = work / f"{label}-caller-cpp.o"
        run(
            [
                clang,
                *compile_flags,
                "-x",
                "c++",
                "-std=c++17",
                "-Wall",
                "-Wextra",
                "-Werror",
                "-I",
                str(output),
                "-c",
                str(FIXTURE_DIR / "borrowed_bytes_cpp_test.cpp"),
                "-o",
                str(cpp_object),
            ],
            f"compile independent C++ caller {label}",
        )
        cpp_executable = work / f"{label}-caller-cpp"
        run(
            [clang, *link_flags, str(cpp_object), str(object_path), "-o", str(cpp_executable)],
            f"link independent C++ caller {label}",
        )
        validate_macho(cpp_executable, manifest)
        run([str(cpp_executable)], f"C++ borrowed-byte boundary check {mode}", expected_stdout="")
        print(f"{mode}: C++ linkage and signature passed", flush=True)
        caller_objects.append(caller_object)

    adversary_object = work / "one-byte-guard-adversary.o"
    run(
        [clang, *compile_flags, "-std=c11", "-Wall", "-Wextra", "-Werror",
         "-c", str(ONE_BYTE_ADVERSARY), "-o", str(adversary_object)],
        "compile one-byte-check guard adversary",
    )
    adversary_executable = work / f"one-byte-guard-adversary-{work.name.rsplit('-', 1)[-1]}"
    run(
        [clang, *link_flags, str(caller_objects[0]), str(adversary_object), "-o", str(adversary_executable)],
        "link one-byte-check guard adversary",
    )
    validate_macho(adversary_executable, manifest)
    started_ns = time.time_ns()
    negative = run_bounded(
        [str(adversary_executable), "--guard-page-only"],
        cwd=work,
        env=env,
        timeout=30,
        label="one-byte-check guard-page sensitivity control",
    )
    if negative.returncode < 0:
        clean_crash_report(adversary_executable, started_ns)
    accepted_faults = {-signal.SIGSEGV, -signal.SIGBUS}
    if (
        negative.returncode not in accepted_faults
        or negative.stdout != "before guard-page call\n"
        or negative.stderr
    ):
        raise ComparisonError(
            "one-byte-check guard-page sensitivity control must die with SIGSEGV or SIGBUS "
            "after entering the call; "
            f"got exit {negative.returncode}, stdout={negative.stdout!r}, stderr={negative.stderr!r}"
        )
    signal_number = -negative.returncode
    print(f"guard-page sensitivity control: one-byte check died from signal {signal_number}", flush=True)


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
    try:
        root = canonical_temp_root(options.temp_root)
        work, env = make_owned_environment(root)
        print(f"Owned scratch: {work}", flush=True)
        try:
            run_control(options, work, env)
        finally:
            cleanup_owned_environment(work, root)
    except (ComparisonError, LauncherError, OSError, KeyError, json.JSONDecodeError) as error:
        print(f"hosted borrowed-bytes control: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
