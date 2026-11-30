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
U64_FIXTURE = ROOT / "spec/native/fixtures/hosted_scalar/export_u64.adm"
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
    fixture = (U64_FIXTURE if options.profile == "uint64" else FIXTURE).resolve(strict=True)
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

    def expect_source_refusal(
        source: Path, label: str, mode: str, code: str, message: str, start: int, end: int,
    ) -> None:
        expected = {
            "schema_version": 1,
            "status": "refused",
            "executable_path": None,
            "diagnostics": [{
                "phase": "native",
                "code": code,
                "message": message,
                "location": {"path": str(source), "start_byte": start, "end_byte": end},
            }],
        }
        children = set(work.iterdir())
        result = run_bounded(
            compile_command(source, work, work / label, mode),
            cwd=work, env=env, timeout=120, label=label,
        )
        if result.returncode != 1 or result.stderr or json.loads(result.stdout) != expected:
            raise ComparisonError(f"{label} did not produce the expected source refusal: {result.stdout!r}")
        if set(work.iterdir()) != children:
            raise ComparisonError(f"{label} left an output or staging path")

    checker = [
        sys.executable,
        "-B",
        str(CHECKER),
        "--toolchain-manifest",
        str(manifest_path),
        "--temp-root",
        str(work),
    ]

    def check_export(
        source: Path, project: Path, label: str, mode: str, abi: str = "signed32",
    ) -> tuple[Path, Path]:
        output = work / label
        if output.exists():
            raise ComparisonError(f"{label} output directory already exists before product compilation")
        response = run(
            compile_command(source, project, output, mode),
            f"product CLI compile {label}",
            timeout=120,
        )
        object_path, header_path = generated_artifacts(output, response, label)
        checker_args = [*checker]
        if abi != "signed32":
            checker_args.extend(("--abi", abi))
        result = run(
            [*checker_args, "--object", str(object_path), "--header", str(header_path)],
            f"check {label} scalar C boundary",
            timeout=120,
        )
        print(f"{label}: {result}", flush=True)
        return object_path, header_path

    if options.profile == "uint64":
        for mode in ("debug", "release"):
            label = f"{mode}-uint64"
            check_export(fixture, ROOT, label, mode, "uint64")
        return

    standard_name = "conflicts with a keyword or standard declaration in C11"
    gnu_name = "conflicts with a keyword or standard declaration in GNU C17"
    c23_name = "conflicts with a keyword or standard declaration in C23"
    cpp20_name = "conflicts with a keyword or standard declaration in C++20"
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
        ("typeof", "", "4", gnu_name),
        ("typeof_unqual", "", "4", c23_name),
        ("requires", "", "4", cpp20_name),
        ("char8_t", "", "4", cpp20_name),
        ("concept", "", "4", cpp20_name),
        ("co_await", "", "4", cpp20_name),
    ):
        source = work / f"{name}.adm"
        source.write_text(f"fun {name}({parameters}) : Int32; {body}; end\n", encoding="utf-8")
        for mode in ("debug", "release"):
            expect_source_refusal(
                source, f"{mode}-reserved-{name}", mode, "UnsupportedSyntax",
                f"scalar C export name '{name}' {reason}", 4, 4 + len(name),
            )
    print("Reserved C, C++, and libSystem names were refused before publication in both modes.", flush=True)

    exported_object, generated_header = check_export(fixture, ROOT, "debug", "debug")
    check_export(fixture, ROOT, "release", "release")

    # The C caller expects INT32_MAX + 0 to return INT32_MAX and INT32_MAX + 1
    # to trap. For those inputs only the conditional helper can overflow.
    for operator, condition, on_true, on_false, label in (
        ("and", "right != 0", "0", "left", "conjunction"),
        ("||", "right == 0", "left", "0", "disjunction"),
    ):
        source = work / f"{label}.adm"
        source.write_text(
            f"""def checked_increment(value : Int32) : Bool
  value + 1 > 0
end

fun adamas_checked_add(left : Int32, right : Int32) : Int32
  if left == 2147483647
    if {condition} {operator} checked_increment(left)
      {on_true}
    else
      {on_false}
    end
  else
    left + right
  end
end
""",
            encoding="utf-8",
        )
        for mode in ("debug", "release"):
            check_export(source, work, f"{mode}-{label}", mode)

    invalid_boolean = work / "invalid-boolean.adm"
    invalid_source = (
        "fun adamas_checked_add(left : Int32, right : Int32) : Int32\n"
        "  if true or 1\n    0\n  else\n    1\n  end\nend\n"
    )
    invalid_boolean.write_text(invalid_source, encoding="utf-8")
    bad_operand = invalid_source.index("or 1") + len("or ")
    for mode in ("debug", "release"):
        expect_source_refusal(
            invalid_boolean, f"{mode}-invalid-boolean", mode, "InvalidType",
            "logical operators require Bool operands", bad_operand, bad_operand + 1,
        )
    print("A skipped non-Bool operand was refused before C artifact publication in both modes.", flush=True)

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
    parser.add_argument(
        "--profile", choices=("signed32", "uint64"), default="signed32",
        help="export ABI lane to run (default: signed32)",
    )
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
