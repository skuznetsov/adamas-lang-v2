#!/usr/bin/env python3
"""Pinned full-AST and scope-boundary controls for method-level While."""

from __future__ import annotations

import copy
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
WIRE_PATH = ROOT / "tools/candidate/source_span_candidate_wire.cr"
FIXTURE_DIRECTORY = ROOT / "spec/frontend/fixtures/parser_source_span_full_file"
CRYSTAL_ROOT = ROOT / ".cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source"
CRYSTAL_BIN = CRYSTAL_ROOT / ".build/crystal"
FIXTURE_NAMES = (
    "method_while_finite",
    "method_while_nested",
    "method_while_semicolon",
)
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"


class CheckError(ValueError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckError(message)


def _load_normalizer() -> Any:
    name = "_adamas_method_while_projection_checker_normalizer"
    module = sys.modules.get(name)
    if module is not None:
        return module
    spec = importlib.util.spec_from_file_location(name, NORMALIZER_PATH)
    if spec is None or spec.loader is None:
        raise CheckError("cannot load the source-span pin normalizer")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(name, None)
        raise
    return module


def _walk_candidate(node: Any):
    if isinstance(node, dict):
        yield node
        for child in node.get("children", []):
            if isinstance(child, dict):
                yield from _walk_candidate(child)


def _walk_ast(node: Any):
    if isinstance(node, dict):
        yield node
        for child in node.get("children", []):
            if isinstance(child, dict):
                yield from _walk_ast(child.get("node"))


def _find_one(nodes: list[dict[str, Any]], kind: str, label: str) -> dict[str, Any]:
    matches = [node for node in nodes if node.get("kind") == kind]
    if not matches:
        raise CheckError(f"{label} has no {kind} node")
    return matches[0]


def _load_fixture(path: Path) -> dict[str, Any]:
    try:
        fixture = json.loads(path.read_text())
    except (OSError, json.JSONDecodeError) as error:
        raise CheckError(f"cannot load frozen fixture {path.name}: {error}") from error
    if not isinstance(fixture, dict):
        raise CheckError(f"fixture {path.name} is not an object")
    return fixture


def _crystal_env(tmp_root: Path) -> dict[str, str]:
    if not CRYSTAL_BIN.is_file() or not os.access(CRYSTAL_BIN, os.X_OK):
        raise CheckError(f"pinned Crystal executable is unavailable: {CRYSTAL_BIN}")
    pinned_src = CRYSTAL_ROOT / "src"
    pinned_lib = CRYSTAL_ROOT / "lib"
    if not pinned_src.is_dir() or not pinned_lib.is_dir():
        raise CheckError(f"pinned Crystal source libraries are unavailable: {pinned_lib}, {pinned_src}")
    cache = tmp_root / "method-while-crystal-cache"
    cache.mkdir(parents=True, exist_ok=True)
    env = os.environ.copy()
    env["TMPDIR"] = str(tmp_root)
    env["CRYSTAL_CACHE_DIR"] = str(cache)
    env["CRYSTAL_PATH"] = os.pathsep.join((str(ROOT / "src"), str(pinned_lib), str(pinned_src)))
    env["SDKROOT"] = "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
    env["DEVELOPER_DIR"] = "/Library/Developer/CommandLineTools"
    return env


def _emit_wire(
    fixture_path: Path,
    output_path: Path,
    *,
    env: dict[str, str],
    ast_schema: str = AST_SCHEMA,
) -> tuple[dict[str, Any], str]:
    completed = subprocess.run(
        [str(CRYSTAL_BIN), "run", str(WIRE_PATH), "--", str(fixture_path), str(output_path), ast_schema],
        cwd=ROOT,
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        timeout=120,
        check=False,
    )
    if completed.returncode != 0:
        raise CheckError(
            f"pinned candidate wire failed for {fixture_path.name}: "
            f"exit={completed.returncode}; stderr={completed.stderr[-2000:]}"
        )
    try:
        wire = json.loads(output_path.read_text())
    except (OSError, json.JSONDecodeError) as error:
        raise CheckError(f"candidate wire output is invalid for {fixture_path.name}: {error}") from error
    require(isinstance(wire, dict), "candidate wire root must be an object")
    return wire, completed.stdout.strip()


def _compare(
    normalizer: Any,
    candidate_path: Path,
    fixture_path: Path,
) -> dict[str, Any]:
    return normalizer.compare_files(
        candidate_path,
        fixture_path,
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
    )


def _project(
    normalizer: Any,
    fixture: dict[str, Any],
    wire: dict[str, Any],
) -> dict[str, Any]:
    rows = wire.get("cases")
    require(isinstance(rows, list) and len(rows) == 1, "candidate wire must contain one source-span row")
    row = rows[0]
    require(isinstance(row, dict) and row.get("status") == "Complete", "candidate row must be Complete")
    tree = row.get("tree")
    require(isinstance(tree, dict) and isinstance(tree.get("root"), dict), "candidate row has no source tree")
    projector = normalizer.SourceSpanProjector(
        fixture["source"].encode("utf-8"),
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
    )
    return projector.project(tree["root"])


def _expect_projection_rejection(
    normalizer: Any,
    source: bytes,
    raw: dict[str, Any],
    *,
    label: str,
    context: str,
    while_statement_scope: bool,
    contains: str | None = None,
) -> None:
    kwargs: dict[str, Any] = {
        "def_field_schema": DEF_SCHEMA,
        "ast_field_schema": AST_SCHEMA,
    }
    projector = normalizer.SourceSpanProjector(source, **kwargs)
    try:
        projector.emit(
            copy.deepcopy(raw),
            context=context,
            while_statement_scope=while_statement_scope,
        )
    except normalizer.ProjectionError as error:
        if contains is not None and contains not in str(error):
            raise CheckError(f"{label} refused for an unexpected reason: {error}") from error
        return
    raise CheckError(f"negative control was accepted: {label}")


def _full_ast_mutations(normalizer: Any, fixture: dict[str, Any], wire: dict[str, Any]) -> int:
    result = _project(normalizer, fixture, wire)
    projected = result["ast"]
    expected = fixture["pin"]["ast"]
    require(normalizer.first_difference(projected, expected) is None, "baseline projected AST differs from pinned AST")
    while_node = _find_one(list(_walk_ast(projected)), "Crystal::While", "projected AST")

    wrong_span = copy.deepcopy(projected)
    mutated_while = _find_one(list(_walk_ast(wrong_span)), "Crystal::While", "mutated AST")
    require(mutated_while["location"] is not None, "projected While must have a full source location")
    mutated_while["location"]["byte_offset"] += 1
    require(
        normalizer.first_difference(wrong_span, expected) is not None,
        "full-AST comparison accepted a forged While start location",
    )

    swapped_children = copy.deepcopy(projected)
    mutated_while = _find_one(list(_walk_ast(swapped_children)), "Crystal::While", "mutated AST")
    require([child["edge"] for child in mutated_while["children"]] == ["cond", "body"], "While edge order changed")
    mutated_while["children"][0], mutated_while["children"][1] = (
        mutated_while["children"][1], mutated_while["children"][0]
    )
    require(
        normalizer.first_difference(swapped_children, expected) is not None,
        "full-AST comparison accepted swapped While condition/body ownership",
    )

    extra_field = copy.deepcopy(projected)
    mutated_while = _find_one(list(_walk_ast(extra_field)), "Crystal::While", "mutated AST")
    mutated_while["fields"]["unmeasured"] = True
    require(
        normalizer.first_difference(extra_field, expected) is not None,
        "full-AST comparison accepted an extra While field",
    )
    return 3


def _scope_controls(normalizer: Any, fixtures: dict[str, tuple[dict[str, Any], dict[str, Any]]]) -> int:
    nested_fixture, nested_wire = fixtures["method_while_nested"]
    source = nested_fixture["source"].encode("utf-8")
    raw_nodes = list(_walk_candidate(nested_wire["cases"][0]["tree"]["root"]))
    loops = [node for node in raw_nodes if node.get("kind") == "While"]
    require(len(loops) == 2, "nested fixture must provide two source-owned candidate While nodes")
    while_node = loops[1]
    _expect_projection_rejection(
        normalizer,
        source,
        while_node,
        label="While without the method-statement grant",
        context="expression",
        while_statement_scope=False,
        contains="narrow method-statement grant",
    )

    payload_mutant = copy.deepcopy(while_node)
    payload_mutant["value"] = "unmeasured"
    _expect_projection_rejection(
        normalizer,
        source,
        payload_mutant,
        label="While carrying unmeasured literal payload",
        context="expression",
        while_statement_scope=True,
        contains="exact two-child candidate shape",
    )
    metadata_mutant = copy.deepcopy(while_node)
    metadata_mutant["visibility"] = "Private"
    _expect_projection_rejection(
        normalizer,
        source,
        metadata_mutant,
        label="While carrying unrelated visibility metadata",
        context="expression",
        while_statement_scope=True,
        contains="exact two-child candidate shape",
    )

    direct_return = copy.deepcopy(while_node)
    direct_return_body = copy.deepcopy(direct_return["children"][1])
    direct_return_body["kind"] = "Return"
    direct_return_body["children"] = []
    direct_return["children"][1] = direct_return_body
    _expect_projection_rejection(
        normalizer,
        source,
        direct_return,
        label="Return directly inside a While body",
        context="expression",
        while_statement_scope=True,
        contains="Return inside a method While body",
    )

    nested_return = copy.deepcopy(while_node)
    nested_body = copy.deepcopy(nested_return["children"][1])
    require(
        isinstance(nested_body.get("children"), list) and nested_body["children"],
        "nested While body must provide a source-owned child for nested transfer control",
    )
    nested_if = copy.deepcopy(nested_body["children"][0])
    nested_if["kind"] = "If"
    nested_if["children"] = [{
        "kind": "Return",
        "span": list(nested_if["span"]),
        "children": [],
    }]
    nested_body["children"] = [nested_if]
    nested_return["children"][1] = nested_body
    _expect_projection_rejection(
        normalizer,
        source,
        nested_return,
        label="Return under nested control inside a While body",
        context="expression",
        while_statement_scope=True,
        contains="Return inside a method While body",
    )

    if_node = _find_one(raw_nodes, "If", "nested candidate wire")
    if_children = copy.deepcopy(if_node["children"])
    require(len(if_children) == 3, "nested candidate If must expose condition/then/else")
    condition_mutant = copy.deepcopy(if_node)
    condition_mutant["children"][0] = copy.deepcopy(while_node)
    _expect_projection_rejection(
        normalizer,
        source,
        condition_mutant,
        label="While injected into an If condition slot",
        context="expression",
        while_statement_scope=True,
        contains="narrow method-statement grant",
    )

    finite_fixture, finite_wire = fixtures["method_while_finite"]
    finite_nodes = list(_walk_candidate(finite_wire["cases"][0]["tree"]["root"]))
    assignment = next(
        node for node in finite_nodes
        if node.get("kind") == "Assign"
        and len(node.get("children", [])) == 2
        and node["children"][0].get("kind") == "Var"
    )
    rhs_mutant = copy.deepcopy(assignment)
    rhs_mutant["children"][1] = copy.deepcopy(
        next(node for node in finite_nodes if node.get("kind") == "While")
    )
    _expect_projection_rejection(
        normalizer,
        finite_fixture["source"].encode("utf-8"),
        rhs_mutant,
        label="While injected into an assignment RHS slot",
        context="method-statement",
        while_statement_scope=True,
        contains="narrow method-statement grant",
    )
    return 7


def _callback_scope_control(
    normalizer: Any,
    fixtures: dict[str, tuple[dict[str, Any], dict[str, Any]]],
) -> int:
    fixture, wire = fixtures["method_while_nested"]
    source = fixture["source"].encode("utf-8")
    while_node = _find_one(
        list(_walk_candidate(wire["cases"][0]["tree"]["root"])),
        "While",
        "callback scope control",
    )
    _expect_projection_rejection(
        normalizer,
        source,
        while_node,
        label="While in the call-block callback statement context",
        context="method-block-statement",
        while_statement_scope=False,
        contains="narrow method-statement grant",
    )
    _expect_projection_rejection(
        normalizer,
        source,
        while_node,
        label="method-statement grant cannot be used in a call-block callback context",
        context="method-block-statement",
        while_statement_scope=True,
        contains="narrow method-statement grant",
    )
    return 2


def main() -> int:
    tmp_root = Path(os.environ.get("TMPDIR", "/private/tmp")).resolve()
    tmp_root.mkdir(parents=True, exist_ok=True)
    normalizer = _load_normalizer()
    env = _crystal_env(tmp_root)
    total_pinned_nodes = 0
    fixture_wires: dict[str, tuple[dict[str, Any], dict[str, Any]]] = {}

    with tempfile.TemporaryDirectory(prefix="method-while-projection-", dir=tmp_root) as scratch:
        temp_root = Path(scratch)
        for name in FIXTURE_NAMES:
            fixture_path = FIXTURE_DIRECTORY / f"{name}.json"
            fixture = _load_fixture(fixture_path)
            candidate_path = temp_root / f"{name}.candidate.json"
            wire, signal = _emit_wire(fixture_path, candidate_path, env=env)
            result = _compare(normalizer, candidate_path, fixture_path)
            total_pinned_nodes += result["projected_node_count"]
            fixture_wires[name] = fixture, wire
            print(f"PASS full-ast {name}: {result['projected_node_count']} pinned nodes; {signal}")

        mutation_count = _full_ast_mutations(
            normalizer,
            *fixture_wires["method_while_nested"],
        )
        scope_count = _scope_controls(normalizer, fixture_wires)
        callback_count = _callback_scope_control(normalizer, fixture_wires)

    print(
        f"PASS method-while projection: {len(FIXTURE_NAMES)} pinned full-AST comparisons, "
        f"{total_pinned_nodes} projected nodes, {mutation_count} full-AST mutations, "
        f"{scope_count + callback_count} scope refusals"
    )
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (CheckError, OSError, subprocess.SubprocessError, KeyError, TypeError, ValueError) as error:
        print(f"method-while projection check failed: {error}", file=sys.stderr)
        raise SystemExit(1)
