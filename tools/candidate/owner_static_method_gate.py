#!/usr/bin/env python3
"""Bounded native verification gate for the owner-static-method slice.

This wrapper keeps the pinned toolchain environment, exact argv, live input
snapshots, and child stdout/stderr bytes in one no-clobber run directory. It
delegates process-group termination to compare_native_slice.stop_process_group
but captures bytes itself because that module's public runner decodes output.
"""

from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import platform
import re
import selectors
import signal
import subprocess
import sys
import time
from typing import Any

_NATIVE_HELPER_PATH = Path(__file__).resolve().with_name("compare_native_slice.py")
_NATIVE_HELPER_SPEC = importlib.util.spec_from_file_location(
    "owner_static_compare_native_slice", _NATIVE_HELPER_PATH
)
if _NATIVE_HELPER_SPEC is None or _NATIVE_HELPER_SPEC.loader is None:
    raise RuntimeError(f"cannot load bounded native helper: {_NATIVE_HELPER_PATH}")
native = importlib.util.module_from_spec(_NATIVE_HELPER_SPEC)
sys.modules[_NATIVE_HELPER_SPEC.name] = native
_NATIVE_HELPER_SPEC.loader.exec_module(native)

_CHARACTER_OPERATIONS_PATH = Path(__file__).resolve().with_name("character_literal_gate_operations.py")
_CHARACTER_OPERATIONS_SPEC = importlib.util.spec_from_file_location(
    "owner_static_character_literal_gate_operations", _CHARACTER_OPERATIONS_PATH
)
if _CHARACTER_OPERATIONS_SPEC is None or _CHARACTER_OPERATIONS_SPEC.loader is None:
    raise RuntimeError(f"cannot load fixed character operations: {_CHARACTER_OPERATIONS_PATH}")
character_operations = importlib.util.module_from_spec(_CHARACTER_OPERATIONS_SPEC)
sys.modules[_CHARACTER_OPERATIONS_SPEC.name] = character_operations
_CHARACTER_OPERATIONS_SPEC.loader.exec_module(character_operations)
current_v4_operations = character_operations.current_v4_operations


PIN = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
TREE = "730a7bb495489de56f9d9681e2f6fbcf86d64794"
TARGET = "aarch64-apple-darwin25.6.0"
REPO = Path(__file__).resolve().parents[2]
PIN_ROOT = REPO / ".cache" / "oracle" / f"crystal-{PIN}" / "source"
CRYSTAL = PIN_ROOT / ".build" / "crystal"
NATIVE_MANIFEST = REPO / "tools/native/toolchain-manifest.json"
ORACLE_MANIFEST = REPO / "tools/oracle/oracle-manifest.json"
RUN_ROOT = REPO / ".cache/oracle/verification/owner-static-method/test-gate/runs"
RG_BINARY = Path("/opt/homebrew/bin/rg")

MAX_CHILD_SECONDS = 115
MAX_WHOLE_SECONDS = 120
POST_RESERVE_SECONDS = 5
MAX_RAW_BYTES = 1024 * 1024
CURRENT_V4_MODES = tuple(current_v4_operations.MODES)
PRIVATE_ENV_KEYS = {
    "PATH", "HOME", "TMPDIR", "TMP", "TEMP", "CRYSTAL_CACHE_DIR",
    "CRYSTAL_PATH", "LC_ALL", "SDKROOT", "DEVELOPER_DIR", "LLVM_CONFIG",
}

SPEC_MODES: dict[str, tuple[str, ...]] = {
    "project-hir": ("spec/semantic/project_hir/project_hir_call_binding_spec.cr",),
    "typed-local": (
        "spec/frontend/typed_local_declaration_spec.cr",
        "spec/frontend/typed_local_declaration_owner_guard_spec.cr",
        "spec/frontend/typed_local_candidate_wire_spec.cr",
        "spec/native/typed_local_declaration_lowering_guard_spec.cr",
        "spec/semantic/project_hir/project_hir_call_binding_spec.cr",
        "spec/frontend/generic_receiver_method_type_owner_guard_spec.cr",
        "spec/frontend/generic_annotation_owner_guard_spec.cr",
        "spec/frontend/generic_type_syntax_spec.cr",
        "spec/frontend/generic_type_guard_spec.cr",
        "spec/frontend/union_type_guard_spec.cr",
        "spec/frontend/generic_ivar_parameter_guard_spec.cr",
        "spec/frontend/is_a_predicate_shape_spec.cr",
        "spec/frontend/call_block_body_brace_owner_spec.cr",
    ),
    "character-literal-parser-red": ("spec/frontend/character_literal_spec.cr",),
    "proc-literal-parser-red": ("spec/frontend/proc_literal_runtime_red_spec.cr",),
    "proc-literal": (
        "spec/frontend/proc_literal_spec.cr",
        "spec/frontend/proc_literal_owner_guard_spec.cr",
        "spec/frontend/proc_literal_candidate_wire_spec.cr",
        "spec/native/proc_literal_native_refusal_spec.cr",
    ),
    "direct-self-case-red": ("spec/frontend/direct_self_case_spec.cr",),
    "direct-self-case": (
        "spec/frontend/direct_self_case_spec.cr",
        "spec/frontend/receiver_parenthesized_call_block_spec.cr",
        "spec/frontend/direct_self_case_owner_guard_spec.cr",
        "spec/frontend/case_when_spec.cr",
        "spec/frontend/case_when_control_spec.cr",
        "spec/frontend/case_when_control_ownership_spec.cr",
        "spec/frontend/is_a_predicate_spec.cr",
        "spec/frontend/is_a_predicate_shape_spec.cr",
        "spec/frontend/generic_receiver_method_type_owner_guard_spec.cr",
        "spec/frontend/visibility_receiver_method_spec.cr",
        "spec/frontend/visibility_receiver_method_guard_spec.cr",
    ),
    "method-keyword-separator-red": ("spec/frontend/method_keyword_separator_spec.cr",),
    "method-keyword-separator": (
        "spec/frontend/method_keyword_separator_spec.cr",
        "spec/frontend/method_keyword_separator_guard_spec.cr",
        "spec/native/method_keyword_separator_refusal_spec.cr",
        "spec/frontend/method_header_spec.cr",
        "spec/frontend/typed_parameter_defaults_spec.cr",
        "spec/frontend/multiline_typed_parameter_spec.cr",
        "spec/frontend/visibility_receiver_method_spec.cr",
    ),
    "character-literal": (
        "spec/frontend/character_literal_spec.cr",
        "spec/frontend/character_literal_core_spec.cr",
        "spec/frontend/character_literal_owner_spec.cr",
        "spec/frontend/lexer_spec.cr",
        "spec/frontend/source_span_parser_spec.cr",
        "spec/frontend/nil_predicate_spec.cr",
        "spec/frontend/nilable_cast_spec.cr",
        "spec/frontend/index_write_spec.cr",
        "spec/frontend/property_nominal_member_spec.cr",
        "spec/frontend/property_nominal_member_guard_spec.cr",
        "spec/frontend/property_nominal_member_binding_spec.cr",
        "spec/frontend/typed_local_declaration_spec.cr",
        "spec/frontend/typed_local_declaration_owner_guard_spec.cr",
        "spec/frontend/unary_not_spec.cr",
        "spec/frontend/ternary_expression_spec.cr",
        "spec/frontend/ternary_expression_shape_spec.cr",
        "spec/frontend/case_when_spec.cr",
        "spec/frontend/case_when_control_spec.cr",
        "spec/frontend/case_when_control_ownership_spec.cr",
        "spec/frontend/call_block_body_brace_owner_spec.cr",
        "spec/frontend/receiver_shorthand_block_spec.cr",
        "spec/frontend/receiver_shorthand_block_ownership_spec.cr",
        "spec/frontend/is_a_predicate_spec.cr",
        "spec/frontend/is_a_predicate_shape_spec.cr",
        "spec/native/character_literal_native_refusal_spec.cr",
        "spec/frontend/typed_parameter_defaults_spec.cr",
        "spec/frontend/source_span_lexer_spec.cr",
        "spec/frontend/nominal_constant_member_spec.cr",
        "spec/frontend/nominal_constant_member_guard_spec.cr",
    ),
    "project-native-compat": (
        "spec/frontend/compile_session_spec.cr",
        "spec/semantic/project_nominal_index_spec.cr",
    ),
    "project-native-b1": ("spec/native/project_native_compiler_spec.cr",),
    "project-native-b2": ("spec/native/project_native_compiler_spec.cr",),
    "project-native-b3": ("spec/native/project_native_compiler_spec.cr",),
    "project-native-cross-unit-static-red": (
        "spec/native/project_nominal_static_method_cross_unit_spec.cr",
    ),
    "project-native-cross-unit-static": (
        "spec/native/project_nominal_static_method_cross_unit_spec.cr",
        "spec/native/project_nominal_static_method_inventory_spec.cr",
        "spec/native/project_native_compiler_spec.cr",
        "spec/native/nominal_static_method_index_spec.cr",
    ),
    "foundation": (
        "spec/native/scalar_call_target_spec.cr",
        "spec/semantic/owner_context_certificate_spec.cr",
        "spec/native/nominal_static_method_index_spec.cr",
    ),
    "owner": ("spec/native/owner_static_method_spec.cr",),
    "owner-function": (
        "spec/native/owner_static_method_spec.cr",
        "spec/native/function_slice_spec.cr",
    ),
    "plan": (
        "spec/native/owner_static_method_spec.cr",
        "spec/native/function_slice_spec.cr",
        "spec/native/scalar_emission_plan_spec.cr",
    ),
    "empty-hash": (
        "spec/frontend/empty_typed_hash_spec.cr",
        "spec/frontend/empty_typed_hash_shape_spec.cr",
        "spec/native/empty_typed_hash_guard_spec.cr",
    ),
    "empty-array": (
        "spec/frontend/empty_typed_array_spec.cr",
        "spec/frontend/empty_typed_array_shape_spec.cr",
        "spec/native/empty_typed_array_guard_spec.cr",
        "spec/frontend/nominal_if_assignment_spec.cr",
        "spec/frontend/case_when_spec.cr",
    ),
    "is-a": (
        "spec/frontend/is_a_predicate_spec.cr",
        "spec/frontend/is_a_predicate_shape_spec.cr",
        "spec/frontend/keyword_member_receiver_spec.cr",
        "spec/native/is_a_predicate_guard_spec.cr",
    ),
    "ternary": (
        "spec/frontend/ternary_expression_spec.cr",
        "spec/frontend/lex_scan_cursor_spec.cr",
        "spec/frontend/ternary_expression_shape_spec.cr",
        "spec/frontend/keyword_member_receiver_spec.cr",
        "spec/frontend/nil_predicate_spec.cr",
        "spec/frontend/source_span_parser_spec.cr",
        "spec/native/ternary_guard_spec.cr",
    ),
}


class GateError(RuntimeError):
    pass


ACTIVE: dict[str, Any] = {}
ROSTER_OBSERVATIONS: list[dict[str, Any]] = []


def _whole_timeout(_signum: int, _frame: object) -> None:
    ACTIVE["whole_timeout"] = True
    process = ACTIVE.get("process")
    if process is not None:
        native.stop_process_group(process)


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def strict_json(path: Path) -> dict[str, Any]:
    def pairs(items: list[tuple[str, Any]]) -> dict[str, Any]:
        result: dict[str, Any] = {}
        for key, value in items:
            if key in result:
                raise GateError(f"duplicate JSON key in {path}: {key}")
            result[key] = value
        return result

    def bad_constant(value: str) -> None:
        raise GateError(f"non-finite JSON value in {path}: {value}")

    try:
        value = json.loads(
            path.read_text(encoding="utf-8"),
            object_pairs_hook=pairs,
            parse_constant=bad_constant,
        )
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        raise GateError(f"cannot read JSON {path}: {exc}") from exc
    if not isinstance(value, dict):
        raise GateError(f"JSON root must be an object: {path}")
    return value


def git_head() -> str:
    result = subprocess.run(
        ["/usr/bin/git", "rev-parse", "HEAD"], cwd=REPO,
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        timeout=5, check=False,
    )
    if result.returncode != 0:
        raise GateError(f"cannot read git HEAD: {result.stderr[:256]!r}")
    return result.stdout.decode("ascii").strip()


def public_spec_roster() -> tuple[str, ...]:
    if not RG_BINARY.is_file() or not os.access(RG_BINARY, os.X_OK):
        raise GateError(f"bounded roster enumerator is unavailable: {RG_BINARY}")
    argv = [str(RG_BINARY), "--files", "spec", "-g", "*_spec.cr"]
    result = run_raw(
        argv,
        {"PATH": "/opt/homebrew/bin:/usr/bin:/bin", "LC_ALL": "C"},
        deadline=time.monotonic() + 10.0,
        budget=MAX_RAW_BYTES,
        run_dir=RUN_ROOT,
    )
    stdout = result["stdout"]
    stderr = result["stderr"]
    ROSTER_OBSERVATIONS.append({
        "argv": argv,
        "exit_code": result.get("exit_code"),
        "timed_out": result.get("timed_out"),
        "whole_timeout": result.get("whole_timeout"),
        "output_limit_exceeded": result.get("output_limit_exceeded"),
        "stdout_bytes": len(stdout),
        "stdout_sha256": sha256_bytes(stdout),
        "stderr_bytes": len(stderr),
        "stderr_sha256": sha256_bytes(stderr),
    })
    if (
        result.get("exit_code") != 0
        or result.get("timed_out")
        or result.get("whole_timeout")
        or result.get("output_limit_exceeded")
        or stderr
    ):
        raise GateError("bounded public spec roster enumeration failed")
    try:
        names = stdout.decode("utf-8", errors="strict").splitlines()
    except UnicodeDecodeError as exc:
        raise GateError(f"public spec roster is not UTF-8: {exc}") from exc
    if any(
        not name.startswith("spec/")
        or not name.endswith("_spec.cr")
        or Path(name).is_absolute()
        or ".." in Path(name).parts
        or any(part.startswith(".") for part in Path(name).parts)
        for name in names
    ):
        raise GateError("bounded roster enumerator returned an out-of-scope path")
    if len(set(names)) != len(names):
        raise GateError("bounded roster enumerator returned duplicate paths")
    roster = tuple(sorted(names))
    if not roster:
        raise GateError("the public spec roster is empty")
    return roster


def selected_inputs(mode: str, format_paths: list[str]) -> tuple[tuple[str, ...], tuple[Path, ...]]:
    if mode == "format":
        if not format_paths:
            raise GateError("format mode requires one or more explicit --path arguments")
        resolved: set[Path] = set()
        for raw in format_paths:
            candidate = Path(raw)
            path = candidate.resolve() if candidate.is_absolute() else (REPO / candidate).resolve()
            if not path.is_relative_to(REPO) or path.suffix != ".cr" or not path.is_file():
                raise GateError(f"format path must be an existing repository .cr file: {raw}")
            resolved.add(path)
        ordered = tuple(sorted(resolved, key=str))
        return tuple(path.relative_to(REPO).as_posix() for path in ordered), ordered

    if format_paths:
        raise GateError("--path is valid only in format mode")
    if mode == "full":
        roster = public_spec_roster()
        return roster, tuple(REPO / item for item in roster)
    if mode in character_operations.OPERATIONS:
        try:
            selected = character_operations.selected_paths(mode)
        except ValueError as exc:
            raise GateError(str(exc)) from exc
        missing = [item for item in selected if not (REPO / item).is_file()]
        if missing:
            raise GateError("required operation input is missing: " + ", ".join(missing))
        return selected, tuple(REPO / item for item in selected)
    if mode not in SPEC_MODES:
        raise GateError(f"unknown mode: {mode}")
    selected = SPEC_MODES[mode]
    missing = [item for item in selected if not (REPO / item).is_file()]
    if missing:
        raise GateError("required spec path is missing: " + ", ".join(missing))
    return selected, tuple(REPO / item for item in selected)


def verify_absolute_file(path_value: object, label: str, expected_hash: object | None = None) -> Path:
    if not isinstance(path_value, str):
        raise GateError(f"{label} path must be a string")
    path = Path(path_value)
    if not path.is_absolute() or not path.is_file():
        raise GateError(f"{label} must be an existing absolute file: {path}")
    if expected_hash is not None and sha256_file(path) != expected_hash:
        raise GateError(f"{label} hash differs from its manifest")
    return path.resolve()


def verify_manifested_llvm_config(oracle_manifest: dict[str, Any]) -> Path:
    toolchain = oracle_manifest.get("toolchain")
    if not isinstance(toolchain, dict):
        raise GateError("oracle manifest lacks its toolchain record")
    expected_hash = toolchain.get("llvm_config_sha256")
    if not isinstance(expected_hash, str) or re.fullmatch(r"[0-9a-f]{64}", expected_hash) is None:
        raise GateError("oracle manifest has an invalid llvm-config SHA-256")
    llvm_config = verify_absolute_file(
        toolchain.get("llvm_config"), "manifested LLVM_CONFIG", expected_hash,
    )
    if not os.access(llvm_config, os.X_OK):
        raise GateError(f"manifested LLVM_CONFIG is not executable: {llvm_config}")
    return llvm_config


def verify_fixed_toolchain() -> dict[str, Any]:
    if platform.system() != "Darwin" or platform.machine() not in {"arm64", "aarch64"}:
        raise GateError("the native slice requires an arm64 macOS host")
    if not CRYSTAL.is_file() or not os.access(CRYSTAL, os.X_OK):
        raise GateError(f"pinned Crystal binary is unavailable: {CRYSTAL}")
    if not RG_BINARY.is_file() or not os.access(RG_BINARY, os.X_OK):
        raise GateError(f"bounded roster enumerator is unavailable: {RG_BINARY}")

    manifest = strict_json(NATIVE_MANIFEST)
    oracle_manifest = strict_json(ORACLE_MANIFEST)
    llvm_config = verify_manifested_llvm_config(oracle_manifest)
    pin = oracle_manifest.get("oracle", {})
    if (pin.get("version"), pin.get("commit"), pin.get("tree")) != ("1.21.1", PIN, TREE):
        raise GateError("oracle manifest does not bind pinned Crystal 1.21.1")
    if manifest.get("schema") != 1 or manifest.get("target") != TARGET:
        raise GateError("native manifest schema or target is not the frozen owner-static profile")
    oracle_ref = manifest.get("oracle_manifest", {})
    if oracle_ref.get("path") != "tools/oracle/oracle-manifest.json":
        raise GateError("native manifest references an unexpected oracle manifest")
    if sha256_file(ORACLE_MANIFEST) != oracle_ref.get("sha256"):
        raise GateError("native manifest oracle-manifest hash does not match")

    sdk = manifest.get("sdk", {})
    sdk_path = sdk.get("path")
    developer_dir = sdk.get("developer_dir")
    if not isinstance(sdk_path, str) or not Path(sdk_path).is_absolute() or not Path(sdk_path).is_dir():
        raise GateError("SDK path must be an existing absolute directory")
    if not isinstance(developer_dir, str) or not Path(developer_dir).is_absolute() or not Path(developer_dir).is_dir():
        raise GateError("developer directory must be an existing absolute directory")
    verify_absolute_file(sdk.get("settings_path"), "SDKSettings.json", sdk.get("settings_sha256"))

    required_paths = [
        llvm_config,
        verify_absolute_file(str(CRYSTAL), "pinned Crystal binary"),
    ]
    tools = manifest.get("tools", {})
    for name in ("llvm_as", "opt", "llc", "clang", "linker"):
        tool = tools.get(name)
        if not isinstance(tool, dict):
            raise GateError(f"native manifest lacks tool {name}")
        required_paths.append(verify_absolute_file(tool.get("path"), name, tool.get("sha256")))
    resolved = manifest.get("resolved_linker", {})
    required_paths.append(verify_absolute_file(resolved.get("resolver"), "linker resolver"))
    required_paths.append(verify_absolute_file(resolved.get("path"), "resolved linker", resolved.get("sha256")))
    link_inputs = manifest.get("link_inputs", [])
    if not isinstance(link_inputs, list) or not link_inputs:
        raise GateError("native manifest must bind link inputs")
    for item in link_inputs:
        if not isinstance(item, dict):
            raise GateError("native manifest link input row is malformed")
        required_paths.append(verify_absolute_file(item.get("path"), str(item.get("name", "link input")), item.get("sha256")))

    return {
        "manifest": manifest,
        "toolchain_paths": tuple(sorted(set(required_paths), key=str)),
        "llvm_config": llvm_config,
        "target": TARGET,
        "pin_commit": PIN,
        "pin_tree": TREE,
        "rg_sha256": sha256_file(RG_BINARY),
    }


def input_closure(
    mode: str,
    selected_files: tuple[Path, ...],
    toolchain_paths: tuple[Path, ...],
    *,
    llvm_config: Path,
    label: str | None = None,
) -> tuple[Path, ...]:
    paths: set[Path] = {
        Path(__file__).resolve(),
        Path(native.__file__).resolve(),
        Path(character_operations.__file__).resolve(),
        Path(current_v4_operations.__file__).resolve(),
        NATIVE_MANIFEST.resolve(),
        ORACLE_MANIFEST.resolve(),
        (REPO / "shard.yml").resolve(),
        (REPO / "src/adamas_v2.cr").resolve(),
        (REPO / "spec/spec_helper.cr").resolve(),
        CRYSTAL.resolve(),
        (PIN_ROOT / "shard.yml").resolve(),
        Path(sys.executable).resolve(),
        RG_BINARY,
        RG_BINARY.resolve(),
    }
    paths.update(selected_files)
    paths.update(toolchain_paths)
    selected_repo_paths = {path.relative_to(REPO).as_posix() for path in selected_files if path.is_relative_to(REPO)}
    candidate_wire_dependencies = {
        "spec/frontend/typed_local_candidate_wire_spec.cr": (
            "tools/candidate/source_closure_candidate_tree/model.cr",
            "tools/candidate/source_closure_candidate_tree/member_serializer.cr",
        ),
        "spec/frontend/proc_literal_candidate_wire_spec.cr": (
            "tools/candidate/source_closure_candidate_tree/model.cr",
            "tools/candidate/source_closure_candidate_tree/member_serializer.cr",
            "tools/candidate/source_closure_candidate_tree/secure_io.cr",
            "tools/candidate/source_closure_candidate_schema_v4.json",
        ),
    }
    for spec_path, dependencies in candidate_wire_dependencies.items():
        if spec_path in selected_repo_paths:
            paths.update((REPO / dependency).resolve() for dependency in dependencies)
    if mode in character_operations.OPERATIONS:
        try:
            paths.update(character_operations.extra_inputs(mode, REPO, gate_label=label))
        except (FileNotFoundError, OSError, ValueError) as exc:
            raise GateError(f"fixed operation input closure failed: {exc}") from exc
    # The specs can load local helper sources and source fixtures at runtime;
    # bind those alongside the selected *_spec.cr files and JSON fixtures.
    for root in (REPO / "src/adamas_v2", REPO / "spec", PIN_ROOT / "src"):
        if root.is_dir():
            for path in root.rglob("*"):
                if path.is_file() and path.suffix in {".cr", ".json"}:
                    paths.add(path.resolve())
    # Preserve the manifest-declared path spelling as well as its resolved
    # target: the child receives these paths through LLVM_CONFIG/tool entries.
    manifest = strict_json(NATIVE_MANIFEST)
    declared: list[object] = [llvm_config]
    sdk = manifest.get("sdk", {})
    declared.extend((sdk.get("settings_path"),))
    for section, key in (("tools", "path"), ("resolved_linker", "resolver"), ("resolved_linker", "path")):
        value = manifest.get(section, {})
        if section == "tools":
            declared.extend(item.get(key) for item in value.values() if isinstance(item, dict))
        else:
            declared.append(value.get(key))
    link_inputs = manifest.get("link_inputs", [])
    if isinstance(link_inputs, list):
        declared.extend(item.get("path") for item in link_inputs if isinstance(item, dict))
    for value in declared:
        if isinstance(value, Path):
            path = value
        elif isinstance(value, str) and Path(value).is_absolute():
            path = Path(value)
        else:
            continue
        if not path.is_file():
            raise GateError(f"declared native input is missing: {path}")
        paths.add(path)
    missing = sorted(str(path) for path in paths if not path.is_file())
    if missing:
        raise GateError("input closure contains missing files: " + ", ".join(missing[:10]))
    return tuple(sorted(paths, key=str))


def snapshot(paths: tuple[Path, ...]) -> list[dict[str, Any]]:
    rows = []
    for path in paths:
        stat = path.stat()
        rows.append({"path": str(path), "bytes": stat.st_size, "sha256": sha256_file(path)})
    return rows


def snapshot_digest(rows: list[dict[str, Any]]) -> str:
    encoded = json.dumps(rows, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return sha256_bytes(encoded)


def observe_current_v4_state() -> dict[str, Any]:
    try:
        observed = current_v4_operations.observe_current_state(REPO)
    except Exception as exc:
        return {"observation_error": f"{type(exc).__name__}: {exc}"}
    if not isinstance(observed, dict):
        return {"observation_error": "current-v4 state observer returned a non-object"}
    return observed


def current_v4_failure_observation(exc: BaseException) -> dict[str, Any]:
    observed = getattr(exc, "observed", None)
    return observed if isinstance(observed, dict) else observe_current_v4_state()


def command_for(
    mode: str,
    selected: tuple[str, ...],
    *,
    label: str | None = None,
    gate_run_dir: Path | None = None,
) -> list[str]:
    if mode == "format":
        return [str(CRYSTAL), "tool", "format", "--check", *selected]
    if mode in character_operations.OPERATIONS:
        if label is None or gate_run_dir is None:
            raise GateError("fixed operation command requires its label and gate run directory")
        try:
            return character_operations.command(mode, label, gate_run_dir, REPO)
        except ValueError as exc:
            raise GateError(str(exc)) from exc
    return [str(CRYSTAL), "spec", *selected]


def operation_expected_outputs(mode: str, label: str, gate_run_dir: Path) -> list[str] | None:
    if mode not in character_operations.OPERATIONS:
        return None
    try:
        outputs = character_operations.expected_outputs(mode, label, gate_run_dir, REPO)
    except ValueError as exc:
        raise GateError(str(exc)) from exc
    return [path.relative_to(REPO).as_posix() for path in outputs]


def assert_operation_outputs_absent(mode: str, label: str, gate_run_dir: Path) -> None:
    if mode not in character_operations.OPERATIONS:
        return
    try:
        character_operations.assert_outputs_absent(mode, label, gate_run_dir, REPO)
    except (FileExistsError, OSError, ValueError) as exc:
        raise GateError(str(exc)) from exc


def run_raw(argv: list[str], env: dict[str, str], *, deadline: float, budget: int, run_dir: Path) -> dict[str, Any]:
    now = time.monotonic()
    child_seconds = min(MAX_CHILD_SECONDS, int(deadline - now - POST_RESERVE_SECONDS))
    if ACTIVE.get("whole_timeout") or child_seconds <= 0:
        return {
            "exit_code": None, "timed_out": False, "whole_timeout": bool(ACTIVE.get("whole_timeout")),
            "output_limit_exceeded": False, "elapsed_seconds": 0.0, "stdout": b"", "stderr": b"",
            "launch_skipped": (
                "whole-run deadline expired before child launch"
                if ACTIVE.get("whole_timeout")
                else "whole-run postprocessing reserve exhausted before child launch"
            ),
            "child_timeout_seconds": child_seconds,
        }
    try:
        process = subprocess.Popen(
            argv, cwd=REPO, env=env, stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True,
        )
    except OSError as exc:
        return {
            "exit_code": None, "timed_out": False, "whole_timeout": bool(ACTIVE.get("whole_timeout")),
            "output_limit_exceeded": False, "elapsed_seconds": 0.0, "stdout": b"", "stderr": b"",
            "launch_error": f"{type(exc).__name__}: {exc}", "child_timeout_seconds": child_seconds,
        }

    ACTIVE["child_launched"] = True
    ACTIVE["process"] = process
    started = time.monotonic()
    child_deadline = min(deadline - POST_RESERVE_SECONDS, started + child_seconds)
    captured = {"stdout": bytearray(), "stderr": bytearray()}
    selector = selectors.DefaultSelector()
    assert process.stdout is not None and process.stderr is not None
    for stream, name in ((process.stdout, "stdout"), (process.stderr, "stderr")):
        os.set_blocking(stream.fileno(), False)
        selector.register(stream, selectors.EVENT_READ, name)
    timed_out = False
    overflow = False
    forced_stop = False
    total_observed = 0
    try:
        while selector.get_map() or process.poll() is None:
            if ACTIVE.get("whole_timeout") and not forced_stop:
                forced_stop = True
                native.stop_process_group(process)
            if time.monotonic() >= child_deadline and not forced_stop:
                timed_out = True
                forced_stop = True
                native.stop_process_group(process)
            events = selector.select(timeout=0.025)
            for key, _ in events:
                try:
                    chunk = os.read(key.fileobj.fileno(), 65536)
                except BlockingIOError:
                    continue
                if not chunk:
                    selector.unregister(key.fileobj)
                    key.fileobj.close()
                    continue
                total_observed += len(chunk)
                name = key.data
                room = max(0, budget - sum(len(part) for part in captured.values()))
                if room:
                    captured[name].extend(chunk[:room])
                if total_observed > budget and not overflow:
                    overflow = True
                    if not forced_stop:
                        forced_stop = True
                        native.stop_process_group(process)
            if forced_stop and process.poll() is not None and not selector.get_map():
                break
        try:
            return_code = process.wait(timeout=1)
        except subprocess.TimeoutExpired:
            native.stop_process_group(process)
            return_code = process.poll()
    finally:
        for key in list(selector.get_map().values()):
            try:
                selector.unregister(key.fileobj)
                key.fileobj.close()
            except OSError:
                pass
        selector.close()
        ACTIVE.pop("process", None)

    stdout = bytes(captured["stdout"])
    stderr = bytes(captured["stderr"])
    ACTIVE["raw_stdout"] = stdout
    ACTIVE["raw_stderr"] = stderr
    ACTIVE["run_dir"] = run_dir
    return {
        "exit_code": return_code,
        "timed_out": timed_out,
        "whole_timeout": bool(ACTIVE.get("whole_timeout")),
        "output_limit_exceeded": overflow,
        "elapsed_seconds": time.monotonic() - started,
        "stdout": stdout,
        "stderr": stderr,
        "total_output_bytes_observed": total_observed,
        "child_timeout_seconds": child_seconds,
    }


def write_json(path: Path, document: dict[str, Any]) -> None:
    path.write_text(json.dumps(document, sort_keys=True, indent=2) + "\n", encoding="utf-8")


def run_mode(args: argparse.Namespace, selected: tuple[str, ...], selected_files: tuple[Path, ...], closure: tuple[Path, ...], tc: dict[str, Any]) -> int:
    run_dir = RUN_ROOT / args.label
    if run_dir.exists():
        raise GateError(f"no-clobber run label already exists: {run_dir}")
    assert_operation_outputs_absent(args.mode, args.label, run_dir)
    run_dir.parent.mkdir(parents=True, exist_ok=True)
    run_dir.mkdir(exist_ok=False)
    private_home = run_dir / "home"
    private_tmp = run_dir / "tmp"
    cache = run_dir / "crystal-cache"
    for path in (private_home, private_tmp, cache):
        path.mkdir()
    env = native.fixed_environment(
        {"PATH": "/opt/homebrew/bin:/opt/homebrew/opt/llvm/bin:/usr/bin:/bin"},
        tc["manifest"], cache,
    )
    env.update({
        "HOME": str(private_home), "TMPDIR": str(private_tmp), "TMP": str(private_tmp), "TEMP": str(private_tmp),
        "CRYSTAL_PATH": str(PIN_ROOT / "src"), "LLVM_CONFIG": str(tc["llvm_config"]),
    })
    if set(env) != PRIVATE_ENV_KEYS:
        raise GateError(f"fixed environment key roster changed: {sorted(env)}")

    before = snapshot(closure)
    head_before = git_head()
    argv = command_for(args.mode, selected, label=args.label, gate_run_dir=run_dir)
    expected_outputs = operation_expected_outputs(args.mode, args.label, run_dir)
    prechild = {
        "schema": 1, "profile": "owner-static-native-prechild-v1", "label": args.label,
        "mode": args.mode, "head": head_before, "cwd": str(REPO), "argv": argv,
        "selected_paths": list(selected), "private_env_keys": sorted(env),
        "expected_outputs": expected_outputs,
        "private_env_paths": {key: env[key] for key in ("HOME", "TMPDIR", "CRYSTAL_CACHE_DIR", "CRYSTAL_PATH", "SDKROOT", "DEVELOPER_DIR", "LLVM_CONFIG")},
        "input_count": len(before), "inputs": before, "input_snapshot_sha256": snapshot_digest(before),
        "roster_observations_before_child": list(ROSTER_OBSERVATIONS),
        "child_timeout_max_seconds": MAX_CHILD_SECONDS, "whole_run_timeout_seconds": MAX_WHOLE_SECONDS,
        "post_reserve_seconds": POST_RESERVE_SECONDS, "combined_raw_output_cap_bytes": MAX_RAW_BYTES,
    }
    if args.mode in CURRENT_V4_MODES:
        prechild["current_state_preflight"] = ACTIVE.get("current_state_preflight")
    write_json(run_dir / "prechild.json", prechild)
    if args.mode in CURRENT_V4_MODES:
        try:
            state_before = current_v4_operations.require_current_state(args.mode, args.label, REPO)
            if state_before != ACTIVE.get("current_state_preflight"):
                raise GateError("current-v4 repository state changed after preflight")
            ACTIVE["current_state_prelaunch"] = state_before
            prechild["current_state_prelaunch"] = state_before
            write_json(run_dir / "prechild.json", prechild)
        except Exception as exc:
            observed = getattr(exc, "observed", None)
            if not isinstance(observed, dict):
                try:
                    observed = current_v4_operations.observe_current_state(REPO)
                except Exception as observe_exc:
                    observed = {"observation_error": f"{type(observe_exc).__name__}: {observe_exc}"}
            ACTIVE["current_state_prelaunch"] = observed
            ACTIVE["current_state_prelaunch_error"] = f"{type(exc).__name__}: {exc}"
            raise GateError(f"current-v4 state changed before child launch: {exc}") from exc
    ACTIVE.update({"run_dir": run_dir, "raw_stdout": b"", "raw_stderr": b""})
    whole_deadline = ACTIVE.get("deadline", time.monotonic() + MAX_WHOLE_SECONDS)
    if args.mode == current_v4_operations.Stage.CAPTURE.value:
        ACTIVE["phase"] = "capture-output-preparation"
        child_seconds = min(
            MAX_CHILD_SECONDS,
            int(whole_deadline - time.monotonic() - POST_RESERVE_SECONDS),
        )
        if ACTIVE.get("whole_timeout") or child_seconds <= 0:
            raise GateError("whole-run budget exhausted before capture output preparation; child was not launched")
        try:
            current_v4_operations.prepare_capture_output_directory(
                args.mode, args.label, run_dir, REPO,
            )
        except (OSError, current_v4_operations.PolicyError) as exc:
            raise GateError(f"capture-output-preparation refused: {exc}") from exc
        ACTIVE["phase"] = "capture-child-launch"
    result = run_raw(argv, env, deadline=whole_deadline, budget=MAX_RAW_BYTES, run_dir=run_dir)
    if (
        args.mode == current_v4_operations.Stage.CAPTURE.value
        and not ACTIVE.get("child_launched")
        and (result.get("launch_skipped") or result.get("launch_error"))
    ):
        reason = result.get("launch_skipped") or result.get("launch_error")
        raise GateError(f"CAPTURE child launch refused: {reason}")
    stdout = result.pop("stdout", b"")
    stderr = result.pop("stderr", b"")
    (run_dir / "stdout.raw").write_bytes(stdout)
    (run_dir / "stderr.raw").write_bytes(stderr)
    post_snapshot_error: str | None = None
    try:
        after = snapshot(closure)
    except Exception as exc:
        if args.mode not in CURRENT_V4_MODES:
            raise
        after = []
        post_snapshot_error = f"{type(exc).__name__}: {exc}"
        result["post_input_snapshot_error"] = post_snapshot_error
    post_head_error: str | None = None
    try:
        head_after = git_head()
    except Exception as exc:
        if args.mode not in CURRENT_V4_MODES:
            raise
        head_after = None
        post_head_error = f"{type(exc).__name__}: {exc}"
        result["post_head_error"] = post_head_error
    if args.mode in CURRENT_V4_MODES:
        try:
            state_after = current_v4_operations.require_current_state(args.mode, args.label, REPO)
            ACTIVE["current_state_after_child"] = state_after
        except Exception as exc:
            ACTIVE["current_state_after_child"] = current_v4_failure_observation(exc)
            ACTIVE["current_state_after_child_error"] = f"{type(exc).__name__}: {exc}"
    roster_after = public_spec_roster() if args.mode == "full" else selected
    result["whole_timeout"] = bool(result.get("whole_timeout") or ACTIVE.get("whole_timeout"))
    output_rows: list[dict[str, object]] | None = None
    if args.mode in character_operations.OPERATIONS:
        try:
            output_rows = character_operations.output_rows(args.mode, args.label, run_dir, REPO)
        except Exception as exc:
            # Keep the historical exception boundary for existing operations,
            # but seal any current-v4 post-child collection failure. At this
            # point raw streams are already durable; the final record must say
            # publication could not be verified instead of losing the receipt.
            if args.mode not in CURRENT_V4_MODES and not isinstance(exc, (OSError, ValueError)):
                raise
            result["output_collection_error"] = f"{type(exc).__name__}: {exc}"
    stable = before == after and head_before == head_after and tuple(roster_after) == tuple(selected)
    if args.mode in CURRENT_V4_MODES:
        stable = bool(
            stable
            and "current_state_after_child_error" not in ACTIVE
            and post_snapshot_error is None
            and post_head_error is None
            and ACTIVE.get("current_state_preflight") == ACTIVE.get("current_state_prelaunch")
            and ACTIVE.get("current_state_prelaunch") == ACTIVE.get("current_state_after_child")
        )
    record = {
        "schema": 1, "profile": "owner-static-native-gate-record-v1", "label": args.label,
        "mode": args.mode, "head_before": head_before, "head_after": head_after,
        "argv": argv, "selected_paths": list(selected), "public_spec_roster": list(selected) if args.mode == "full" else None,
        "expected_outputs": expected_outputs, "outputs": output_rows,
        "input_count": len(closure), "before": before, "after": after,
        "input_snapshot_sha256": snapshot_digest(before), "inputs_stable": stable,
        "roster_observations": list(ROSTER_OBSERVATIONS),
        "private_env_keys": sorted(env), "private_env_paths": prechild["private_env_paths"],
        "child_timeout_max_seconds": MAX_CHILD_SECONDS, "whole_run_timeout_seconds": MAX_WHOLE_SECONDS,
        "post_reserve_seconds": POST_RESERVE_SECONDS, "combined_raw_output_cap_bytes": MAX_RAW_BYTES,
        "stdout_bytes": len(stdout), "stdout_sha256": sha256_bytes(stdout),
        "stderr_bytes": len(stderr), "stderr_sha256": sha256_bytes(stderr),
        "result": result,
    }
    if args.mode in CURRENT_V4_MODES:
        record.update({
            "current_state_preflight": ACTIVE.get("current_state_preflight"),
            "current_state_preflight_error": ACTIVE.get("current_state_preflight_error"),
            "current_state_prelaunch": ACTIVE.get("current_state_prelaunch"),
            "current_state_after_child": ACTIVE.get("current_state_after_child"),
            "current_state_prelaunch_error": ACTIVE.get("current_state_prelaunch_error"),
            "current_state_after_child_error": ACTIVE.get("current_state_after_child_error"),
        })
    write_json(run_dir / "record.json", record)
    if (
        not stable or result.get("timed_out") or result.get("whole_timeout")
        or ACTIVE.get("whole_timeout") or result.get("output_limit_exceeded")
        or result.get("output_collection_error")
    ):
        return 2
    code = result.get("exit_code")
    return int(code) if isinstance(code, int) else 2


def write_prelaunch_failure(args: argparse.Namespace, exc: BaseException) -> None:
    """Seal a truthful no-child receipt when --run preparation fails."""
    if ACTIVE.get("child_launched"):
        return
    run_dir = RUN_ROOT / args.label
    if run_dir.exists() and (run_dir / "record.json").exists():
        return
    run_dir.mkdir(parents=True, exist_ok=True)
    empty_streams = (run_dir / "stdout.raw", run_dir / "stderr.raw")
    for stream in empty_streams:
        if not stream.exists():
            stream.write_bytes(b"")
    try:
        head = git_head()
    except (GateError, OSError, subprocess.SubprocessError):
        head = None
    record = {
        "schema": 1,
        "profile": "owner-static-native-prelaunch-failure-v1",
        "label": args.label,
        "mode": args.mode,
        "head_observed": head,
        "child_launched": False,
        "phase": ACTIVE.get("phase", "preflight"),
        "whole_timeout": bool(ACTIVE.get("whole_timeout")),
        "error": f"{type(exc).__name__}: {exc}",
        "selected_paths": ACTIVE.get("selected_paths"),
        "input_count": len(ACTIVE.get("preflight_snapshot", [])),
        "preflight_snapshot": ACTIVE.get("preflight_snapshot"),
        "expected_outputs": ACTIVE.get("expected_outputs"),
        "roster_observations": list(ROSTER_OBSERVATIONS),
        "stdout_bytes": 0,
        "stdout_sha256": sha256_bytes(b""),
        "stderr_bytes": 0,
        "stderr_sha256": sha256_bytes(b""),
    }
    if args.mode in CURRENT_V4_MODES:
        record.update({
            "current_state_preflight": ACTIVE.get("current_state_preflight"),
            "current_state_preflight_error": ACTIVE.get("current_state_preflight_error"),
            "current_state_prelaunch": ACTIVE.get("current_state_prelaunch"),
            "current_state_prelaunch_error": ACTIVE.get("current_state_prelaunch_error"),
            "current_state_after_child": None,
            "current_state_after_child_error": None,
        })
    if not (run_dir / "record.json").exists():
        write_json(run_dir / "record.json", record)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mode", required=True, choices=("project-hir", "typed-local", "character-literal-parser-red", "proc-literal-parser-red", "proc-literal", "proc-literal-v4-serializer", "proc-literal-v4-wire-reader", "direct-self-case-red", "direct-self-case", "method-keyword-separator-red", "method-keyword-separator", "character-literal", "project-native-compat", "project-native-b1", "project-native-b2", "project-native-b3", "project-native-cross-unit-static-red", "project-native-cross-unit-static", "foundation", "owner", "owner-function", "plan", "empty-hash", "empty-array", "is-a", "ternary", "character-pin-capture", "proc-literal-pin-capture", "method-keyword-separator-pin-capture-ordinary", "method-keyword-separator-pin-capture-typed-ivar", "method-keyword-separator-compare-ordinary", "method-keyword-separator-compare-typed-ivar", "direct-self-case-pin-capture", "direct-self-case-full-ast-compare", "character-current-v3-guard", "character-capture-contract-guard", "character-raw-char-guard", "character-method-keyword-separator-guard", "character-full-ast-compare", *CURRENT_V4_MODES, "full", "format"))
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--preflight", action="store_true")
    action.add_argument("--run", action="store_true")
    parser.add_argument("--label", required=True)
    parser.add_argument("--path", action="append", default=[])
    args = parser.parse_args()
    mode_prefix = re.escape(args.mode)
    if not re.fullmatch(rf"owner-static-{mode_prefix}-[0-9]{{8}}-[0-9]{{2}}", args.label):
        raise GateError("label must be owner-static-<mode>-YYYYMMDD-NN")
    run_dir = RUN_ROOT / args.label
    if run_dir.exists():
        raise GateError(f"no-clobber run label already exists: {run_dir}")
    if args.mode != "format" and args.path:
        raise GateError("--path is valid only in format mode")

    if args.run:
        ACTIVE.clear()
        ACTIVE.update({
            "deadline": time.monotonic() + MAX_WHOLE_SECONDS,
            "whole_timeout": False,
            "child_launched": False,
            "phase": "argument-validation-complete",
        })
        signal.signal(signal.SIGALRM, _whole_timeout)
        signal.setitimer(signal.ITIMER_REAL, MAX_WHOLE_SECONDS)
    try:
        ACTIVE["phase"] = "selected-input-enumeration"
        selected, selected_files = selected_inputs(args.mode, args.path)
        ACTIVE["selected_paths"] = list(selected)

        ACTIVE["phase"] = "toolchain-validation"
        tc = verify_fixed_toolchain()
        ACTIVE["phase"] = "input-closure"
        closure = input_closure(
            args.mode, selected_files, tc["toolchain_paths"],
            llvm_config=tc["llvm_config"], label=args.label,
        )
        ACTIVE["phase"] = "input-snapshot"
        before = snapshot(closure)
        ACTIVE["preflight_snapshot"] = before
        head = git_head()
        if args.mode in CURRENT_V4_MODES:
            try:
                current_state = current_v4_operations.require_current_state(args.mode, args.label, REPO)
            except Exception as exc:
                ACTIVE["current_state_preflight"] = current_v4_failure_observation(exc)
                ACTIVE["current_state_preflight_error"] = f"{type(exc).__name__}: {exc}"
                raise GateError(f"current-v4 repository state preflight failed: {exc}") from exc
            ACTIVE["head_preflight"] = head
            ACTIVE["current_state_preflight"] = current_state
        argv = command_for(args.mode, selected, label=args.label, gate_run_dir=run_dir)
        assert_operation_outputs_absent(args.mode, args.label, run_dir)
        expected_outputs = operation_expected_outputs(args.mode, args.label, run_dir)
        ACTIVE["expected_outputs"] = expected_outputs
        preview = {
            "schema": 1, "profile": "owner-static-native-gate-preflight-v1", "mode": args.mode,
            "label": args.label, "head": head, "cwd": str(REPO), "argv": argv,
            "selected_paths": list(selected), "input_count": len(before),
            "expected_outputs": expected_outputs,
            "input_snapshot_sha256": snapshot_digest(before), "inputs": before,
            "roster_observations": list(ROSTER_OBSERVATIONS),
            "private_env_keys": sorted(PRIVATE_ENV_KEYS), "target": TARGET,
            "pin_commit": PIN, "pin_tree": TREE, "crystal_sha256": sha256_file(CRYSTAL),
            "llvm_config_sha256": sha256_file(tc["llvm_config"]), "rg_sha256": sha256_file(RG_BINARY),
            "child_timeout_max_seconds": MAX_CHILD_SECONDS, "whole_run_timeout_seconds": MAX_WHOLE_SECONDS,
            "post_reserve_seconds": POST_RESERVE_SECONDS, "combined_raw_output_cap_bytes": MAX_RAW_BYTES,
            "run_dir_absent": True,
        }
        if args.mode in CURRENT_V4_MODES:
            preview["current_state_preflight"] = ACTIVE.get("current_state_preflight")
        if args.preflight:
            print(json.dumps(preview, sort_keys=True, indent=2))
            return 0

        if ACTIVE.get("whole_timeout"):
            raise GateError("whole-run deadline expired during preparation; child was not launched")
        ACTIVE["phase"] = "child-setup"
        return run_mode(args, selected, selected_files, closure, tc)
    except (GateError, OSError, subprocess.SubprocessError) as exc:
        if args.run:
            write_prelaunch_failure(args, exc)
        print(f"owner-static native gate error: {exc}", file=sys.stderr)
        return 2
    finally:
        if args.run:
            signal.setitimer(signal.ITIMER_REAL, 0)


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (GateError, OSError, subprocess.SubprocessError) as exc:
        print(f"owner-static native gate error: {exc}", file=sys.stderr)
        raise SystemExit(2)
