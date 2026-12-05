"""Link a C caller against the scalar export witness and check its overflow boundary."""

from __future__ import annotations

import argparse
import os
import pwd
import signal
import stat
import struct
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools/candidate"))

from compare_native_slice import (
    ComparisonError,
    fixed_environment,
    read_json,
    run_bounded,
    validate_macho,
    validate_native_manifest,
)
from test import LauncherError, canonical_temp_root, cleanup_owned_environment, make_owned_environment


CALLER = ROOT / "spec/native/fixtures/hosted_scalar/scalar_export_test.c"
CPP_CALLER = ROOT / "spec/native/fixtures/hosted_scalar/scalar_export_test.cpp"
U64_CALLER = ROOT / "spec/native/fixtures/hosted_scalar/scalar_export_u64_test.c"
U64_CPP_CALLER = ROOT / "spec/native/fixtures/hosted_scalar/scalar_export_u64_test.cpp"
# ReportCrash can publish the report more than four seconds after the trap.
CRASH_REPORT_WAIT_SECONDS = 5.0


def clean_crash_report(executable: Path, started_ns: int) -> None:
    # ReportCrash uses the account's home, even when the child has a private HOME.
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


def check(options: argparse.Namespace, work: Path, private_env: dict[str, str]) -> None:
    is_u64 = options.abi == "uint64"
    export_symbol = "_adamas_checked_u64" if is_u64 else "_adamas_checked_add"
    c_caller_source = U64_CALLER if is_u64 else CALLER
    cpp_caller_source = U64_CPP_CALLER if is_u64 else CPP_CALLER
    object_path = options.object.resolve(strict=True)
    header_path = options.header.resolve(strict=True)
    if not object_path.is_file() or not header_path.is_file():
        raise ComparisonError("expected an object file and a header file")
    with object_path.open("rb") as artifact:
        object_header = artifact.read(32)
    if len(object_header) != 32:
        raise ComparisonError("truncated Mach-O header")
    magic, cpu_type, _cpu_subtype, file_type = struct.unpack_from("<IIII", object_header)
    if magic != 0xFEEDFACF or file_type != 1:
        raise ComparisonError("expected a 64-bit little-endian Mach-O relocatable object")
    if cpu_type != 0x0100000C:
        raise ComparisonError("expected an arm64 object")

    manifest_path = options.toolchain_manifest.resolve(strict=True)
    manifest = read_json(manifest_path, "native toolchain manifest")
    clang_path = Path(manifest["tools"]["clang"]["path"])
    env = fixed_environment(os.environ | private_env, manifest, Path(private_env["CRYSTAL_CACHE_DIR"]))
    _, _, tools = validate_native_manifest(
        manifest_path, manifest, repo=ROOT, target=manifest["target"], llvm_tool_dir=clang_path.parent, env=env,
    )
    # Use a short, run-specific name to identify the asynchronous macOS report.
    run_id = work.name.rsplit("-", 1)[-1]
    executable = work / f"scalar-{run_id}"
    cpp_executable = work / f"scalar-cpp-{run_id}"
    crash_executables = {str(executable), str(cpp_executable)}

    def run(command: list[str], label: str, expected_code: int = 0, expected_output: str | None = None) -> str:
        started_ns = time.time_ns()
        result = run_bounded(command, cwd=work, env=env, timeout=30, label=label)
        if command[0] in crash_executables and result.returncode < 0:
            clean_crash_report(Path(command[0]), started_ns)
        if result.returncode != expected_code or (
            expected_output is not None and (result.stdout != expected_output or result.stderr)
        ):
            raise ComparisonError(
                f"{label} expected exit {expected_code}, got {result.returncode}\n"
                f"stdout={result.stdout!r}\nstderr={result.stderr!r}"
            )
        if result.stderr:
            raise ComparisonError(f"{label} wrote unexpected stderr: {result.stderr!r}")
        return result.stdout

    nm = str(tools["clang"].parent / "llvm-nm")
    version = run([nm, "--version"], "LLVM symbol inspector version")
    if not any(line.split()[-3:] == ["LLVM", "version", manifest["llvm_version"]]
               for line in version.splitlines()):
        raise ComparisonError("llvm-nm version differs from the native manifest")

    def symbol_rows(artifact: Path, only: str) -> list[tuple[str, str]]:
        output = run(
            [nm, "--format=posix", "--extern-only", only, str(artifact)],
            f"inspect symbols in {artifact.name}",
        )
        rows = []
        for line in output.splitlines():
            fields = line.split()
            if len(fields) < 2:
                raise ComparisonError(f"{artifact.name}: malformed llvm-nm symbol row {line!r}")
            rows.append((fields[0], fields[1]))
        return sorted(rows)

    def display_symbols(rows: list[tuple[str, str]]) -> str:
        return ", ".join(f"{name} ({kind})" for name, kind in rows) or "<none>"

    def require_symbol(artifact: Path, only: str, kind: str, requirement: str) -> None:
        symbols = symbol_rows(artifact, only)
        if (export_symbol, kind) not in symbols:
            raise ComparisonError(f"{artifact.name} must {requirement} {export_symbol} ({kind})")

    export_definitions = symbol_rows(object_path, "--defined-only")
    expected_definitions = [(export_symbol, "T")]
    if export_definitions != expected_definitions:
        raise ComparisonError(
            f"{object_path.name} must define only {export_symbol} (T); "
            f"found {display_symbols(export_definitions)}"
        )
    export_undefined = symbol_rows(object_path, "--undefined-only")
    if export_undefined:
        raise ComparisonError(
            f"{object_path.name} must have no undefined external symbols; "
            f"found {display_symbols(export_undefined)}"
        )

    (work / "scalar_export.h").write_bytes(header_path.read_bytes())
    clang = str(tools["clang"])
    link_flags = manifest["link_arguments"]
    compile_flags = [flag for flag in link_flags if not flag.startswith("-fuse-ld=")]
    caller = work / "caller.o"
    run([clang, *compile_flags, "-std=c11", "-Wall", "-Wextra", "-Werror",
         "-I", str(work), "-c", str(c_caller_source), "-o", str(caller)], "independent C compilation")
    require_symbol(caller, "--undefined-only", "U", "reference")
    run([clang, *link_flags, str(caller), str(object_path), "-o", str(executable)], "C link")
    validate_macho(executable, manifest)

    if is_u64:
        run([str(executable)], "UInt64 scalar C return", expected_output="UInt64 C scalar results ok\n")
        run(
            [str(executable), "add-overflow"],
            "UInt64 C addition overflow",
            -signal.SIGTRAP,
            "before UInt64 addition overflow\n",
        )
        run(
            [str(executable), "sub-underflow"],
            "UInt64 C subtraction underflow",
            -signal.SIGTRAP,
            "before UInt64 subtraction underflow\n",
        )
        run(
            [str(executable), "inverted-guard-underflow"],
            "UInt64 C inverted guard underflow",
            -signal.SIGTRAP,
            "before inverted UInt64 guard underflow\n",
        )
    else:
        run([str(executable)], "scalar C return", expected_output="scalar results ok\n")
        run([str(executable), "overflow"], "scalar C overflow", -signal.SIGTRAP, "before overflow call\n")

    cpp_caller = work / "caller-cpp.o"
    run([clang, *compile_flags, "-x", "c++", "-std=c++17", "-Wall", "-Wextra", "-Werror",
         "-I", str(work), "-c", str(cpp_caller_source), "-o", str(cpp_caller)], "independent C++ compilation")
    cpp_symbols = symbol_rows(cpp_caller, "--undefined-only")
    if cpp_symbols != [(export_symbol, "U")]:
        raise ComparisonError(
            f"C++ caller must have the unmangled {export_symbol} (U) reference only; "
            f"found {display_symbols(cpp_symbols)}"
        )
    run([clang, *link_flags, str(cpp_caller), str(object_path), "-o", str(cpp_executable)], "C++ link")
    validate_macho(cpp_executable, manifest)
    if is_u64:
        run([str(cpp_executable)], "UInt64 scalar C++ return")
        print(
            "Generated C/C++ headers and independent UInt64 signatures passed; "
            "addition overflow, subtraction underflow, and forced inverted-guard underflow raised SIGTRAP in C.",
            flush=True,
        )
    else:
        run([str(cpp_executable)], "scalar C++ return")
        print("C and C++ callers passed. C overflow raised SIGTRAP before returning to C.", flush=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--object", type=Path, required=True)
    parser.add_argument("--header", type=Path, required=True)
    parser.add_argument(
        "--abi", choices=("signed32", "uint64"), default="signed32",
        help="export ABI to validate (default: signed32)",
    )
    parser.add_argument("--toolchain-manifest", type=Path, default=ROOT / "tools/native/toolchain-manifest.json")
    parser.add_argument("--temp-root", help="parent for the private C build directory")
    options = parser.parse_args()
    try:
        root = canonical_temp_root(options.temp_root)
        work, env = make_owned_environment(root)
        try:
            check(options, work, env)
        finally:
            cleanup_owned_environment(work, root)
    except (ComparisonError, LauncherError, OSError, KeyError) as error:
        print(f"scalar C export check: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
