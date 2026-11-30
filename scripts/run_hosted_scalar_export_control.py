"""Replay the hosted scalar C boundary before source exports are admitted."""

from __future__ import annotations

import argparse
import os
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools/candidate"))

from compare_native_slice import (
    ComparisonError,
    fixed_environment,
    read_json,
    run_bounded,
    validate_native_manifest,
)
from test import LauncherError, canonical_temp_root, cleanup_owned_environment, make_owned_environment


FIXTURE = ROOT / "spec/native/fixtures/hosted_scalar/export.adm"
CHECKER = ROOT / "scripts/check_hosted_scalar_export.py"
PROTOTYPE = "#include <stdint.h>\nint32_t adamas_checked_add(int32_t left, int32_t right);\n"


def wrap_bodies(ir: str) -> str:
    # Keep the emitted private callees and omit the product evaluator and main.
    module, evaluator, _ = ir.partition("\ndefine i1 @adamas_eval(")
    bodies = dict(re.findall(
        r"^define internal i1 @(\w+)\(i32 %arg0, i32 %arg1, ptr %result\) \{\n(.*?)^\}",
        module, re.MULTILINE | re.DOTALL,
    ))
    leaves = [name for name, body in bodies.items() if "call { i32, i1 } @llvm.sadd.with.overflow.i32(" in body]
    if not evaluator or len(bodies) != 2 or len(leaves) != 1:
        raise ComparisonError("expected two scalar bodies and one checked addition")
    bridge = next(name for name in bodies if name != leaves[0])
    if f"call i1 @{leaves[0]}(" not in bodies[bridge]:
        raise ComparisonError("expected the export body to call the checked addition")

    return module + f"""
define i32 @adamas_checked_add(i32 %left, i32 %right) {{
entry:
  %result = alloca i32, align 4
  %overflow = call i1 @{bridge}(i32 %left, i32 %right, ptr %result)
  br i1 %overflow, label %trap, label %success

trap:
  call void @llvm.trap()
  unreachable

success:
  %value = load i32, ptr %result, align 4
  ret i32 %value
}}
"""


def run_control(options: argparse.Namespace, work: Path, private_env: dict[str, str]) -> None:
    adamas = options.adamas.resolve(strict=True)
    manifest_path = options.toolchain_manifest.resolve(strict=True)
    manifest = read_json(manifest_path, "native toolchain manifest")
    target = manifest["target"]
    clang_path = Path(manifest["tools"]["clang"]["path"])
    env = fixed_environment(os.environ | private_env, manifest, Path(private_env["CRYSTAL_CACHE_DIR"]))
    _, _, tools = validate_native_manifest(
        manifest_path, manifest, repo=ROOT, target=target, llvm_tool_dir=clang_path.parent, env=env,
    )

    def run(command: list[str], label: str, *, expected_error: str | None = None) -> str:
        result = run_bounded(command, cwd=work, env=env, timeout=60, label=label)
        expected_code = 1 if expected_error is not None else 0
        if result.returncode != expected_code or (
            expected_error is not None and expected_error not in result.stderr
        ):
            raise ComparisonError(f"{label} expected exit {expected_code}, got {result.returncode}\n"
                                  f"stdout={result.stdout!r}\nstderr={result.stderr!r}")
        return result.stdout.strip()

    authored = FIXTURE.read_text(encoding="utf-8")
    declaration = "\nfun adamas_checked_add("
    if authored.count(declaration) != 1:
        raise ComparisonError("expected one source export declaration in the refusal fixture")
    # Demand both bodies through the current executable path.
    source = work / "control.adm"
    source.write_text(authored.replace(declaration, "\ndef adamas_checked_add(")
                      + "\nadamas_checked_add(19, 23)\n", encoding="utf-8")
    header = work / "declaration.h"
    header.write_text(PROTOTYPE, encoding="utf-8")
    checker = [sys.executable, "-B", str(CHECKER), "--toolchain-manifest", str(manifest_path), "--temp-root", str(work)]

    for mode, passes in (("debug", "verify"), ("release", "default<O2>,verify")):
        output = work / mode
        run([str(adamas), "--project-root", str(work), "--source", str(source), "--experimental-adamas",
             "--output-dir", str(output), "--toolchain-manifest", str(manifest_path), "--target", target,
             "--mode", mode], f"Adamas bodies in {mode}")
        wrapper = work / f"wrapper-{mode}.ll"
        wrapper.write_text(wrap_bodies((output / "module.ll").read_text(encoding="utf-8")), encoding="utf-8")
        bitcode = work / f"wrapper-{mode}.bc"
        optimized = work / f"wrapper-{mode}.opt.bc"
        obj = work / f"wrapper-{mode}.o"
        run([str(tools["llvm_as"]), str(wrapper), "-o", str(bitcode)], f"assemble {mode} wrapper")
        run([str(tools["opt"]), f"-passes={passes}", str(bitcode), "-o", str(optimized)], f"verify {mode} wrapper")
        run([str(tools["llc"]), f"-mtriple={target}", "-filetype=obj", str(optimized), "-o", str(obj)],
            f"emit {mode} wrapper object")
        result = run([*checker, "--object", str(obj), "--header", str(header)], f"check {mode} C boundary")
        print(f"{mode}: {result}", flush=True)

    data_source = work / "export-data.c"
    data_source.write_text("int adamas_checked_add = 1;\n", encoding="utf-8")
    compile_flags = [flag for flag in manifest["link_arguments"] if not flag.startswith("-fuse-ld=")]
    run([str(tools["clang"]), *compile_flags, "-c", str(data_source), "-o", "export-data.o"], "non-code object")
    inline_header = work / "inline.h"
    inline_header.write_text("""#include <stdint.h>
static inline int32_t adamas_checked_add(int32_t left, int32_t right) {
    int32_t result;
    if (__builtin_add_overflow(left, right, &result))
        __builtin_trap();
    return result;
}
""", encoding="utf-8")
    data_object = str(work / "export-data.o")
    run([*checker, "--object", data_object, "--header", str(inline_header)], "inline header bypass",
        expected_error="caller.o must reference _adamas_checked_add (U)")
    run([*checker, "--object", data_object, "--header", str(header)], "data symbol bypass",
        expected_error="export-data.o must define external code symbol _adamas_checked_add (T)")
    print("The checker rejected the inline header and the data symbol.", flush=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--adamas", type=Path, required=True, help="built Adamas product CLI")
    parser.add_argument("--toolchain-manifest", type=Path, default=ROOT / "tools/native/toolchain-manifest.json")
    parser.add_argument("--temp-root", help="parent for the private control build directory")
    options = parser.parse_args()
    try:
        root = canonical_temp_root(options.temp_root)
        work, env = make_owned_environment(root)
        try:
            run_control(options, work, env)
        finally:
            cleanup_owned_environment(work, root)
    except (ComparisonError, LauncherError, OSError, KeyError) as error:
        print(f"hosted scalar export control: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
