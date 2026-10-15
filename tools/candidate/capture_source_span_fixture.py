#!/usr/bin/env python3
"""Capture the complete pinned Crystal AST for nominal_index.cr once, bounded."""
from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import tempfile
import time
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
PIN_COMMIT = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
PIN_TREE = "730a7bb495489de56f9d9681e2f6fbcf86d64794"
MAX_SOURCE_BYTES = 65_536
MAX_OUTPUT_BYTES = 1_048_576
DEFAULT_SOURCE_RELATIVE = Path("src/adamas_v2/semantic/nominal_index.cr")
EMITTER_RELATIVE = Path("tools/oracle/source_span_full_ast.cr")
CAPTURE_RELATIVE = Path("tools/candidate/capture_source_span_fixture.py")
RUNNER_RELATIVE = Path("tools/candidate/compare_native_slice.py")
ORACLE_MANIFEST_RELATIVE = Path("tools/oracle/oracle-manifest.json")
TOOLCHAIN_MANIFEST_RELATIVE = Path("tools/native/toolchain-manifest.json")
DEFAULT_FIXTURE_RELATIVE = Path("spec/frontend/fixtures/parser_source_span_full_file/nominal_index.json")
RUN_ROOT = Path(".cache/oracle/verification/multiline-call/source-span-full-file-pin")
ROOT_KIND_CHOICES = (
    "Crystal::Expressions",
    "Crystal::ClassDef",
    "Crystal::ModuleDef",
    "Crystal::VisibilityModifier",
)


class CaptureError(RuntimeError):
    pass


def sha256_bytes(value: bytes) -> str:
    return hashlib.sha256(value).hexdigest()


def exclusive_write(path: Path, value: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(descriptor, "wb") as stream:
            stream.write(value)
            stream.flush()
            os.fsync(stream.fileno())
    except BaseException:
        try:
            path.unlink()
        except OSError:
            pass
        raise


def hash_file(path: Path) -> dict[str, Any]:
    resolved = path.resolve(strict=True)
    if not path.is_file() or path.is_symlink():
        raise CaptureError(f"capture input is not a regular non-symlink file: {path}")
    content = path.read_bytes()
    try:
        label = str(path.relative_to(ROOT))
    except ValueError:
        label = str(path)
    return {"path": label, "resolved": str(resolved), "bytes": len(content), "sha256": sha256_bytes(content)}


def load_runner(path: Path) -> Any:
    spec = importlib.util.spec_from_file_location("source_span_capture_bounded_runner", path)
    if spec is None or spec.loader is None:
        raise CaptureError("could not load compare_native_slice bounded runner")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def stable_inputs(paths: list[Path]) -> list[dict[str, Any]]:
    return [hash_file(path) for path in paths]


def input_paths(source: Path, emitter: Path, capture: Path, runner: Path, oracle_manifest: Path, oracle_build: Path, toolchain_manifest: Path, crystal: Path, sdk_settings: Path) -> list[Path]:
    pin_source_root = ROOT / ".cache/oracle" / f"crystal-{PIN_COMMIT}" / "source"
    syntax = pin_source_root / "src/compiler/crystal/syntax"
    if not syntax.is_dir():
        raise CaptureError(f"pinned syntax source tree is missing: {syntax}")
    syntax_files = [pin_source_root / "src/compiler/crystal/syntax.cr", *sorted(syntax.rglob("*.cr"))]
    return [source, emitter, capture, runner, oracle_manifest, oracle_build, toolchain_manifest, sdk_settings, crystal, *syntax_files]


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--label", required=True)
    parser.add_argument("--source", default=str(DEFAULT_SOURCE_RELATIVE))
    parser.add_argument("--fixture", default=str(DEFAULT_FIXTURE_RELATIVE))
    parser.add_argument("--root-kind", choices=ROOT_KIND_CHOICES, default="Crystal::Expressions")
    parser.add_argument(
        "--pin-child-timeout-seconds",
        type=int,
        choices=(90, 120),
        default=120,
        help="bounded Pin child timeout; the historical default remains 120 seconds",
    )
    return parser.parse_args(argv)


def pin_child_timeout_seconds(args: argparse.Namespace) -> int:
    timeout = getattr(args, "pin_child_timeout_seconds", None)
    if type(timeout) is not int or timeout not in {90, 120}:
        raise CaptureError("Pin child timeout must be exactly 90 or 120 seconds")
    return timeout


def capture_limits(args: argparse.Namespace) -> dict[str, int]:
    return {
        "timeout_seconds": pin_child_timeout_seconds(args),
        "combined_output_bytes": MAX_OUTPUT_BYTES,
        "source_bytes": MAX_SOURCE_BYTES,
    }


def bounded_relative_path(value: str, *, prefix: tuple[str, ...], suffix: str, label: str) -> Path:
    relative = Path(value)
    if relative.is_absolute() or ".." in relative.parts or relative.suffix != suffix or relative.parts[:len(prefix)] != prefix:
        raise CaptureError(f"{label} must be a relative {suffix} path under {'/'.join(prefix)}")
    return relative


def bounded_source_path(value: str) -> Path:
    """Allow production/full-file sources and exact reviewed parser fixtures."""
    relative = Path(value)
    exact_fixture_sources = {
        Path("spec/frontend/fixtures/parser_source_span_assignment_rhs_if/nested_class.cr"),
        Path("spec/frontend/fixtures/parser_source_span_assignment_rhs_if/module_single.cr"),
        Path("spec/frontend/fixtures/visibility_self_case_inline/decoded_simple_escape.cr"),
    }
    if (
        not relative.is_absolute()
        and ".." not in relative.parts
        and relative.suffix == ".cr"
        and relative in exact_fixture_sources
    ):
        return relative

    prefixes = (
        ("src", "adamas_v2"),
        ("spec", "frontend", "fixtures", "parser_source_span_full_file"),
    )
    for prefix in prefixes:
        try:
            return bounded_relative_path(value, prefix=prefix, suffix=".cr", label="source")
        except CaptureError:
            pass
    allowed = " or ".join("/".join(prefix) for prefix in prefixes)
    raise CaptureError(
        f"source must be a relative .cr path under {allowed} or one of the exact reviewed parser fixtures"
    )


def count_and_validate_ast(ast: Any) -> int:
    stack = [ast]
    seen: set[int] = set()
    while stack:
        node = stack.pop()
        if not isinstance(node, dict) or not isinstance(node.get("id"), int) or isinstance(node.get("id"), bool):
            raise CaptureError("Pin AST contains a malformed node identity")
        node_id = node["id"]
        if node_id < 0 or node_id in seen:
            raise CaptureError("Pin AST node identifiers are negative or duplicated")
        seen.add(node_id)
        if not isinstance(node.get("kind"), str) or not isinstance(node.get("fields"), dict):
            raise CaptureError("Pin AST node kind/fields are malformed")
        children = node.get("children")
        if not isinstance(children, list):
            raise CaptureError("Pin AST node children are malformed")
        for child in reversed(children):
            if not isinstance(child, dict) or not isinstance(child.get("edge"), str) or not isinstance(child.get("node"), dict):
                raise CaptureError("Pin AST child edge is malformed")
            stack.append(child["node"])
    if seen != set(range(len(seen))):
        raise CaptureError("Pin AST node identifiers are not dense from zero")
    return len(seen)


def validate_pin_output(pin_result: Any, source_bytes: bytes, expected_root_kind: str) -> int:
    """Validate the selected complete Pin root without wrapping or filtering it."""
    if expected_root_kind not in ROOT_KIND_CHOICES:
        raise CaptureError(f"unadmitted Pin AST root kind: {expected_root_kind!r}")
    if not isinstance(pin_result, dict):
        raise CaptureError("Pin output is not an object")
    expected = {
        "schema": 1,
        "profile": "source-span-full-file-pin-ast-v1",
        "source_sha256": sha256_bytes(source_bytes),
        "source_bytes": len(source_bytes),
        "root_kind": expected_root_kind,
    }
    mismatches = {key: (pin_result.get(key), value) for key, value in expected.items() if pin_result.get(key) != value}
    if mismatches:
        raise CaptureError(f"Pin output identity/count mismatch (observed, expected): {mismatches}")
    pin = pin_result.get("pin")
    if not isinstance(pin, dict) or pin.get("commit") != PIN_COMMIT or pin.get("tree") != PIN_TREE or pin.get("parse_mode") != "Normal" or pin.get("eof_checked") is not True:
        raise CaptureError("Pin output does not prove the expected Normal/EOF parser lineage")
    ast = pin_result.get("ast")
    if not isinstance(ast, dict) or ast.get("kind") != expected_root_kind:
        raise CaptureError(f"Pin output AST kind does not match selected root kind {expected_root_kind}")
    observed_node_count = count_and_validate_ast(ast)
    if pin_result.get("node_count") != observed_node_count:
        raise CaptureError("Pin AST node count does not match traversed complete tree")
    return observed_node_count


def main() -> int:
    args = parse_args()
    if not re.fullmatch(r"source-span-full-file-pin-[0-9]{8}-[0-9]{2}", args.label):
        raise CaptureError("label must be source-span-full-file-pin-YYYYMMDD-NN")
    limits = capture_limits(args)
    pin_timeout = limits["timeout_seconds"]

    source_relative = bounded_source_path(args.source)
    fixture_relative = bounded_relative_path(args.fixture, prefix=("spec", "frontend", "fixtures", "parser_source_span_full_file"), suffix=".json", label="fixture")
    source = ROOT / source_relative
    emitter = ROOT / EMITTER_RELATIVE
    capture_path = ROOT / CAPTURE_RELATIVE
    runner_path = ROOT / RUNNER_RELATIVE
    oracle_manifest_path = ROOT / ORACLE_MANIFEST_RELATIVE
    toolchain_manifest_path = ROOT / TOOLCHAIN_MANIFEST_RELATIVE
    oracle_root = ROOT / ".cache/oracle" / f"crystal-{PIN_COMMIT}"
    source_root = oracle_root / "source"
    oracle_build_path = oracle_root / "oracle-build.json"
    fixture_path = ROOT / fixture_relative
    run_dir = ROOT / RUN_ROOT / "runs" / args.label
    if run_dir.exists():
        raise CaptureError(f"no-clobber refusal: run label already exists: {run_dir}")
    if fixture_path.exists():
        raise CaptureError(f"no-clobber refusal: fixture already exists: {fixture_path}")

    oracle_manifest = json.loads(oracle_manifest_path.read_text())
    oracle = oracle_manifest.get("oracle", {})
    if oracle.get("commit") != PIN_COMMIT or oracle.get("tree") != PIN_TREE or oracle.get("version") != "1.21.1":
        raise CaptureError("oracle manifest commit does not match pinned Crystal")
    toolchain_manifest = json.loads(toolchain_manifest_path.read_text())
    if toolchain_manifest.get("oracle_manifest", {}).get("sha256") != sha256_bytes(oracle_manifest_path.read_bytes()):
        raise CaptureError("toolchain manifest does not bind the current oracle manifest")
    if toolchain_manifest.get("oracle_manifest", {}).get("path") != str(ORACLE_MANIFEST_RELATIVE):
        raise CaptureError("toolchain manifest names a different oracle manifest")

    oracle_build = json.loads(oracle_build_path.read_text())
    if oracle_build.get("schema") != 1 or oracle_build.get("pin") != PIN_COMMIT or oracle_build.get("tree") != PIN_TREE:
        raise CaptureError("oracle build record does not match pinned Crystal commit/tree")
    if oracle_build.get("manifest_sha256") != sha256_bytes(oracle_manifest_path.read_bytes()):
        raise CaptureError("oracle build record does not bind the current oracle manifest")
    if oracle_build.get("commit_api", {}).get("sha") != PIN_COMMIT or oracle_build.get("commit_api", {}).get("tree") != PIN_TREE:
        raise CaptureError("oracle build commit identity differs from pinned Crystal")
    build_compiler = oracle_build.get("compiler", {})
    compiler_relative = Path(build_compiler.get("path", ""))
    if compiler_relative.is_absolute() or ".." in compiler_relative.parts or not compiler_relative.parts:
        raise CaptureError("oracle build compiler path is invalid")
    crystal = source_root / compiler_relative
    sdk = toolchain_manifest.get("sdk")
    if not isinstance(sdk, dict):
        raise CaptureError("toolchain manifest lacks SDK identity")
    sdk_path = sdk.get("path")
    developer_dir = sdk.get("developer_dir")
    settings_value = sdk.get("settings_path")
    settings_sha256 = sdk.get("settings_sha256")
    if not all(isinstance(value, str) and value for value in (sdk_path, developer_dir, settings_value, settings_sha256)):
        raise CaptureError("toolchain SDK identity is incomplete")
    sdk_root = Path(sdk_path).resolve(strict=True)
    sdk_developer_dir = Path(developer_dir).resolve(strict=True)
    sdk_settings_declared = Path(settings_value)
    if sdk_settings_declared.is_symlink():
        raise CaptureError("toolchain SDK settings path is a symlink")
    sdk_settings = sdk_settings_declared.resolve(strict=True)
    if not sdk_root.is_dir() or not sdk_developer_dir.is_dir() or not sdk_settings.is_file():
        raise CaptureError("toolchain SDK paths are not regular expected filesystem objects")
    if sha256_bytes(sdk_settings.read_bytes()) != settings_sha256:
        raise CaptureError("toolchain SDK settings hash differs from its manifest")

    runner = load_runner(runner_path)
    if runner.PIN != PIN_COMMIT or runner.TREE != PIN_TREE:
        raise CaptureError("bounded runner pin constants differ from the capture pin")
    compiler_before = hash_file(crystal)
    if build_compiler.get("sha256") != compiler_before["sha256"]:
        raise CaptureError("pinned Crystal compiler hash differs from oracle build record")

    inputs = input_paths(source, emitter, capture_path, runner_path, oracle_manifest_path, oracle_build_path, toolchain_manifest_path, crystal, sdk_settings)
    before = stable_inputs(inputs)
    source_bytes = source.read_bytes()
    if len(source_bytes) > MAX_SOURCE_BYTES:
        raise CaptureError("source exceeds the source-span full-file 65536-byte limit")
    try:
        source_text = source_bytes.decode("utf-8", errors="strict")
    except UnicodeDecodeError as exc:
        raise CaptureError("source is not valid UTF-8") from exc

    run_dir.mkdir(parents=True, exist_ok=False)
    prechild = {
        "schema": 1,
        "profile": "source-span-full-file-pin-ast-v1",
        "label": args.label,
        "root_kind": args.root_kind,
        "source": {"path": str(source_relative), "bytes": len(source_bytes), "sha256": sha256_bytes(source_bytes)},
        "fixture": str(fixture_relative),
        "capture_script": hash_file(capture_path),
        "emitter": hash_file(emitter),
        "oracle_build": hash_file(oracle_build_path),
        "compiler": compiler_before,
        "sdk_settings": hash_file(sdk_settings),
        "pin": {"commit": PIN_COMMIT, "tree": PIN_TREE, "version": "1.21.1"},
        "inputs_before": before,
        "argv": [str(crystal), "run", str(emitter), "--", str(source)],
        "limits": limits,
        "private_env_keys": ["PATH", "HOME", "LANG", "LC_ALL", "CRYSTAL_PATH", "CRYSTAL_CACHE_DIR", "TMPDIR", "SDKROOT", "DEVELOPER_DIR"],
    }
    exclusive_write(run_dir / "prechild.json", (json.dumps(prechild, sort_keys=True, indent=2) + "\n").encode("utf-8"))

    started = time.monotonic()
    raw_stdout = b""
    raw_stderr = b""
    returncode: int | None = None
    failure: str | None = None
    try:
        with tempfile.TemporaryDirectory(prefix="source-span-full-file-pin-", dir="/private/tmp") as temporary:
            private_root = Path(temporary)
            cache = private_root / "cache"
            private_tmp = private_root / "tmp"
            cache.mkdir()
            private_tmp.mkdir()
            env = {
                "PATH": "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin",
                "HOME": str(private_root),
                "LANG": "C.UTF-8",
                "LC_ALL": "C.UTF-8",
                "CRYSTAL_PATH": f"{ROOT / 'src'}:{source_root / 'lib'}:{source_root / 'src'}",
                "CRYSTAL_CACHE_DIR": str(cache),
                "TMPDIR": str(private_tmp),
                "SDKROOT": str(sdk_root),
                "DEVELOPER_DIR": str(sdk_developer_dir),
            }
            command = [str(crystal), "run", str(emitter), "--", str(source)]
            result = runner.run_bounded(command, cwd=ROOT, env=env, timeout=pin_timeout, label=args.label)
            returncode = result.returncode
            if not result.stdout.isascii() or not result.stderr.isascii():
                raise CaptureError("bounded Pin output is non-ASCII; strict raw-byte preservation refused")
            raw_stdout = result.stdout.encode("ascii")
            raw_stderr = result.stderr.encode("ascii")
            if len(raw_stdout) + len(raw_stderr) > MAX_OUTPUT_BYTES:
                raise CaptureError("bounded Pin raw streams exceed combined output cap")
            if returncode != 0:
                raise CaptureError(f"pinned Crystal exited {returncode}")
            pin_result = json.loads(raw_stdout.decode("ascii"))
            observed_node_count = validate_pin_output(pin_result, source_bytes, args.root_kind)
    except Exception as exc:
        failure = f"{type(exc).__name__}: {exc}"

    elapsed = time.monotonic() - started
    after = stable_inputs(inputs)
    stable = before == after
    record: dict[str, Any] = {
        "schema": 1,
        "profile": "source-span-full-file-pin-ast-v1",
        "label": args.label,
        "root_kind": args.root_kind,
        "terminal_status": "PASS" if failure is None and stable else "FAIL_CLOSED",
        "exit_code": returncode,
        "elapsed_seconds": round(elapsed, 6),
        "raw_streams_complete": failure is None and returncode == 0 and bool(raw_stdout),
        "stdout_bytes": len(raw_stdout),
        "stdout_sha256": sha256_bytes(raw_stdout),
        "stderr_bytes": len(raw_stderr),
        "stderr_sha256": sha256_bytes(raw_stderr),
        "limits": limits,
        "inputs_after": after,
        "inputs_stable": stable,
        "failure": failure,
    }
    exclusive_write(run_dir / "stdout.raw", raw_stdout)
    exclusive_write(run_dir / "stderr.raw", raw_stderr)
    exclusive_write(run_dir / "record.json", (json.dumps(record, sort_keys=True, indent=2) + "\n").encode("utf-8"))
    if failure is not None or not stable:
        raise CaptureError(f"capture failed closed; see {run_dir / 'record.json'}: {failure or 'input drift'}")

    pin_result = json.loads(raw_stdout.decode("ascii"))
    fixture = {
        "schema": 1,
        "profile": "source-span",
        "source_sha256": sha256_bytes(source_bytes),
        "source": source_text,
        "pin": {
            "commit": PIN_COMMIT,
            "compiler_sha256": compiler_before["sha256"],
            "parse_mode": "Normal",
            "root_kind": args.root_kind,
            "node_count": pin_result["node_count"],
            "projection_sha256": sha256_bytes(emitter.read_bytes()),
            "ast": pin_result["ast"],
        },
    }
    exclusive_write(fixture_path, (json.dumps(fixture, sort_keys=True, indent=2, ensure_ascii=False) + "\n").encode("utf-8"))
    print(json.dumps({"status": record["terminal_status"], "run_dir": str(run_dir), "fixture": str(fixture_path), "root_kind": args.root_kind, "node_count": pin_result["node_count"], "record_sha256": sha256_bytes((run_dir / "record.json").read_bytes())}, sort_keys=True))
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except CaptureError as exc:
        raise SystemExit(str(exc))
