"""Run the explicit-status frame witness with a Crystal object and a C main."""

from __future__ import annotations

import argparse
import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "scripts"), str(ROOT / "tools/candidate")]

from prepare_oracle import OracleError, validate_source
from test import (
    PINNED_CRYSTAL_COMMIT,
    LauncherError,
    canonical_temp_root,
    choose_crystal,
    cleanup_owned_environment,
    make_owned_environment,
    sha256_file,
    source_root_for,
)
from compare_native_slice import (
    ComparisonError,
    fixed_environment,
    read_json,
    run_bounded,
    validate_macho,
    validate_native_manifest,
)


FIXTURE = ROOT / "spec/native/fixtures/hosted_frame"


def run_control(options: argparse.Namespace, work: Path, private_env: dict[str, str]) -> None:
    crystal = choose_crystal(options.crystal)
    source_root = source_root_for(crystal)
    if source_root is None:
        raise LauncherError("the pinned Crystal executable must be in its oracle source/.build directory")
    manifest_path = options.toolchain_manifest.resolve(strict=True)
    manifest = read_json(manifest_path, "native toolchain manifest")
    clang_path = Path(manifest["tools"]["clang"]["path"])
    target = manifest["target"]
    env = fixed_environment(os.environ | private_env, manifest, Path(private_env["CRYSTAL_CACHE_DIR"]))
    env["CRYSTAL_PATH"] = os.pathsep.join(str(source_root / path) for path in ("lib", "src"))
    oracle_manifest_path, _, tools = validate_native_manifest(
        manifest_path, manifest, repo=ROOT, target=target, llvm_tool_dir=clang_path.parent, env=env,
    )
    receipt = read_json(source_root.parent / "oracle-build.json", "pinned Crystal build receipt")
    if (
        receipt["pin"] != PINNED_CRYSTAL_COMMIT
        or receipt["manifest_sha256"] != sha256_file(oracle_manifest_path)
        or receipt["compiler"]["sha256"] != sha256_file(crystal)
        or receipt["source_tree_sha256"] != validate_source(source_root)
    ):
        raise LauncherError("Crystal executable or source differs from the pinned build receipt")

    def run(command: list[str], label: str) -> None:
        result = run_bounded(command, cwd=work, env=env, timeout=90, label=label)
        if result.returncode != 0:
            raise ComparisonError(f"{label} exited {result.returncode}\n{result.stdout}{result.stderr}")

    clang = str(tools["clang"])
    build = [str(crystal), "build", "--target", target, "--no-color", "-D", "without_main", "-D", "gc_none"]
    link_flags = manifest["link_arguments"]
    compile_flags = [flag for flag in link_flags if not flag.startswith("-fuse-ld=")]
    source = FIXTURE / "frame.adm"
    harness = FIXTURE / "hosted_frame_test.c"
    run([clang, *compile_flags, "-std=c11", "-Wall", "-Wextra", "-Werror",
         "-c", str(harness), "-o", "caller.o"], "independent C compilation")
    for level in ("0", "2"):
        artifact = f"frame-O{level}"
        run([*build, "--cross-compile", "--single-module", "--no-debug", "-O", level,
             str(source), "-o", artifact], f"Crystal object at -O{level}")
        run([clang, *link_flags, "caller.o", f"{artifact}.o", "-liconv", "-o", artifact],
            f"C link at -O{level}")
        validate_macho(work / artifact, manifest)
        run([str(work / artifact)], f"C frame checks at -O{level}")
        print(f"C frame checks passed at -O{level}", flush=True)

    authored = source.read_text(encoding="utf-8")
    arguments = "FrameByteOffset.new(0_u64), size"
    if authored.count(arguments) != 1:
        raise ComparisonError("the nominal byte argument swap no longer has one source site")
    swapped = work / "swapped.adm"
    swapped.write_text(authored.replace(arguments, "size, FrameByteOffset.new(0_u64)"), encoding="utf-8")
    result = run_bounded(
        [*build, "--no-codegen", str(swapped)], cwd=work, env=env, timeout=90, label="byte-unit swap",
    )
    expected = "expected argument #2 to 'read_u16_be' to be FrameByteOffset, not FrameByteCount"
    if result.returncode != 1 or expected not in result.stderr:
        raise ComparisonError(f"the byte-unit swap did not produce the expected diagnostic\n{result.stderr}")
    print("Crystal rejected the swapped byte units", flush=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--crystal", help="pinned oracle executable override")
    parser.add_argument("--temp-root", help="parent for the private build directory")
    parser.add_argument(
        "--toolchain-manifest", type=Path, default=ROOT / "tools/native/toolchain-manifest.json",
    )
    options = parser.parse_args()
    try:
        root = canonical_temp_root(options.temp_root)
        work, env = make_owned_environment(root)
        print(f"Owned scratch: {work}", flush=True)
        try:
            run_control(options, work, env)
        finally:
            cleanup_owned_environment(work, root)
    except (ComparisonError, LauncherError, OracleError, OSError, KeyError) as error:
        print(f"hosted frame control: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
