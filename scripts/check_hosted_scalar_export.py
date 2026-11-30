"""Link a C caller against the scalar export witness and check its overflow boundary."""

from __future__ import annotations

import argparse
import os
import shutil
import signal
import struct
import sys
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


def check(options: argparse.Namespace, work: Path, private_env: dict[str, str]) -> None:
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

    def run(command: list[str], label: str, expected_code: int = 0, expected_output: str | None = None) -> None:
        result = run_bounded(command, cwd=work, env=env, timeout=30, label=label)
        if result.returncode != expected_code or (
            expected_output is not None and (result.stdout != expected_output or result.stderr)
        ):
            raise ComparisonError(
                f"{label} expected exit {expected_code}, got {result.returncode}\n"
                f"stdout={result.stdout!r}\nstderr={result.stderr!r}"
            )

    shutil.copyfile(header_path, work / "scalar_export.h")
    clang = str(tools["clang"])
    link_flags = manifest["link_arguments"]
    compile_flags = [flag for flag in link_flags if not flag.startswith("-fuse-ld=")]
    run([clang, *compile_flags, "-std=c11", "-Wall", "-Wextra", "-Werror",
         "-I", str(work), "-c", str(CALLER), "-o", "caller.o"], "independent C compilation")
    executable = work / "scalar-export-test"
    run([clang, *link_flags, "caller.o", str(object_path), "-o", str(executable)], "C link")
    validate_macho(executable, manifest)

    run([str(executable)], "scalar C return", expected_output="scalar results ok\n")
    run([str(executable), "overflow"], "scalar C overflow", -signal.SIGTRAP, "before overflow call\n")
    print("C scalar results passed. Overflow raised SIGTRAP before returning to C.", flush=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--object", type=Path, required=True)
    parser.add_argument("--header", type=Path, required=True)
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
