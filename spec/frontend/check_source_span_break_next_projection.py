#!/usr/bin/env python3
"""Full-AST and ownership falsifiers for the opt-in Break/Next projection."""

from __future__ import annotations

import argparse
import copy
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from typing import Any


PRIVATE_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_OUTPUT_ROOT = PRIVATE_ROOT / ".cache/break-next-projection-check"
FIXTURE_DIRECTORY = PRIVATE_ROOT / "spec/frontend/fixtures/parser_source_span_full_file"
NORMALIZER_PATH = PRIVATE_ROOT / "tools/candidate/source_span_pin_normalizer.py"
TRANSFER_HELPER_PATH = PRIVATE_ROOT / "tools/candidate/source_span_break_next_projection.py"
WHILE_HELPER_PATH = PRIVATE_ROOT / "tools/candidate/source_span_while_projection.py"
BOUNDED_RUNNER_PATH = PRIVATE_ROOT / "tools/candidate/compare_native_slice.py"
REPOSITORY = PRIVATE_ROOT
WIRE_PATH = REPOSITORY / "tools/candidate/source_span_candidate_wire.cr"
CRYSTAL_ROOT = REPOSITORY / ".cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source"
CRYSTAL_BIN = CRYSTAL_ROOT / ".build/crystal"
PIN_COMMIT = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
PIN_COMPILER_SHA256 = "a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6"
FIXTURE_NAMES = (
    "break_next_zero",
    "break_next_one",
    "break_next_postfix",
    "break_next_callback_not",
)
FIXTURE_JSON_SHA256 = {
    "break_next_zero": "e6b7be0495b6e1060053f4227c4bef1378f04ea85762ac33490539bfbebee354",
    "break_next_one": "559ae56957c6faa9bc40e329419548a5c54874f22fad157da3af10252c7aa780",
    "break_next_postfix": "1bcb3c97644e8e9584d7c5a4ad3a50a899465357c6052f8f18522321fda30014",
    "break_next_callback_not": "f6f958a203cace2a2ca4f201d194aa064ffef355aab7030117b91d874ded8275",
}
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"
TRANSFER_SCHEMA = "loop-transfer-full-ast-v1"
CALLBACK_SELECTORS = {
    "block_parameter_schema": "call-block-params-v1",
    "block_ast_schema": "source-span-full-ast-block-v1",
    "unary_not_schema": "unary-not-v1",
}
MAX_CHILD_SECONDS = 120
MAX_CAPTURE_BYTES = 1024 * 1024


class CheckError(ValueError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckError(message)


def _sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _owned_files() -> list[Path]:
    source_root = REPOSITORY / "src/adamas_v2"
    source_files = [REPOSITORY / "src/adamas_v2.cr"]
    source_files.extend(path for path in source_root.rglob("*.cr") if path.is_file() and not path.is_symlink())
    projection_modules = [
        path for path in (PRIVATE_ROOT / "tools/candidate").glob("source_span_*.py")
        if path.is_file() and not path.is_symlink()
    ]
    fixture_files = [
        FIXTURE_DIRECTORY / f"{name}.{suffix}"
        for name in FIXTURE_NAMES
        for suffix in ("cr", "json")
    ]
    return sorted(set(source_files + fixture_files + [
        WIRE_PATH,
        CRYSTAL_BIN,
        *projection_modules,
        BOUNDED_RUNNER_PATH,
        Path(__file__).resolve(),
    ]), key=lambda path: str(path))


def _input_snapshot() -> dict[str, dict[str, Any]]:
    snapshot: dict[str, dict[str, Any]] = {}
    for path in _owned_files():
        require(path.exists() and path.is_file() and not path.is_symlink(), f"required regular input is absent: {path}")
        stat = path.stat()
        snapshot[str(path)] = {"bytes": stat.st_size, "sha256": _sha256_file(path)}
    require(snapshot[str(CRYSTAL_BIN)]["sha256"] == PIN_COMPILER_SHA256, "pinned Crystal compiler hash changed")
    return snapshot


def _load_json(path: Path, label: str) -> dict[str, Any]:
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        raise CheckError(f"cannot read {label}: {error}") from error
    require(isinstance(value, dict), f"{label} must be a JSON object")
    return value


def _load_module(path: Path, module_name: str) -> Any:
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise CheckError(f"cannot load module at {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(module_name, None)
        raise
    return module


def _load_normalizer() -> Any:
    return _load_module(NORMALIZER_PATH, "_adamas_break_next_projection_checker_normalizer")


def _load_bounded_runner() -> Any:
    return _load_module(BOUNDED_RUNNER_PATH, "_adamas_break_next_projection_checker_bounded_runner")


def _crystal_env(run_root: Path) -> dict[str, str]:
    require(CRYSTAL_BIN.is_file() and os.access(CRYSTAL_BIN, os.X_OK), "pinned Crystal executable is unavailable")
    pinned_src = CRYSTAL_ROOT / "src"
    pinned_lib = CRYSTAL_ROOT / "lib"
    require(pinned_src.is_dir() and pinned_lib.is_dir(), "pinned Crystal source libraries are unavailable")
    cache = run_root / "crystal-cache"
    temp = run_root / "tmp"
    cache.mkdir(mode=0o700)
    temp.mkdir(mode=0o700)
    return {
        "PATH": "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin",
        "LANG": "C",
        "LC_ALL": "C",
        "LIBRARY_PATH": "/opt/homebrew/lib",
        "CRYSTAL_LIBRARY_PATH": "/opt/homebrew/lib",
        "TMPDIR": str(temp),
        "CRYSTAL_CACHE_DIR": str(cache),
        "CRYSTAL_PATH": os.pathsep.join((str(REPOSITORY / "src"), str(pinned_lib), str(pinned_src))),
        "SDKROOT": "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk",
        "DEVELOPER_DIR": "/Library/Developer/CommandLineTools",
    }


def _write_once(path: Path, data: bytes, *, mode: int = 0o600) -> None:
    import os

    descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, mode)
    try:
        with os.fdopen(descriptor, "wb", closefd=True) as stream:
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
    except BaseException:
        try:
            path.unlink()
        except OSError:
            pass
        raise


def _write_json_once(path: Path, value: dict[str, Any]) -> None:
    _write_once(path, (json.dumps(value, sort_keys=True, indent=2) + "\n").encode("utf-8"))


def _fixture(name: str) -> tuple[Path, dict[str, Any]]:
    fixture_path = FIXTURE_DIRECTORY / f"{name}.json"
    require(_sha256_file(fixture_path) == FIXTURE_JSON_SHA256[name], f"{name} Pin fixture bytes differ from the reviewed capture")
    fixture = _load_json(fixture_path, f"Pin fixture {name}")
    require(fixture.get("profile") == "source-span", f"{name} has the wrong Pin profile")
    require(fixture.get("schema") == 1, f"{name} has the wrong Pin fixture schema")
    require(isinstance(fixture.get("source"), str), f"{name} omits source text")
    source = fixture["source"].encode("utf-8")
    require(fixture.get("source_sha256") == _sha256(source), f"{name} source digest is not authenticated")
    source_path = fixture_path.with_suffix(".cr")
    require(source_path.is_file() and not source_path.is_symlink(), f"{name} companion source is not a regular file")
    require(source_path.read_bytes() == source, f"{name} JSON and companion source bytes differ")
    pin = fixture.get("pin")
    require(isinstance(pin, dict) and pin.get("commit") == PIN_COMMIT, f"{name} has the wrong Pin commit")
    require(pin.get("compiler_sha256") == PIN_COMPILER_SHA256, f"{name} has the wrong Pin compiler digest")
    require(isinstance(pin.get("ast"), dict), f"{name} has no full pinned AST")
    return fixture_path, fixture


def _selectors(*, callback: bool = False) -> dict[str, Any]:
    selectors: dict[str, Any] = {
        "profile": "source-span",
        "def_field_schema": DEF_SCHEMA,
        "ast_field_schema": AST_SCHEMA,
        "loop_transfer_schema": TRANSFER_SCHEMA,
    }
    if callback:
        selectors.update(CALLBACK_SELECTORS)
    return selectors


def _walk_raw(node: Any):
    if isinstance(node, dict):
        yield node
        for child in node.get("children", []):
            if isinstance(child, dict):
                yield from _walk_raw(child)


def _walk_pin_nodes(node: Any):
    if isinstance(node, dict):
        yield node
        children = node.get("children", [])
        if isinstance(children, list):
            for edge in children:
                if isinstance(edge, dict):
                    yield from _walk_pin_nodes(edge.get("node"))


def _one(nodes: list[dict[str, Any]], predicate, label: str) -> dict[str, Any]:
    matches = [node for node in nodes if predicate(node)]
    require(len(matches) == 1, f"expected exactly one {label}, found {len(matches)}")
    return matches[0]


def _candidate_row(wire: dict[str, Any], expected_source_sha256: str) -> tuple[dict[str, Any], dict[str, Any]]:
    require(wire.get("schema") == 1 and wire.get("candidate") == "AdamasV2", "candidate wire header changed")
    cases = wire.get("cases")
    require(isinstance(cases, list) and len(cases) == 1, "candidate wire must contain exactly one row")
    row = cases[0]
    require(isinstance(row, dict) and row.get("status") == "Complete", "candidate row is not Complete")
    tree = row.get("tree")
    require(isinstance(tree, dict) and tree.get("source_sha256") == expected_source_sha256, "candidate source identity changed")
    root = tree.get("root")
    require(isinstance(root, dict), "candidate tree has no raw root")
    nodes = list(_walk_raw(root))
    refs = [node.get("ref") for node in nodes]
    require(all(isinstance(ref, int) and not isinstance(ref, bool) for ref in refs), "candidate raw refs are not integers")
    require(len(refs) == len(set(refs)) and sorted(refs) == list(range(len(refs))), "candidate raw refs are not dense and unique")
    require(tree.get("node_count") == len(nodes), "candidate raw node count is inconsistent")
    return row, root


def _emit_wire(
    runner: Any,
    fixture_path: Path,
    output_path: Path,
    *,
    ast_schema: str,
    env: dict[str, str],
    run_root: Path,
    label: str,
) -> dict[str, Any]:
    require(not output_path.exists() and not output_path.is_symlink(), f"candidate output already exists: {output_path}")
    result = runner.run_bounded(
        [str(CRYSTAL_BIN), "run", str(WIRE_PATH), "--", str(fixture_path), str(output_path), ast_schema],
        cwd=REPOSITORY,
        env=env,
        timeout=MAX_CHILD_SECONDS,
        label=label,
    )
    _write_once(run_root / f"{label}.stdout.txt", result.stdout.encode("utf-8", errors="replace"))
    _write_once(run_root / f"{label}.stderr.txt", result.stderr.encode("utf-8", errors="replace"))
    require(result.returncode == 0, f"pinned candidate serializer exited {result.returncode}: {result.stderr[-2000:]}")
    require(output_path.is_file() and not output_path.is_symlink(), "pinned serializer did not create a regular wire file")
    require(output_path.stat().st_size <= 4 * 1024 * 1024, "candidate wire exceeds the bounded artifact cap")
    return _load_json(output_path, f"candidate wire {label}")


def _compare(normalizer: Any, candidate_path: Path, fixture_path: Path, *, callback: bool = False) -> dict[str, Any]:
    return normalizer.compare_files(candidate_path, fixture_path, **_selectors(callback=callback))


def _project(normalizer: Any, source: bytes, root: dict[str, Any], *, callback: bool = False) -> dict[str, Any]:
    projector = normalizer.SourceSpanProjector(source, **_selectors(callback=callback))
    return projector.project(root)


def _expect_refusal(
    normalizer: Any,
    source: bytes,
    root: dict[str, Any],
    *,
    label: str,
    expected: tuple[str, ...],
    callback: bool = False,
) -> str:
    try:
        _project(normalizer, source, root, callback=callback)
    except (normalizer.ProjectionError, ValueError) as error:
        message = str(error)
        folded = message.casefold()
        require(any(fragment.casefold() in folded for fragment in expected), f"{label} refused at an unrelated guard: {message}")
        return message
    raise CheckError(f"negative control unexpectedly projected: {label}")


def _expect_typed_projection_refusal(
    normalizer: Any,
    source: bytes,
    root: dict[str, Any],
    *,
    label: str,
    expected: tuple[str, ...],
    callback: bool = False,
) -> tuple[str, str]:
    """Require a projector-domain exception, never a leaked conversion error."""
    try:
        _project(normalizer, source, root, callback=callback)
    except normalizer.ProjectionError as error:
        message = str(error)
        folded = message.casefold()
        require(any(fragment.casefold() in folded for fragment in expected), f"{label} refused for an unrelated reason: {message}")
        return type(error).__name__, message
    except ValueError as error:
        raise CheckError(f"{label} leaked an untyped {type(error).__name__}: {error}") from error
    raise CheckError(f"negative control unexpectedly projected: {label}")


def _pin_ast_schema_call(
    normalizer: Any,
    ast: dict[str, Any],
    source: bytes,
    *,
    loop_transfer_schema: str | None,
    schema: str = AST_SCHEMA,
) -> None:
    normalizer.SourceSpanProjector.validate_pin_ast_field_schema(
        ast,
        schema,
        source_length=len(source),
        source_bytes=source,
        loop_transfer_schema=loop_transfer_schema,
    )


def _expect_typed_pin_schema_refusal(
    normalizer: Any,
    ast: dict[str, Any],
    source: bytes,
    *,
    label: str,
    loop_transfer_schema: str | None,
    schema: str = AST_SCHEMA,
    expected: tuple[str, ...],
) -> str:
    try:
        _pin_ast_schema_call(
            normalizer,
            ast,
            source,
            loop_transfer_schema=loop_transfer_schema,
            schema=schema,
        )
    except normalizer.ProjectionError as error:
        message = str(error)
        folded = message.casefold()
        require(any(fragment.casefold() in folded for fragment in expected), f"{label} refused at an unrelated Pin schema guard: {message}")
        return message
    except ValueError as error:
        raise CheckError(f"{label} leaked an untyped {type(error).__name__}: {error}") from error
    raise CheckError(f"Pin AST schema unexpectedly accepted {label}")


def _pin_transfer_nodes(ast: dict[str, Any]) -> list[dict[str, Any]]:
    return [
        node for node in _walk_pin_nodes(ast)
        if node.get("kind") in {"Crystal::Break", "Crystal::Next"}
    ]


def _pin_schema_controls(
    normalizer: Any,
    fixture_wires: dict[str, tuple[dict[str, Any], dict[str, Any], dict[str, Any]]],
) -> list[dict[str, Any]]:
    results: list[dict[str, Any]] = []
    positives = ("break_next_zero", "break_next_one")
    pin_asts: dict[str, tuple[bytes, dict[str, Any]]] = {}
    for name in positives:
        fixture, _wire, _root = fixture_wires[name]
        source = fixture["source"].encode("utf-8")
        ast = fixture["pin"]["ast"]
        transfers = _pin_transfer_nodes(ast)
        require(len(transfers) == 1, f"{name} Pin AST must contain exactly one transfer")
        _pin_ast_schema_call(
            normalizer,
            ast,
            source,
            loop_transfer_schema=TRANSFER_SCHEMA,
        )
        results.append({
            "label": f"explicit transfer selector accepts {name} zero/one-value shape",
            "category": "pin-schema-positive",
            "transfer_kind": transfers[0]["kind"],
            "child_count": len(transfers[0].get("children", [])),
        })
        pin_asts[name] = source, ast

    zero_source, zero_ast = pin_asts["break_next_zero"]
    message = _expect_typed_pin_schema_refusal(
        normalizer,
        zero_ast,
        zero_source,
        label="omitted loop-transfer selector",
        loop_transfer_schema=None,
        expected=("loop-transfer", "Break/Next"),
    )
    results.append({"label": "omitted loop-transfer selector", "category": "pin-schema-refusal", "message": message})

    message = _expect_typed_pin_schema_refusal(
        normalizer,
        zero_ast,
        zero_source,
        label="unknown loop-transfer selector",
        loop_transfer_schema="loop-transfer-full-ast-v0",
        expected=("loop-transfer", "schema"),
    )
    results.append({"label": "unknown loop-transfer selector", "category": "pin-schema-refusal", "message": message})

    for schema in ("legacy-v1", "shared-types-v1", "call-block-full-ast-v1", "generic-types-v1"):
        message = _expect_typed_pin_schema_refusal(
            normalizer,
            zero_ast,
            zero_source,
            label=f"Break under incompatible AST schema {schema}",
            loop_transfer_schema=TRANSFER_SCHEMA,
            schema=schema,
            expected=("generic-types-v2",),
        )
        results.append({
            "label": f"Break under incompatible AST schema {schema}",
            "category": "pin-schema-refusal",
            "message": message,
        })
    _pin_ast_schema_call(
        normalizer,
        zero_ast,
        zero_source,
        loop_transfer_schema=TRANSFER_SCHEMA,
        schema="generic-types-v2",
    )
    results.append({
        "label": "Break under compatible AST schema generic-types-v2",
        "category": "pin-schema-positive",
    })

    malformed_fields = copy.deepcopy(zero_ast)
    _pin_transfer_nodes(malformed_fields)[0]["fields"]["unmeasured"] = True
    message = _expect_typed_pin_schema_refusal(
        normalizer,
        malformed_fields,
        zero_source,
        label="forged transfer fields",
        loop_transfer_schema=TRANSFER_SCHEMA,
        expected=("empty fields",),
    )
    results.append({"label": "forged transfer fields", "category": "pin-schema-refusal", "message": message})

    one_source, one_ast = pin_asts["break_next_one"]
    malformed_edge = copy.deepcopy(one_ast)
    malformed_edge_transfer = _pin_transfer_nodes(malformed_edge)[0]
    require(len(malformed_edge_transfer["children"]) == 1, "one-value Pin transfer must have exactly one child edge")
    malformed_edge_transfer["children"][0]["edge"] = "arg"
    message = _expect_typed_pin_schema_refusal(
        normalizer,
        malformed_edge,
        one_source,
        label="non-exp transfer edge",
        loop_transfer_schema=TRANSFER_SCHEMA,
        expected=("exp", "child edge"),
    )
    results.append({"label": "non-exp transfer edge", "category": "pin-schema-refusal", "message": message})

    malformed_children = copy.deepcopy(one_ast)
    malformed_children_transfer = _pin_transfer_nodes(malformed_children)[0]
    extra = copy.deepcopy(malformed_children_transfer["children"][0])
    extra["node"]["id"] = max(node.get("id", -1) for node in _walk_pin_nodes(malformed_children)) + 1
    malformed_children_transfer["children"].append(extra)
    message = _expect_typed_pin_schema_refusal(
        normalizer,
        malformed_children,
        one_source,
        label="multiple transfer children",
        loop_transfer_schema=TRANSFER_SCHEMA,
        expected=("zero or one", "multiple", "children"),
    )
    results.append({"label": "multiple transfer children", "category": "pin-schema-refusal", "message": message})

    malformed_name_location = copy.deepcopy(zero_ast)
    malformed_name_transfer = _pin_transfer_nodes(malformed_name_location)[0]
    malformed_name_transfer["name_location"] = copy.deepcopy(malformed_name_transfer["location"])
    message = _expect_typed_pin_schema_refusal(
        normalizer,
        malformed_name_location,
        zero_source,
        label="transfer name_location metadata",
        loop_transfer_schema=TRANSFER_SCHEMA,
        expected=("name_location", "name location"),
    )
    results.append({"label": "transfer name_location metadata", "category": "pin-schema-refusal", "message": message})
    return results


def _transfer_mutants(
    normalizer: Any,
    fixture_wires: dict[str, tuple[dict[str, Any], dict[str, Any], dict[str, Any]]],
) -> list[dict[str, Any]]:
    results: list[dict[str, Any]] = []
    fixture, wire, root = fixture_wires["break_next_one"]
    source = fixture["source"].encode("utf-8")
    transfer = _one(list(_walk_raw(root)), lambda node: node.get("kind") in {"Break", "Next"}, "one-value transfer")
    span = transfer.get("span")
    require(isinstance(span, list) and len(span) == 2, "one-value transfer span is malformed")
    transfer_start, transfer_end = span
    keyword_start = transfer_start
    keyword_end = keyword_start + len(transfer["kind"].lower().encode("ascii"))
    require(transfer_end >= keyword_end, "transfer span ends before its keyword")

    malformed_metadata = copy.deepcopy(root)
    bad_transfer = _one(list(_walk_raw(malformed_metadata)), lambda node: node.get("kind") == transfer["kind"], "mutated transfer")
    bad_transfer["unmeasured_payload"] = True
    message = _expect_refusal(
        normalizer,
        source,
        malformed_metadata,
        label="extra transfer payload",
        expected=("unmeasured fields",),
    )
    results.append({"label": "extra transfer payload", "category": "shape", "message": message})

    malformed_child = copy.deepcopy(root)
    bad_transfer = _one(list(_walk_raw(malformed_child)), lambda node: node.get("kind") == transfer["kind"], "mutated transfer")
    child = bad_transfer["children"][0]
    child["kind"] = "BoolLiteral"
    child.pop("integer_literal", None)
    child.pop("value", None)
    message = _expect_refusal(normalizer, source, malformed_child, label="unsupported optional value child", expected=("optional value", "Break/Next shape"))
    results.append({"label": "unsupported optional value child", "category": "optional-value", "message": message})

    prefix_source = bytearray(source)
    require(keyword_start > 0 and prefix_source[keyword_start - 1] in b" \t\n", "fixture transfer has no replaceable preceding trivia")
    prefix_source[keyword_start - 1] = ord("x")
    message = _expect_refusal(normalizer, bytes(prefix_source), copy.deepcopy(root), label="keyword embedded after identifier", expected=("keyword boundary",))
    results.append({"label": "keyword embedded after identifier", "category": "keyword-boundary", "message": message})

    suffix_source = bytearray(source)
    require(keyword_end < len(suffix_source) and suffix_source[keyword_end] in b" \t", "fixture transfer has no horizontal keyword separator")
    suffix_source[keyword_end] = ord("x")
    message = _expect_refusal(normalizer, bytes(suffix_source), copy.deepcopy(root), label="keyword identifier continuation", expected=("keyword boundary",))
    results.append({"label": "keyword identifier continuation", "category": "keyword-boundary", "message": message})

    adjacent_source = bytearray(source)
    adjacent_source[keyword_end] = ord("+")
    message = _expect_refusal(normalizer, bytes(adjacent_source), copy.deepcopy(root), label="adjacent binary operator before value", expected=("optional value", "keyword boundary"))
    results.append({"label": "adjacent binary operator before value", "category": "optional-value", "message": message})

    no_gap_source = bytearray(source)
    del no_gap_source[keyword_end]
    no_gap_root = copy.deepcopy(root)
    _shift_raw_spans_after_deletion(no_gap_root, keyword_end)
    message = _expect_refusal(normalizer, bytes(no_gap_source), no_gap_root, label="adjacent value without trivia", expected=("optional value", "keyword boundary"))
    results.append({"label": "adjacent value without trivia", "category": "optional-value", "message": message})

    long_u64_root = copy.deepcopy(root)
    long_u64_transfer = _one(
        list(_walk_raw(long_u64_root)),
        lambda node: node.get("kind") == transfer["kind"],
        "long-UInt64 transfer",
    )
    long_u64_child = long_u64_transfer["children"][0]
    long_u64_start, long_u64_end = long_u64_child["span"]
    long_u64_spelling = b"1" + b"0" * 5000 + b"_u64"
    long_u64_source = _replace_source_region_and_shift_spans(
        source,
        long_u64_root,
        long_u64_start,
        long_u64_end,
        long_u64_spelling,
    )
    long_u64_child["kind"] = "NumberLiteral"
    long_u64_child["value"] = "0"
    long_u64_child["integer_literal"] = {
        "kind": "DecimalUInt64",
        "raw_spelling": long_u64_spelling.decode("ascii"),
        "value": 0,
    }
    require(
        long_u64_source[long_u64_child["span"][0]:long_u64_child["span"][1]] == long_u64_spelling,
        "long-UInt64 mutation did not preserve its exact source-owned token span",
    )
    error_type, message = _expect_typed_projection_refusal(
        normalizer,
        long_u64_source,
        long_u64_root,
        label="overlong source-owned UInt64 transfer value",
        expected=("UInt64", "literal", "integer"),
    )
    results.append({
        "label": "overlong source-owned UInt64 transfer value",
        "category": "typed-projection-refusal",
        "error_type": error_type,
        "source_token_bytes": len(long_u64_spelling),
        "message": message,
    })

    parenthesized_source = bytearray(source)
    parenthesized_source[keyword_end] = ord("(")
    value_end = transfer["children"][0]["span"][1]
    require(value_end < len(parenthesized_source) and parenthesized_source[value_end] in b"\r\n", "fixture value has no newline for bounded close delimiter")
    parenthesized_source[value_end] = ord(")")
    message = _expect_refusal(
        normalizer,
        bytes(parenthesized_source),
        copy.deepcopy(root),
        label="parenthesized transfer value",
        expected=("parenthesized",),
    )
    results.append({"label": "parenthesized transfer value", "category": "optional-value", "message": message})

    nested_transfer_source = bytearray(source)
    child_start, child_end = transfer["children"][0]["span"]
    require(child_end - child_start == 5, "adversary fixture must retain its five-byte signed literal")
    nested_transfer_source[child_start:child_end] = b"next "
    nested_transfer_root = copy.deepcopy(root)
    nested_parent = _one(list(_walk_raw(nested_transfer_root)), lambda node: node.get("kind") == transfer["kind"], "nested-transfer parent")
    nested_child = nested_parent["children"][0]
    nested_ref = nested_child.get("ref")
    nested_child.clear()
    nested_child.update({
        "ref": nested_ref,
        "kind": "Next",
        "span": [child_start, child_start + 4],
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": [],
    })
    nested_parent["span"][1] = child_start + 5
    message = _expect_refusal(normalizer, bytes(nested_transfer_source), nested_transfer_root, label="transfer in another transfer's value", expected=("optional value", "Break/Next shape", "statement ownership"))
    results.append({"label": "transfer in another transfer's value", "category": "optional-value", "message": message})
    return results


def _shift_raw_spans_after_deletion(root: dict[str, Any], offset: int) -> None:
    def shift_pair(value: Any) -> None:
        if isinstance(value, list) and len(value) == 2 and all(isinstance(item, int) for item in value):
            value[0] = value[0] - 1 if value[0] > offset else value[0]
            value[1] = value[1] - 1 if value[1] > offset else value[1]

    def visit(node: dict[str, Any]) -> None:
        for key in ("span", "name_span", "end_span", "header_span"):
            if key in node:
                shift_pair(node[key])
        for parameter in node.get("block_parameters", []):
            if isinstance(parameter, dict):
                shift_pair(parameter.get("name_span"))
        for child in node.get("children", []):
            visit(child)

    visit(root)


def _replace_source_region_and_shift_spans(
    source: bytes,
    root: dict[str, Any],
    start: int,
    end: int,
    replacement: bytes,
) -> bytes:
    """Apply a source-authentic token replacement and adjust later spans."""
    require(0 <= start < end <= len(source), "replacement bounds are invalid")
    delta = len(replacement) - (end - start)
    updated = source[:start] + replacement + source[end:]

    def shift_pair(value: Any) -> None:
        if isinstance(value, list) and len(value) == 2 and all(isinstance(item, int) for item in value):
            value[0] = value[0] + delta if value[0] >= end else value[0]
            value[1] = value[1] + delta if value[1] >= end else value[1]

    def visit(node: dict[str, Any]) -> None:
        for key in ("span", "name_span", "end_span", "header_span"):
            if key in node:
                shift_pair(node[key])
        for parameter in node.get("block_parameters", []):
            if isinstance(parameter, dict):
                shift_pair(parameter.get("name_span"))
        for child in node.get("children", []):
            visit(child)

    visit(root)
    return updated


def _retype_leaf(node: dict[str, Any], kind: str) -> None:
    for key in ("name", "value", "call_form", "name_span", "end_span", "integer_literal", "visibility", "header_span", "block_parameters"):
        node.pop(key, None)
    node["kind"] = kind
    node["children"] = []


def _mutate_identifier_leaf_to_transfer(
    root: dict[str, Any],
    source: bytes,
    *,
    old: bytes,
    at: int,
    allow_implicit_call: bool = False,
) -> dict[str, Any]:
    mutated = copy.deepcopy(root)
    node = _one(
        list(_walk_raw(mutated)),
        lambda candidate: candidate.get("kind") in ({"Var", "BoolLiteral", "Call"} if allow_implicit_call else {"Var", "BoolLiteral"})
        and candidate.get("span") == [at, at + len(old)]
        and (candidate.get("kind") != "Call" or (candidate.get("call_form") == "Implicit" and candidate.get("name") == old.decode("ascii") and not candidate.get("children")))
        and source[at:at + len(old)] == old,
        f"source-owned leaf for {old!r}",
    )
    for key in ("name", "value", "call_form", "name_span", "end_span", "integer_literal", "visibility", "header_span", "block_parameters"):
        node.pop(key, None)
    node["kind"] = "Next"
    node["children"] = []
    return mutated


def _dynamic_fixture_source(
    runner: Any,
    run_root: Path,
    env: dict[str, str],
    label: str,
    source_text: str,
    *,
    ast_schema: str = AST_SCHEMA,
) -> tuple[bytes, dict[str, Any], dict[str, Any]]:
    source = source_text.encode("utf-8")
    fixture_path = run_root / f"{label}.fixture.json"
    wire_path = run_root / f"{label}.candidate.json"
    _write_json_once(fixture_path, {"source": source_text, "source_sha256": _sha256(source)})
    wire = _emit_wire(
        runner,
        fixture_path,
        wire_path,
        ast_schema=ast_schema,
        env=env,
        run_root=run_root,
        label=label,
    )
    row, root = _candidate_row(wire, _sha256(source))
    return source, wire, root


def _ownership_controls(normalizer: Any, runner: Any, run_root: Path, env: dict[str, str]) -> list[dict[str, Any]]:
    results: list[dict[str, Any]] = []

    while_source, while_wire, while_root = _dynamic_fixture_source(
        runner,
        run_root,
        env,
        "while-body-positive",
        "class BreakNextWhileProjection\n"
        "  def self.run : Int32\n"
        "    while true\n"
        "      break\n"
        "    end\n"
        "    0\n"
        "  end\n"
        "end\n",
    )
    while_plan = normalizer.SourceSpanProjector(while_source, **_selectors()).project(while_root)
    results.append({
        "label": "typed owner-static While body transfer positive",
        "category": "positive-projector",
        "node_count": while_wire["cases"][0]["tree"]["node_count"],
        "ast_root": while_plan["ast"].get("kind"),
    })

    self_callback_source, self_callback_wire, self_callback_root = _dynamic_fixture_source(
        runner,
        run_root,
        env,
        "typed-self-callback-positive",
        "class BreakNextSelfCallbackProjection\n"
        "  def self.inspect(spelling : String) : Int32\n"
        "    spelling.each_byte do |byte|\n"
        "      next if byte == 95\n"
        "    end\n"
        "    0\n"
        "  end\n"
        "end\n",
        ast_schema="call-block-params-v1",
    )
    self_callback_plan = normalizer.SourceSpanProjector(
        self_callback_source,
        **_selectors(callback=True),
    ).project(self_callback_root)
    self_callback_transfers = [
        node for node in _walk_raw(self_callback_root) if node.get("kind") in {"Break", "Next"}
    ]
    require(
        len(self_callback_transfers) == 1
        and self_callback_plan["ast"].get("kind") == "Crystal::ClassDef",
        "typed self callback transfer did not project through its authenticated owner",
    )
    results.append({
        "label": "typed self callback-body transfer positive",
        "category": "positive-projector",
        "node_count": self_callback_wire["cases"][0]["tree"]["node_count"],
        "ast_root": self_callback_plan["ast"].get("kind"),
    })

    authentic_break = _one(list(_walk_raw(while_root)), lambda node: node.get("kind") == "Break", "While-body Break")
    break_ref = authentic_break.get("ref")
    break_start, break_end = authentic_break["span"]
    require(while_source[break_start:break_end] == b"break", "While-body Break is not source-authentic")
    for forbidden_kind, replacement in (("Return", b"return"), ("Rescue", b"rescue")):
        forbidden_root = copy.deepcopy(while_root)
        forbidden_node = _one(
            list(_walk_raw(forbidden_root)),
            lambda node: node.get("ref") == break_ref,
            f"mutated While-body {forbidden_kind}",
        )
        forbidden_source = _replace_source_region_and_shift_spans(
            while_source,
            forbidden_root,
            break_start,
            break_end,
            replacement,
        )
        _retype_leaf(forbidden_node, forbidden_kind)
        message = _expect_refusal(
            normalizer,
            forbidden_source,
            forbidden_root,
            label=f"preserved While-body {forbidden_kind} refusal",
            expected=(f"{forbidden_kind} inside a method While body",),
        )
        results.append({
            "label": f"preserved While-body {forbidden_kind} refusal",
            "category": "while-refusal-preserved",
            "message": message,
        })

    condition_source = bytearray(while_source)
    condition_offset = bytes(condition_source).index(b"while true") + len(b"while ")
    condition_source[condition_offset:condition_offset + 4] = b"next"
    condition_root = _mutate_identifier_leaf_to_transfer(
        while_root,
        while_source,
        old=b"true",
        at=condition_offset,
    )
    error_type, message = _expect_typed_projection_refusal(
        normalizer,
        bytes(condition_source),
        condition_root,
        label="Break/Next in While condition",
        expected=("source-authenticated method",),
    )
    results.append({"label": "Break/Next in While condition", "category": "statement-ownership", "error_type": error_type, "message": message})

    self_source, self_wire, self_root = _dynamic_fixture_source(
        runner,
        run_root,
        env,
        "bare-direct-self-owner-negative",
        "class BreakNextDirectSelfProjection\n"
        "  def self.run : Bool\n"
        "    true\n"
        "  end\n"
        "end\n",
    )
    self_offset = self_source.index(b"true")
    self_mutant_source = bytearray(self_source)
    self_mutant_source[self_offset:self_offset + 4] = b"next"
    self_mutant_root = _mutate_identifier_leaf_to_transfer(self_root, self_source, old=b"true", at=self_offset)
    error_type, message = _expect_typed_projection_refusal(
        normalizer,
        bytes(self_mutant_source),
        self_mutant_root,
        label="bare direct-self transfer root",
        expected=("source-authenticated method",),
    )
    results.append({"label": "bare direct-self transfer root", "category": "statement-ownership", "error_type": error_type, "message": message})

    callback_fixture, _callback_wire, callback_root = (None, None, None)
    # The authenticated Pin callback fixture already contains a source-owned
    # `byte == 95` condition under an admitted CallWithBlock body.
    callback_fixture_path = FIXTURE_DIRECTORY / "break_next_callback_not.json"
    callback_fixture = _load_json(callback_fixture_path, "callback Pin fixture")
    callback_source = callback_fixture["source"].encode("utf-8")
    callback_wire_path = run_root / "break_next_callback_not.candidate.json"
    callback_wire = _load_json(callback_wire_path, "candidate callback wire")
    _callback_row, callback_root = _candidate_row(callback_wire, callback_fixture["source_sha256"])
    condition_offset = callback_source.index(b"byte == 95")
    callback_source_mutant = bytearray(callback_source)
    callback_source_mutant[condition_offset:condition_offset + 4] = b"next"
    callback_root_mutant = _mutate_identifier_leaf_to_transfer(callback_root, callback_source, old=b"byte", at=condition_offset)
    error_type, message = _expect_typed_projection_refusal(
        normalizer,
        bytes(callback_source_mutant),
        callback_root_mutant,
        label="callback body transfer injected into If condition",
        expected=("source-authenticated method",),
        callback=True,
    )
    results.append({"label": "callback body transfer injected into If condition", "category": "statement-ownership", "error_type": error_type, "message": message})

    callback_argument_source_text = (
        "class BreakNextCallbackArgumentProjection\n"
        "  def inspect(spelling : String)\n"
        "    !spelling.each_byte(byte) do |byte|\n"
        "      next if byte == 95\n"
        "    end\n"
        "    true\n"
        "  end\n"
        "end\n"
    )
    callback_argument_source, callback_argument_wire, callback_argument_root = _dynamic_fixture_source(
        runner,
        run_root,
        env,
        "callback-argument-negative",
        callback_argument_source_text,
        ast_schema="call-block-params-v1",
    )
    callback_call_marker = b"each_byte(byte)"
    callback_call_start = callback_argument_source.index(callback_call_marker)
    argument_offset = callback_call_start + len(b"each_byte(")
    callback_argument_source_mutant = bytearray(callback_argument_source)
    callback_argument_source_mutant[argument_offset:argument_offset + 4] = b"next"
    callback_argument_root_mutant = _mutate_identifier_leaf_to_transfer(
        callback_argument_root,
        callback_argument_source,
        old=b"byte",
        at=argument_offset,
        allow_implicit_call=True,
    )
    error_type, message = _expect_typed_projection_refusal(
        normalizer,
        bytes(callback_argument_source_mutant),
        callback_argument_root_mutant,
        label="transfer injected into callback host argument",
        expected=("source-authenticated method",),
        callback=True,
    )
    results.append({"label": "transfer injected into callback host argument", "category": "statement-ownership", "error_type": error_type, "message": message})

    return results


def _selector_refusals(normalizer: Any, candidate_path: Path, fixture_path: Path) -> list[dict[str, str]]:
    results: list[dict[str, str]] = []
    baseline = {
        "profile": "source-span",
        "def_field_schema": DEF_SCHEMA,
        "ast_field_schema": AST_SCHEMA,
    }
    try:
        normalizer.compare_files(candidate_path, fixture_path, **baseline)
    except normalizer.ProjectionError as error:
        results.append({"label": "legacy tuple omits explicit Break/Next selector", "message": str(error)})
    else:
        raise CheckError("legacy full-AST tuple silently admitted Break/Next without the explicit selector")

    wrong = dict(baseline, loop_transfer_schema="loop-transfer-full-ast-v0")
    try:
        normalizer.compare_files(candidate_path, fixture_path, **wrong)
    except normalizer.ProjectionError as error:
        require("loop" in str(error).casefold() or "transfer" in str(error).casefold(), f"wrong transfer selector refused for unrelated reason: {error}")
        results.append({"label": "unknown transfer selector", "message": str(error)})
    else:
        raise CheckError("unknown Break/Next selector was accepted")

    incompatible = dict(baseline, ast_field_schema="generic-types-v1", loop_transfer_schema=TRANSFER_SCHEMA)
    try:
        normalizer.compare_files(candidate_path, fixture_path, **incompatible)
    except normalizer.ProjectionError as error:
        require("transfer" in str(error).casefold() or "schema" in str(error).casefold(), f"incompatible selector tuple refused for unrelated reason: {error}")
        results.append({"label": "incompatible transfer schema tuple", "message": str(error)})
    else:
        raise CheckError("incompatible Break/Next schema tuple was accepted")
    return results


def _plan_cleanup_control(
    normalizer: Any,
    fixture_wires: dict[str, tuple[dict[str, Any], dict[str, Any], dict[str, Any]]],
) -> list[dict[str, Any]]:
    fixture, _wire, root = fixture_wires["break_next_zero"]
    source = fixture["source"].encode("utf-8")
    transfer = _one(
        list(_walk_raw(root)),
        lambda node: node.get("kind") in {"Break", "Next"},
        "transfer for grant-cleanup control",
    )
    projector = normalizer.SourceSpanProjector(source, **_selectors())
    projector.project(root)

    def require_no_saved_grant(label: str) -> str:
        # Reuse the authentic object while clearing only the unrelated arena
        # ref accounting, so a duplicate-ref refusal cannot mask a stale
        # transfer grant.
        projector.seen_refs.clear()
        try:
            projector.emit(transfer, context="method-statement")
        except normalizer.ProjectionError as error:
            message = str(error)
            folded = message.casefold()
            require(
                transfer["kind"].casefold() in folded
                and any(fragment in folded for fragment in ("plan", "ownership", "complete-root", "grant", "owner selector")),
                f"{label} refused outside the transfer ownership seam: {message}",
            )
            return message
        raise CheckError(f"{label} unexpectedly reused a completed or failed projection grant")

    rows = [{
        "label": "direct emit after successful complete-root projection",
        "category": "plan-cleanup",
        "message": require_no_saved_grant("direct emit after successful projection"),
    }]

    malformed_root = copy.deepcopy(root)
    malformed_transfer = _one(
        list(_walk_raw(malformed_root)),
        lambda node: node.get("kind") == transfer["kind"],
        "transfer for rejected project",
    )
    malformed_transfer["unmeasured_payload"] = True
    try:
        projector.project(malformed_root)
    except normalizer.ProjectionError as error:
        message = str(error)
        folded = message.casefold()
        require(
            any(fragment in folded for fragment in ("unmeasured", "metadata", "transfer", "shape")),
            f"rejected-project control failed outside the intended transfer shape seam: {message}",
        )
        rows.append({
            "label": "source-authentic malformed projection refuses",
            "category": "plan-cleanup-trigger",
            "message": message,
        })
    else:
        raise CheckError("source-authentic malformed transfer project unexpectedly succeeded")

    rows.append({
        "label": "direct emit after rejected complete-root projection",
        "category": "plan-cleanup",
        "message": require_no_saved_grant("direct emit after rejected projection"),
    })
    return rows


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--label", default="verify-01")
    parser.add_argument("--repo", type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument("--output-root", type=Path, default=DEFAULT_OUTPUT_ROOT)
    args = parser.parse_args()
    global REPOSITORY, WIRE_PATH, CRYSTAL_ROOT, CRYSTAL_BIN
    REPOSITORY = args.repo.resolve(strict=True)
    WIRE_PATH = REPOSITORY / "tools/candidate/source_span_candidate_wire.cr"
    CRYSTAL_ROOT = REPOSITORY / ".cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source"
    CRYSTAL_BIN = CRYSTAL_ROOT / ".build/crystal"
    require(re.fullmatch(r"[a-z0-9][a-z0-9-]{0,31}", args.label) is not None, "run label must be short lowercase ASCII")
    require(REPOSITORY.is_dir() and not REPOSITORY.is_symlink(), "repository root must be a real directory")
    require(not args.output_root.exists() or not args.output_root.is_symlink(), "output root must not be a symlink")
    runs_root = args.output_root.resolve()
    runs_root.mkdir(mode=0o700, parents=True, exist_ok=True)
    require(not runs_root.is_symlink() and runs_root.is_dir(), "output root must be a real directory")
    run_root = runs_root / f"break-next-projection-{args.label}"
    run_root.mkdir(mode=0o700, exist_ok=False)
    record_path = run_root / "record.json"
    record: dict[str, Any] = {
        "schema": "adamas-v2-break-next-full-ast-check/v1",
        "label": args.label,
        "repository": str(REPOSITORY),
        "private_workspace": str(PRIVATE_ROOT),
        "pin_commit": PIN_COMMIT,
        "expected_pin_compiler_sha256": PIN_COMPILER_SHA256,
        "run_root": str(run_root),
        "status": "running",
    }
    try:
        before = _input_snapshot()
        record["inputs_before"] = before
        normalizer = _load_normalizer()
        runner = _load_bounded_runner()
        env = _crystal_env(run_root)
        fixture_wires: dict[str, tuple[dict[str, Any], dict[str, Any], dict[str, Any]]] = {}
        full_ast_rows: list[dict[str, Any]] = []
        for name in FIXTURE_NAMES:
            fixture_path, fixture = _fixture(name)
            output_path = run_root / f"{name}.candidate.json"
            positional_ast_schema = "call-block-params-v1" if name == "break_next_callback_not" else AST_SCHEMA
            wire = _emit_wire(
                runner,
                fixture_path,
                output_path,
                ast_schema=positional_ast_schema,
                env=env,
                run_root=run_root,
                label=name,
            )
            _row, root = _candidate_row(wire, fixture["source_sha256"])
            comparison = _compare(normalizer, output_path, fixture_path, callback=name == "break_next_callback_not")
            transfers = [node for node in _walk_raw(root) if node.get("kind") in {"Break", "Next"}]
            require(len(transfers) == 1, f"{name} must contain exactly one candidate Break/Next node")
            helper = _load_module(TRANSFER_HELPER_PATH, "_adamas_break_next_projection_plan")
            plan = helper.build_break_next_projection_plan(fixture["source"].encode("utf-8"), root)
            require(plan.allows(transfers[0]), f"{name} transfer did not receive its source-authentic ownership proof")
            full_ast_rows.append({
                "fixture": name,
                "pin_node_count": comparison["projected_node_count"],
                "candidate_node_count": wire["cases"][0]["tree"]["node_count"],
                "transfer_kind": transfers[0]["kind"],
                "transfer_ref": transfers[0]["ref"],
                "candidate_sha256": _sha256(output_path.read_bytes()),
                "candidate_bytes": output_path.stat().st_size,
            })
            fixture_wires[name] = fixture, wire, root
        record["full_ast_comparisons"] = full_ast_rows

        mutant_rows = _transfer_mutants(normalizer, fixture_wires)
        record["transfer_mutants"] = mutant_rows
        ownership_rows = _ownership_controls(normalizer, runner, run_root, env)
        record["ownership_controls"] = ownership_rows
        pin_schema_rows = _pin_schema_controls(normalizer, fixture_wires)
        record["pin_schema_controls"] = pin_schema_rows
        selector_rows = _selector_refusals(
            normalizer,
            run_root / "break_next_zero.candidate.json",
            FIXTURE_DIRECTORY / "break_next_zero.json",
        )
        record["selector_refusals"] = selector_rows
        plan_cleanup_rows = _plan_cleanup_control(normalizer, fixture_wires)
        record["plan_cleanup_controls"] = plan_cleanup_rows
        after = _input_snapshot()
        record["inputs_after"] = after
        require(before == after, "one or more authenticated checker inputs changed during execution")
        record["status"] = "PASS"
        record["summary"] = {
            "pin_full_ast_fixtures": len(full_ast_rows),
            "pin_ast_nodes": sum(row["pin_node_count"] for row in full_ast_rows),
            "source_authentic_transfer_mutants_refused": len(mutant_rows),
            "ownership_controls": len(ownership_rows),
            "pin_schema_controls": len(pin_schema_rows),
            "selector_refusals": len(selector_rows),
            "plan_cleanup_controls": len(plan_cleanup_rows),
        }
    except BaseException as error:
        record["status"] = "FAIL"
        record["error_type"] = type(error).__name__
        record["error"] = str(error)
        try:
            record.setdefault("inputs_after", _input_snapshot())
        except BaseException as post_error:
            record["postflight_error"] = f"{type(post_error).__name__}: {post_error}"
        raise
    finally:
        _write_json_once(record_path, record)
    print(f"{record['status']} Break/Next full-AST projection: {record.get('summary', {})}")
    print(f"record={record_path} sha256={_sha256_file(record_path)} bytes={record_path.stat().st_size}")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (CheckError, OSError, subprocess.SubprocessError, KeyError, TypeError, ValueError) as error:
        print(f"Break/Next projection check failed: {error}", file=sys.stderr)
        raise SystemExit(1)
