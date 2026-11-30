"""Compile and exercise the source-owned scalar C export through the product CLI."""

from __future__ import annotations

import argparse
import json
import os
import re
import stat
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
EXPORT_SYMBOL = "_adamas_checked_add"


def generated_artifacts(output: Path, response: str, mode: str) -> tuple[Path, Path]:
    try:
        document = json.loads(response)
    except json.JSONDecodeError as error:
        raise ComparisonError(f"{mode} compile response is not JSON: {error}") from error
    if (
        not isinstance(document, dict)
        or document.get("schema_version") != 1
        or document.get("status") != "compiled"
    ):
        raise ComparisonError(f"{mode} compile did not report a compiled product: {document!r}")
    if document.get("executable_path") is not None:
        raise ComparisonError(f"{mode} hosted compile unexpectedly published an executable")
    if document.get("diagnostics") != []:
        raise ComparisonError(f"{mode} compiled product must have no diagnostics")

    output_path = output.resolve(strict=True)
    paths: list[Path] = []
    for key, filename in (("object_path", "scalar_export.o"), ("header_path", "scalar_export.h")):
        value = document.get(key)
        if not isinstance(value, str) or not Path(value).is_absolute():
            raise ComparisonError(f"{mode} compile response must include absolute {key}")
        artifact = Path(value)
        expected = output_path / filename
        try:
            resolved = artifact.resolve(strict=True)
        except (OSError, RuntimeError) as error:
            raise ComparisonError(f"{mode} {key} does not identify a published file: {value!r}") from error
        try:
            artifact_mode = artifact.lstat().st_mode
        except OSError as error:
            raise ComparisonError(f"{mode} {key} is not a published file: {value!r}") from error
        if artifact != expected or resolved != expected or not stat.S_ISREG(artifact_mode):
            raise ComparisonError(f"{mode} {key} must identify {expected}, found {value!r}")
        paths.append(artifact)

    children = sorted(path.name for path in output_path.iterdir())
    expected_children = ["scalar_export.h", "scalar_export.o"]
    if children != expected_children:
        raise ComparisonError(f"{mode} output directory must contain only {expected_children}; found {children}")
    return paths[0], paths[1]


def without_c_linkage(header: str) -> str:
    """Remove one generated extern-C block while keeping its C++ guard valid."""
    block = re.search(r'(?m)^[ \t]*extern\s+"C"\s*\{[ \t]*$', header)
    if block:
        closing = re.search(r"(?m)^[ \t]*\}[ \t]*$", header[block.end():])
        if not closing:
            raise ComparisonError("generated header has an unterminated extern-C block")
        close_start = block.end() + closing.start()
        close_end = block.end() + closing.end()
        return header[:block.start()] + header[block.end():close_start] + header[close_end:]

    direct = re.search(r'extern\s+"C"\s+', header)
    if direct:
        return header[:direct.start()] + header[direct.end():]
    raise ComparisonError("generated header has no extern-C declaration to falsify")


def run_control(options: argparse.Namespace, work: Path, private_env: dict[str, str]) -> None:
    adamas = options.adamas.resolve(strict=True)
    fixture = FIXTURE.resolve(strict=True)
    manifest_path = options.toolchain_manifest.resolve(strict=True)
    manifest = read_json(manifest_path, "native toolchain manifest")
    target = manifest["target"]
    clang_path = Path(manifest["tools"]["clang"]["path"])
    env = fixed_environment(os.environ | private_env, manifest, Path(private_env["CRYSTAL_CACHE_DIR"]))
    _, _, tools = validate_native_manifest(
        manifest_path, manifest, repo=ROOT, target=target, llvm_tool_dir=clang_path.parent, env=env,
    )

    def run(
        command: list[str],
        label: str,
        *,
        expected_error: str | None = None,
        timeout: int = 60,
    ) -> str:
        result = run_bounded(command, cwd=work, env=env, timeout=timeout, label=label)
        expected_code = 1 if expected_error is not None else 0
        if result.returncode != expected_code or (
            expected_error is not None and expected_error not in result.stderr
        ):
            raise ComparisonError(
                f"{label} expected exit {expected_code}, got {result.returncode}\n"
                f"stdout={result.stdout!r}\nstderr={result.stderr!r}"
            )
        if expected_error is None and result.stderr:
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

    standard_name = "conflicts with a keyword or standard declaration in C11"
    system_symbol = "is already exported by macOS libSystem"
    for name, parameters, body, reason in (
        ("abs", "value : Int32", "value", standard_name),
        ("rand", "", "4", standard_name),
        ("read", "", "4", system_symbol),
        ("write", "", "4", system_symbol),
        ("cache_create", "", "4", system_symbol),
        ("int32_t", "", "4", standard_name),
        ("assert", "", "4", "expands to a macro in C11"),
        ("delete", "", "4", "conflicts with a keyword or standard declaration in C++17"),
    ):
        source = work / f"{name}.adm"
        source.write_text(f"fun {name}({parameters}) : Int32; {body}; end\n", encoding="utf-8")
        expected = {
            "schema_version": 1,
            "status": "refused",
            "executable_path": None,
            "diagnostics": [{
                "phase": "native",
                "code": "UnsupportedSyntax",
                "message": f"scalar C export name '{name}' {reason}",
                "location": {"path": str(source), "start_byte": 4, "end_byte": 4 + len(name)},
            }],
        }
        children = set(work.iterdir())
        for mode in ("debug", "release"):
            label = f"{mode} reserved export name {name}"
            result = run_bounded(
                compile_command(source, work, work / f"{mode}-{name}", mode),
                cwd=work, env=env, timeout=120, label=label,
            )
            if result.returncode != 1 or result.stderr or json.loads(result.stdout) != expected:
                raise ComparisonError(f"{label} did not produce the expected source refusal: {result.stdout!r}")
            if set(work.iterdir()) != children:
                raise ComparisonError(f"{label} left an output or staging path")
    print("Reserved C, C++, and libSystem names were refused before publication in both modes.", flush=True)

    checker = [
        sys.executable,
        "-B",
        str(CHECKER),
        "--toolchain-manifest",
        str(manifest_path),
        "--temp-root",
        str(work),
    ]
    artifacts: list[tuple[Path, Path]] = []
    for mode in ("debug", "release"):
        output = work / mode
        if output.exists():
            raise ComparisonError(f"{mode} output directory already exists before product compilation")
        response = run(
            compile_command(fixture, ROOT, output, mode),
            f"product CLI compile in {mode}",
            timeout=120,
        )
        object_path, header_path = generated_artifacts(output, response, mode)
        result = run(
            [*checker, "--object", str(object_path), "--header", str(header_path)],
            f"check {mode} scalar C boundary",
            timeout=120,
        )
        print(f"{mode}: {result}", flush=True)
        artifacts.append((object_path, header_path))

    clang = str(tools["clang"])
    link_flags = manifest["link_arguments"]
    compile_flags = [flag for flag in link_flags if not flag.startswith("-fuse-ld=")]

    def compile_control(source_name: str, source: str, object_name: str) -> Path:
        source_path = work / source_name
        object_path = work / object_name
        source_path.write_text(source, encoding="utf-8")
        run(
            [
                clang,
                *compile_flags,
                "-std=c11",
                "-Wall",
                "-Wextra",
                "-Werror",
                "-c",
                str(source_path),
                "-o",
                str(object_path),
            ],
            f"compile {source_name}",
        )
        return object_path

    control_header = work / "control.h"
    control_header.write_text(
        "#include <stdint.h>\nint32_t adamas_checked_add(int32_t left, int32_t right);\n",
        encoding="utf-8",
    )
    inline_header = work / "inline.h"
    inline_header.write_text(
        """#include <stdint.h>
static inline int32_t adamas_checked_add(int32_t left, int32_t right) {
    int32_t result;
    if (__builtin_add_overflow(left, right, &result))
        __builtin_trap();
    return result;
}
""",
        encoding="utf-8",
    )

    inline_object = compile_control(
        "inline-implementation.c",
        "#include <stdint.h>\n"
        "int32_t adamas_checked_add(int32_t left, int32_t right) { return left + right; }\n",
        "inline-implementation.o",
    )
    data_object = compile_control(
        "export-data.c",
        "#include <stdint.h>\nint32_t adamas_checked_add = 1;\n",
        "export-data.o",
    )
    over_export_object = compile_control(
        "over-export.c",
        "#include <stdint.h>\n"
        "int32_t adamas_checked_add(int32_t left, int32_t right) { return left + right; }\n"
        "int32_t adamas_extra_export = 7;\n",
        "over-export.o",
    )
    unresolved_object = compile_control(
        "unresolved-export.c",
        "#include <stdint.h>\n"
        "extern int32_t adamas_missing_scalar_helper(int32_t value);\n"
        "int32_t adamas_checked_add(int32_t left, int32_t right) {\n"
        "    return adamas_missing_scalar_helper(left + right);\n"
        "}\n",
        "unresolved-export.o",
    )

    exported_object, generated_header = artifacts[0]
    run(
        [*checker, "--object", str(inline_object), "--header", str(inline_header)],
        "inline-header bypass negative control",
        expected_error=f"caller.o must reference {EXPORT_SYMBOL} (U)",
    )
    run(
        [*checker, "--object", str(data_object), "--header", str(control_header)],
        "data symbol negative control",
        expected_error=f"must define only {EXPORT_SYMBOL} (T)",
    )
    run(
        [*checker, "--object", str(over_export_object), "--header", str(control_header)],
        "over-export negative control",
        expected_error=f"must define only {EXPORT_SYMBOL} (T)",
    )
    run(
        [*checker, "--object", str(unresolved_object), "--header", str(control_header)],
        "unresolved-symbol negative control",
        expected_error="must have no undefined external symbols",
    )

    generated_text = generated_header.read_text(encoding="utf-8")
    no_c_linkage_header = work / "without-c-linkage.h"
    no_c_linkage_header.write_text(without_c_linkage(generated_text), encoding="utf-8")
    run(
        [*checker, "--object", str(exported_object), "--header", str(no_c_linkage_header)],
        "C++ linkage negative control",
        expected_error=f"C++ caller must have the unmangled {EXPORT_SYMBOL} (U) reference only",
        timeout=120,
    )
    print(
        "The checker rejected inline, data, over-export, unresolved-symbol, and removed-C-linkage controls.",
        flush=True,
    )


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
    except (ComparisonError, LauncherError, OSError, KeyError, json.JSONDecodeError) as error:
        print(f"hosted scalar export control: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
