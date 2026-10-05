#!/usr/bin/env python3
"""Check Generic IVar parser RED, pin projection, and selector boundaries.

This checker is Python-only. It consumes fixed candidate wires and durable pin
fixtures; it never launches Crystal. GREEN mode compares actual candidate ASTs
against all four pinned donors and applies narrowly scoped malformed-wire guards.
"""

from __future__ import annotations

import argparse
import copy
import hashlib
import importlib.util
import inspect
import json
from pathlib import Path
import sys
import tempfile
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
CORPUS_PATH = ROOT / "spec/frontend/fixtures/method_ivar_generic_parameter_status_cases.json"
FIXTURE_DIR = ROOT / "spec/frontend/fixtures/parser_source_span_method_ivar_generic_parameter_v1"
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"
OLD_IVAR_SCHEMA = "method-ivar-assignment-v1"
GENERIC_IVAR_SCHEMA = "method-ivar-generic-parameter-v1"
PIN_COMMIT = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
PIN_COMPILER_SHA256 = "a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6"

BASELINE_STATUS_SHA256 = "b67d652b11b7a2219b640229106b9d0702f859fde0cf673574b089d9727a7b97"
BASELINE_AST_SHA256 = "faa4598fd06558c9e71abaecd809281f86db5f6149a7e31716a03d5c1f0cd5ff"
CORPUS_SHA256 = "594f94d3b9415198d40915da00104be38e059ed2b20c00342c79238920597222"

# name -> (fixture filename, source SHA-256, pin file SHA-256, nodes, bytes)
PIN_BINDINGS = {
    "generic-ivar-nested-nullable-positive": (
        "nested_nullable_generic.json",
        "c89edaee5c2a2570fd4ad7d0e6c7b3d35b44c111fec9f58a05520964a656e540",
        "bfc2f9694eb980b86beefdab1b2bb3040532da548dc4ec429d137a6138e1924c",
        17,
        89,
    ),
    "path-and-nilable-default-preservation": (
        "path_and_nilable_defaults_preservation.json",
        "8dd02b48129d59b08884426e14a3a0f7b4eadcd604dba6ec31aa2ae0e4058325",
        "41975bc47aabb75d871cd50bb90b366fccbb6b2a295b2b23e03bfa8d90b276a2",
        19,
        124,
    ),
    "generic-ivar-direct-generic-root-supplement": (
        "direct_generic_root.json",
        "23a5bea71df7be0c8ac539618cf74ea109766682fd91856aa05d232f95a3dcb3",
        "95cb2ebde2bd3efd473b3339ca5d1ddb717589ee510a435977a885c6acf966c5",
        10,
        60,
    ),
    "generic-ivar-direct-noninitialize-method-supplement": (
        "direct_noninitialize_generic_parameter.json",
        "c8cd2223d792ba2a24555e211b5a161296ca4925b8a72b8790e592c4d8014ff7",
        "a19371c5f21ea32b7dfe7cbbff56d32017e9a748db42e27ac0a0e534a54b51b3",
        10,
        55,
    ),
}

AST_ROW_ORDER = [
    "generic-ivar-nested-nullable-positive",
    "path-and-nilable-default-preservation",
    "generic-ivar-direct-generic-root-supplement",
    "generic-ivar-direct-noninitialize-method-supplement",
]
GENERIC_RED_RANGES = {
    "generic-ivar-nested-nullable-positive": [53, 54],
    "generic-ivar-direct-generic-root-supplement": [41, 42],
    "generic-ivar-direct-noninitialize-method-supplement": [36, 37],
}


class CheckError(RuntimeError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckError(message)


def sha256_bytes(value: bytes) -> str:
    return hashlib.sha256(value).hexdigest()


def sha256_file(path: Path) -> str:
    return sha256_bytes(path.read_bytes())


def load_json(path: Path) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        raise CheckError(f"cannot read JSON {path}: {error}") from error


def load_normalizer() -> Any:
    spec = importlib.util.spec_from_file_location("generic_ivar_projection_normalizer", NORMALIZER_PATH)
    if spec is None or spec.loader is None:
        raise CheckError("cannot load SourceSpan normalizer")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(spec.name, None)
        raise
    return module


def load_corpus() -> tuple[dict[str, Any], dict[str, dict[str, Any]]]:
    require(sha256_file(CORPUS_PATH) == CORPUS_SHA256, "durable 18-row source corpus bytes changed")
    document = load_json(CORPUS_PATH)
    require(
        isinstance(document, dict)
        and document.get("schema") == 1
        and document.get("profile") == "method-ivar-generic-parameter-status-cases-v1"
        and document.get("case_count") == 18
        and document.get("aggregate_source_bytes") == 69612
        and document.get("source_encoding") == "ASCII",
        "durable corpus envelope or fixed bounds changed",
    )
    rows = document.get("cases")
    require(isinstance(rows, list) and len(rows) == 18, "durable corpus no longer has 18 ordered rows")
    indexed: dict[str, dict[str, Any]] = {}
    for index, row in enumerate(rows, start=1):
        require(isinstance(row, dict) and row.get("row") == index, f"durable source row {index} lost order")
        name = row.get("id")
        source = row.get("source")
        require(isinstance(name, str) and name not in indexed and isinstance(source, str),
                f"durable source row {index} has invalid identity or text")
        encoded = source.encode("ascii")
        require(len(encoded) == row.get("source_bytes"), f"durable source byte count changed: {name}")
        require(sha256_bytes(encoded) == row.get("source_sha256"), f"durable source digest changed: {name}")
        indexed[name] = row
    require(indexed["path-and-nilable-default-preservation"]["source_sha256"] ==
            PIN_BINDINGS["path-and-nilable-default-preservation"][1],
            "existing Path/Nilable default control diverged from its pin fixture")
    return document, indexed


def load_fixtures(normalizer: Any, sources: dict[str, dict[str, Any]]) -> dict[str, dict[str, Any]]:
    require(FIXTURE_DIR.is_dir() and not FIXTURE_DIR.is_symlink(), "pin fixture directory is missing or symlinked")
    paths = sorted(FIXTURE_DIR.glob("*.json"))
    require({path.name for path in paths} == {value[0] for value in PIN_BINDINGS.values()},
            "pin fixture inventory differs from the authenticated four-row set")
    result: dict[str, dict[str, Any]] = {}
    total_nodes = 0
    total_source_bytes = 0
    for name, (filename, source_sha, fixture_sha, node_count, source_bytes) in PIN_BINDINGS.items():
        path = FIXTURE_DIR / filename
        require(path.is_file() and not path.is_symlink(), f"pin fixture missing or symlinked: {filename}")
        require(sha256_file(path) == fixture_sha, f"authenticated pin fixture bytes changed: {filename}")
        fixture = load_json(path)
        require(
            isinstance(fixture, dict)
            and set(fixture) == {"schema", "profile", "source_sha256", "source", "pin"}
            and fixture.get("schema") == 1
            and fixture.get("profile") == "source-span"
            and fixture.get("source_sha256") == source_sha,
            f"pin fixture envelope or source identity changed: {filename}",
        )
        source = fixture.get("source")
        require(isinstance(source, str), f"pin fixture source is not text: {filename}")
        source_encoded = source.encode("ascii")
        require(len(source_encoded) == source_bytes, f"pin source byte count changed: {filename}")
        require(sources[name]["source"].encode("ascii") == source_encoded,
                f"pin fixture source differs from the frozen 18-row corpus: {filename}")
        require(sha256_bytes(source_encoded) == source_sha, f"pin fixture source hash is invalid: {filename}")
        pin = fixture.get("pin")
        require(
            isinstance(pin, dict)
            and set(pin) == {"commit", "compiler_sha256", "parse_mode", "parse_status", "root_kind", "node_count", "ast"}
            and pin.get("commit") == PIN_COMMIT
            and pin.get("compiler_sha256") == PIN_COMPILER_SHA256
            and pin.get("parse_mode") == "Normal"
            and pin.get("parse_status") == "accepted"
            and pin.get("root_kind") == "Crystal::ClassDef"
            and pin.get("node_count") == node_count
            and isinstance(pin.get("ast"), dict)
            and pin["ast"].get("kind") == "Crystal::ClassDef",
            f"pin AST lineage/count changed: {filename}",
        )
        try:
            normalizer.validate_fixture_profile(
                fixture["profile"],
                def_field_schema=DEF_SCHEMA,
                ast_field_schema=AST_SCHEMA,
                property_schema=None,
                method_ivar_assignment_schema=OLD_IVAR_SCHEMA,
            )
            normalizer.SourceSpanProjector.validate_pin_def_field_schema(pin["ast"], DEF_SCHEMA)
            normalizer.SourceSpanProjector.validate_pin_ast_field_schema(pin["ast"], AST_SCHEMA)
        except normalizer.ProjectionError as error:
            raise CheckError(f"pin fixture violates existing field selectors: {filename}: {error}") from error
        result[name] = fixture
        total_nodes += node_count
        total_source_bytes += source_bytes
    require(total_nodes == 56 and total_source_bytes == 328, "authenticated pin AST census changed")
    return result


def check_api_green_contract(normalizer: Any) -> None:
    expected_parameter = "method_ivar_generic_parameter_schema"
    for label, callable_value in (
        ("compare_files", normalizer.compare_files),
        ("SourceSpanProjector", normalizer.SourceSpanProjector),
        ("validate_fixture_profile", normalizer.validate_fixture_profile),
    ):
        parameters = inspect.signature(callable_value).parameters
        require(expected_parameter in parameters, f"{label} omits the Generic IVar selector")
        names = list(parameters)
        require(names[-1] == expected_parameter, f"{label} selector is not the final optional API argument")
        require(parameters[expected_parameter].default is None,
                f"{label} selector does not default to omitted")
    source_text = NORMALIZER_PATH.read_text(encoding="utf-8")
    require('--method-ivar-generic-parameter-schema' in source_text,
            "normalizer CLI omits the Generic IVar selector")


def check_wire_envelope(path: Path, *, expected_sha256: str, label: str, expected_profile: str) -> dict[str, Any]:
    require(path.is_file() and not path.is_symlink(), f"{label} wire missing or symlinked: {path}")
    require(sha256_file(path) == expected_sha256, f"{label} baseline wire bytes changed")
    document = load_json(path)
    require(
        isinstance(document, dict)
        and document.get("schema") == 1
        and document.get("candidate") == "AdamasV2"
        and document.get("profile") == expected_profile
        and isinstance(document.get("cases"), list),
        f"{label} wire envelope changed",
    )
    return document


def check_status_wire(path: Path, corpus_rows: dict[str, dict[str, Any]]) -> dict[str, dict[str, Any]]:
    document = check_wire_envelope(
        path,
        expected_sha256=BASELINE_STATUS_SHA256,
        label="18-row status",
        expected_profile="generic-ivar-status-only-v2",
    )
    rows = document["cases"]
    expected_order = [row["id"] for row in load_json(CORPUS_PATH)["cases"]]
    require(len(rows) == 18, "baseline status wire does not have 18 rows")
    indexed: dict[str, dict[str, Any]] = {}
    complete = unsupported = rejected = 0
    for index, (row, expected_name) in enumerate(zip(rows, expected_order, strict=True), start=1):
        require(
            isinstance(row, dict)
            and set(row) == {"id", "source_sha256", "status", "first_diagnostic", "tree_present", "observer_error"}
            and row.get("id") == expected_name
            and expected_name not in indexed
            and row.get("source_sha256") == corpus_rows[expected_name]["source_sha256"],
            f"baseline status identity/order changed at row {index}",
        )
        corpus_row = corpus_rows[expected_name]
        expected_status = corpus_row.get("observed_baseline_candidate_status")
        expected_diagnostic = None
        if expected_status == "Unsupported":
            expected_diagnostic = {
                "code": corpus_row.get("observed_baseline_diagnostic_code"),
                "message": corpus_row.get("observed_baseline_diagnostic_message"),
                "range": corpus_row.get("observed_baseline_diagnostic_range"),
            }
        require(row.get("status") == expected_status, f"baseline status changed: {expected_name}")
        require(row.get("first_diagnostic") == expected_diagnostic, f"baseline diagnostic changed: {expected_name}")
        require(row.get("tree_present") is (expected_status == "Complete"),
                f"baseline tree-presence flag changed: {expected_name}")
        require(row.get("observer_error") is None, f"baseline row has an observer error: {expected_name}")
        if expected_status == "Complete":
            complete += 1
        elif expected_status == "Unsupported":
            unsupported += 1
        elif expected_status == "Rejected":
            rejected += 1
        else:
            raise CheckError(f"unrecognized baseline status for {expected_name}: {expected_status}")
        indexed[expected_name] = row
    require((complete, unsupported, rejected) == (1, 17, 0),
            f"baseline status census changed: {complete} Complete, {unsupported} Unsupported, {rejected} Rejected")
    return indexed


def check_ast_wire(
    path: Path,
    corpus_rows: dict[str, dict[str, Any]],
    status_rows: dict[str, dict[str, Any]],
) -> dict[str, dict[str, Any]]:
    document = check_wire_envelope(
        path,
        expected_sha256=BASELINE_AST_SHA256,
        label="four-row full-AST",
        expected_profile="generic-ivar-candidate-full-ast-v2",
    )
    rows = document["cases"]
    require([row.get("id") for row in rows] == AST_ROW_ORDER, "baseline full-AST row order changed")
    indexed: dict[str, dict[str, Any]] = {}
    complete = unsupported = 0
    for row in rows:
        name = row["id"]
        corpus = corpus_rows[name]
        require(row.get("source_sha256") == corpus["source_sha256"], f"full-AST source identity changed: {name}")
        require(row.get("status") == corpus.get("observed_baseline_candidate_status"),
                f"full-AST baseline status changed: {name}")
        require(row.get("observer_error") is None, f"full-AST observer failed: {name}")
        if row["status"] == "Complete":
            require(
                row.get("first_diagnostic") is None
                and row.get("tree_present") is True
                and isinstance(row.get("tree"), dict)
                and set(row["tree"]) == {"source_sha256", "node_count", "root"}
                and row["tree"].get("source_sha256") == corpus["source_sha256"]
                and type(row["tree"].get("node_count")) is int
                and isinstance(row["tree"].get("root"), dict),
                f"Complete full-AST row lacks a candidate-owned tree: {name}",
            )
            complete += 1
        else:
            require(
                row["status"] == "Unsupported"
                and row.get("tree_present") is False
                and row.get("tree") is None
                and row.get("first_diagnostic") == status_rows[name].get("first_diagnostic"),
                f"tree-free Unsupported full-AST row changed: {name}",
            )
            unsupported += 1
        indexed[name] = row
    require((complete, unsupported) == (1, 3),
            f"baseline full-AST census changed: {complete} Complete, {unsupported} Unsupported")
    for name, expected_range in GENERIC_RED_RANGES.items():
        diagnostic = indexed[name]["first_diagnostic"]
        source = corpus_rows[name]["source"].encode("ascii")
        require(
            diagnostic == {
                "code": "UnsupportedSyntax",
                "message": "generic type syntax is outside the parser slice",
                "range": expected_range,
            },
            f"Generic parser RED changed: {name}",
        )
        start, end = expected_range
        require(end == start + 1 and source[start:end] == b"(",
                f"Generic parser RED no longer anchors the type opener: {name}")
    return indexed


def run_expect_red(status_path: Path, ast_path: Path) -> None:
    normalizer = load_normalizer()
    _, corpus_rows = load_corpus()
    fixtures = load_fixtures(normalizer, corpus_rows)
    check_api_green_contract(normalizer)
    status_rows = check_status_wire(status_path, corpus_rows)
    ast_rows = check_ast_wire(ast_path, corpus_rows, status_rows)
    path_row = status_rows["path-and-nilable-default-preservation"]
    path_ast_row = ast_rows["path-and-nilable-default-preservation"]
    path_pin = fixtures["path-and-nilable-default-preservation"]["pin"]
    require(path_row["status"] == "Complete" and path_ast_row["status"] == "Complete",
            "existing Path/Nilable default parser control is no longer Complete")
    require(path_pin["node_count"] == 19 and path_ast_row["tree"]["node_count"] == 20,
            "Path/Nilable pin/candidate tree census changed")
    details = ", ".join(
        f"{name}=[{span[0]},{span[1]})"
        for name, span in GENERIC_RED_RANGES.items()
    )
    print(
        "generic IVar pre-implementation RED baseline authenticated: "
        "18 status rows 1 Complete/17 Unsupported/0 Rejected; "
        f"three Generic type-opener barriers {details}; "
        "explicit selector API is now present; "
        f"four exact pin donors 56 nodes/328 source bytes; "
        "existing Path/Nilable default parser control remains Complete "
        "(candidate full-AST row 20 refs; pin tree 19 nodes)"
    )


def raw_nodes(root: dict[str, Any]) -> list[dict[str, Any]]:
    result: list[dict[str, Any]] = []
    pending = [root]
    while pending:
        node = pending.pop()
        result.append(node)
        children = node.get("children")
        if isinstance(children, list):
            pending.extend(reversed([child for child in children if isinstance(child, dict)]))
    return result


def find_raw_node(root: dict[str, Any], kind: str) -> dict[str, Any]:
    matches = [node for node in raw_nodes(root) if node.get("kind") == kind]
    require(bool(matches), f"candidate donor contains no {kind} node")
    return matches[0]


def find_raw_parameter(root: dict[str, Any]) -> dict[str, Any]:
    matches = [node for node in raw_nodes(root) if node.get("kind") == "InstanceVariableParameter"]
    require(bool(matches), "candidate donor contains no InstanceVariableParameter")
    return matches[0]


def expect_projection_reject(
    normalizer: Any,
    source: bytes,
    root: dict[str, Any],
    *,
    expected: str,
    label: str,
    context: str = "root",
    selector: str | None = GENERIC_IVAR_SCHEMA,
) -> None:
    projector = normalizer.SourceSpanProjector(
        source,
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
        method_ivar_generic_parameter_schema=selector,
    )
    try:
        if context == "root":
            projector.project(root)
        else:
            projector.emit(root, context=context)
    except normalizer.ProjectionError as error:
        require(expected in str(error), f"{label} failed at another guard: {error}")
    else:
        raise CheckError(f"{label} malformed or unowned Generic IVar donor was accepted")


def read_candidate_status(path: Path, corpus_rows: dict[str, dict[str, Any]]) -> dict[str, dict[str, Any]]:
    require(path.is_file() and not path.is_symlink(), f"candidate status wire missing or symlinked: {path}")
    document = load_json(path)
    require(
        isinstance(document, dict)
        and document.get("schema") == 1
        and document.get("candidate") == "AdamasV2"
        and document.get("profile") == "generic-ivar-status-only-v2",
        "candidate status wire envelope/profile changed",
    )
    rows = document.get("cases")
    expected_order = [row["id"] for row in load_json(CORPUS_PATH)["cases"]]
    require(isinstance(rows, list) and len(rows) == 18,
            "candidate status wire must preserve all 18 frozen ordered sources")
    indexed: dict[str, dict[str, Any]] = {}
    complete = unsupported = 0
    production_ids = {name for name in expected_order if name.startswith("production-")}
    require(len(production_ids) == 7, "fixed production barrier roster changed")
    positive_ids = set(AST_ROW_ORDER)
    preserved_ids = {
        name for name in expected_order
        if corpus_rows[name].get("classification") == "preserve-unsupported"
    }
    for index, (row, expected_name) in enumerate(zip(rows, expected_order, strict=True), start=1):
        corpus_row = corpus_rows[expected_name]
        source_size = len(corpus_row["source"].encode("ascii"))
        require(
            isinstance(row, dict)
            and set(row) == {"id", "source_sha256", "status", "first_diagnostic", "tree_present", "observer_error"}
            and row.get("id") == expected_name
            and expected_name not in indexed
            and row.get("source_sha256") == corpus_row["source_sha256"]
            and row.get("status") in {"Complete", "Unsupported"}
            and row.get("observer_error") is None,
            f"candidate status identity/order changed at row {index}",
        )
        if row["status"] == "Complete":
            require(
                row.get("tree_present") is True and row.get("first_diagnostic") is None,
                f"Complete candidate status row is malformed: {expected_name}",
            )
            complete += 1
        else:
            diagnostic = row.get("first_diagnostic")
            require(
                row.get("tree_present") is False
                and isinstance(diagnostic, dict)
                and set(diagnostic) == {"code", "message", "range"}
                and isinstance(diagnostic.get("code"), str)
                and isinstance(diagnostic.get("message"), str)
                and isinstance(diagnostic.get("range"), list)
                and len(diagnostic["range"]) == 2
                and all(type(offset) is int for offset in diagnostic["range"])
                and 0 <= diagnostic["range"][0] < diagnostic["range"][1] <= source_size,
                f"tree-free candidate status diagnostic is malformed: {expected_name}",
            )
            unsupported += 1
            if expected_name in production_ids:
                baseline_range = corpus_row.get("observed_baseline_diagnostic_range")
                require(
                    isinstance(baseline_range, list)
                    and len(baseline_range) == 2
                    and diagnostic["code"] == "UnsupportedSyntax"
                    and diagnostic["range"][0] >= baseline_range[1],
                    f"production Generic barrier did not advance beyond its baseline opener: {expected_name}",
                )
        if expected_name in positive_ids:
            require(row["status"] == "Complete",
                    f"small positive Generic IVar row is not Complete: {expected_name}")
        if expected_name in preserved_ids:
            require(row["status"] == "Unsupported",
                    f"preserve-unsupported guard changed status: {expected_name}")
        indexed[expected_name] = row
    require(complete + unsupported == 18, "candidate status census omitted a fixed row")
    require(len(preserved_ids) == 7, "fixed preserve-unsupported roster changed")
    return indexed


def read_candidate_full_ast(path: Path, corpus_rows: dict[str, dict[str, Any]]) -> tuple[dict[str, Any], dict[str, dict[str, Any]]]:
    require(path.is_file() and not path.is_symlink(), f"candidate full-AST wire missing or symlinked: {path}")
    document = load_json(path)
    require(
        isinstance(document, dict)
        and document.get("schema") == 1
        and document.get("candidate") == "AdamasV2"
        and document.get("profile") == "generic-ivar-candidate-full-ast-v2",
        "candidate full-AST wire envelope/profile changed",
    )
    rows = document.get("cases")
    require(
        isinstance(rows, list)
        and [row.get("id") if isinstance(row, dict) else None for row in rows] == AST_ROW_ORDER,
        "candidate full-AST wire must contain exactly the four frozen selected rows in order",
    )
    indexed: dict[str, dict[str, Any]] = {}
    for row, expected_name in zip(rows, AST_ROW_ORDER, strict=True):
        require(
            set(row) == {"id", "source_sha256", "status", "first_diagnostic", "tree_present", "tree"}
            and row.get("source_sha256") == corpus_rows[expected_name]["source_sha256"]
            and row.get("status") == "Complete"
            and row.get("first_diagnostic") is None
            and row.get("tree_present") is True,
            f"selected Complete candidate full-AST row changed: {expected_name}",
        )
        tree = row.get("tree")
        require(
            isinstance(tree, dict)
            and set(tree) == {"source_sha256", "node_count", "root"}
            and tree.get("source_sha256") == row["source_sha256"]
            and type(tree.get("node_count")) is int
            and isinstance(tree.get("root"), dict),
            f"Complete candidate full-AST row is malformed: {expected_name}",
        )
        indexed[expected_name] = row
    return document, indexed


def single_row_candidate(document: dict[str, Any], row: dict[str, Any]) -> dict[str, Any]:
    temporary = copy.deepcopy(document)
    projected_row = copy.deepcopy(row)
    projected_row["name"] = "source-span"
    temporary["cases"] = [projected_row]
    return temporary


def project_green_row(
    normalizer: Any,
    document: dict[str, Any],
    row: dict[str, Any],
    fixture_path: Path,
    *,
    selector: str | None = GENERIC_IVAR_SCHEMA,
    old_assignment_selector: bool = False,
) -> dict[str, Any]:
    temporary = single_row_candidate(document, row)
    with tempfile.TemporaryDirectory(prefix="generic-ivar-projection-") as directory:
        candidate_path = Path(directory) / "candidate.json"
        candidate_path.write_text(json.dumps(temporary, separators=(",", ":")), encoding="utf-8")
        return normalizer.compare_files(
            candidate_path,
            fixture_path,
            def_field_schema=DEF_SCHEMA,
            ast_field_schema=AST_SCHEMA,
            method_ivar_generic_parameter_schema=selector,
            method_ivar_assignment_schema=OLD_IVAR_SCHEMA if old_assignment_selector else None,
        )


def validate_derived_assignments(result: dict[str, Any], raw_root: dict[str, Any], pin_ast: dict[str, Any]) -> int:
    parameters = [node for node in raw_nodes(raw_root) if node.get("kind") == "InstanceVariableParameter"]
    derived = result.get("derived")
    require(isinstance(derived, list) and len(derived) == len(parameters),
            "projection did not derive exactly one synthetic assignment per IVar parameter")
    pin_nodes = {node["id"]: node for node in pin_nodes_preorder(pin_ast)}
    for parameter, item in zip(parameters, derived, strict=True):
        name = parameter.get("name")
        name_span = parameter.get("name_span")
        require(
            isinstance(name, str)
            and isinstance(name_span, list)
            and len(name_span) == 2
            and item.get("kind") == "instance-variable-parameter-assignment"
            and item.get("parameter_ref") == parameter.get("ref")
            and item.get("authored_name_span") == name_span
            and item.get("byte_anchor") == name_span[0]
            and item.get("point_locations") is True,
            "derived assignment lost its source IVar parameter identity/anchor",
        )
        ids = item.get("pin_node_ids")
        require(isinstance(ids, dict) and set(ids) == {"assign", "instance_variable", "value_var"},
                "derived assignment omitted its pin-node links")
        assign = pin_nodes.get(ids["assign"])
        target = pin_nodes.get(ids["instance_variable"])
        value = pin_nodes.get(ids["value_var"])
        require(
            isinstance(assign, dict)
            and assign.get("kind") == "Crystal::Assign"
            and isinstance(target, dict)
            and target.get("kind") == "Crystal::InstanceVar"
            and target.get("fields", {}).get("name") == "@" + name
            and isinstance(value, dict)
            and value.get("kind") == "Crystal::Var"
            and value.get("fields", {}).get("name") == name,
            "synthetic IVar assignment does not bind the authored name to @name",
        )
    return len(derived)


def pin_nodes_preorder(root: dict[str, Any]) -> list[dict[str, Any]]:
    result: list[dict[str, Any]] = []
    pending = [root]
    while pending:
        node = pending.pop()
        result.append(node)
        children = node.get("children")
        if isinstance(children, list):
            pending.extend(reversed([
                item["node"] for item in children
                if isinstance(item, dict) and isinstance(item.get("node"), dict)
            ]))
    return result


def check_selector_combinations(normalizer: Any, source: bytes) -> None:
    normalizer.validate_fixture_profile(
        "source-span",
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
        property_schema=None,
        method_ivar_generic_parameter_schema=GENERIC_IVAR_SCHEMA,
    )
    invalid_constructors = [
        {"def_field_schema": "shared-types-v1", "ast_field_schema": AST_SCHEMA},
        {"def_field_schema": DEF_SCHEMA, "ast_field_schema": "call-block-full-ast-v1", "method_ivar_assignment_schema": OLD_IVAR_SCHEMA},
        {"def_field_schema": DEF_SCHEMA, "ast_field_schema": AST_SCHEMA, "property_schema": "property-nominal-v1"},
        {"def_field_schema": DEF_SCHEMA, "ast_field_schema": AST_SCHEMA, "nominal_constant_schema": "nominal-constant-v1", "property_schema": "property-nominal-v1"},
        {"def_field_schema": "shared-types-v1", "ast_field_schema": AST_SCHEMA, "union_type_schema": "union-type-v1"},
        {"def_field_schema": DEF_SCHEMA, "ast_field_schema": AST_SCHEMA, "case_schema": "case-when-full-ast-v1"},
        {"def_field_schema": DEF_SCHEMA, "ast_field_schema": AST_SCHEMA, "case_schema": "case-when-full-ast-v1", "case_control_schema": "case-when-control-full-ast-v1"},
    ]
    for index, options in enumerate(invalid_constructors, start=1):
        options["method_ivar_generic_parameter_schema"] = GENERIC_IVAR_SCHEMA
        expected_guard = (
            "method-ivar-assignment-v1 requires"
            if index == 2
            else "method-ivar-generic-parameter-v1 requires"
        )
        try:
            normalizer.SourceSpanProjector(source, **options)
        except normalizer.ProjectionError as error:
            require(expected_guard in str(error),
                    f"incompatible selector combination {index} failed at another guard: {error}")
        else:
            raise CheckError(f"incompatible selector combination {index} was accepted")
    try:
        normalizer.SourceSpanProjector(
            source,
            def_field_schema=DEF_SCHEMA,
            ast_field_schema=AST_SCHEMA,
            method_ivar_generic_parameter_schema="unreviewed-value",
        )
    except normalizer.ProjectionError as error:
        require("unknown method instance-variable Generic parameter" in str(error),
                f"unknown selector value failed at another guard: {error}")
    else:
        raise CheckError("unknown Generic IVar selector value was accepted")


def run_green(status_path: Path, candidate_path: Path) -> None:
    normalizer = load_normalizer()
    _, corpus_rows = load_corpus()
    fixtures = load_fixtures(normalizer, corpus_rows)
    check_api_green_contract(normalizer)
    status_rows = read_candidate_status(status_path, corpus_rows)
    candidate_document, candidate_rows = read_candidate_full_ast(candidate_path, corpus_rows)
    production_complete = sum(
        status_rows[name]["status"] == "Complete"
        for name in status_rows if name.startswith("production-")
    )
    production_unsupported = 7 - production_complete
    fixture_results: dict[str, dict[str, Any]] = {}
    total_pin_nodes = 0
    total_assignments = 0
    for name in AST_ROW_ORDER:
        row = candidate_rows[name]
        require(row["status"] == "Complete", f"new parser did not emit a Complete candidate AST: {name}")
        fixture_file = FIXTURE_DIR / PIN_BINDINGS[name][0]
        result = project_green_row(normalizer, candidate_document, row, fixture_file)
        raw_root = row["tree"]["root"]
        assignments = validate_derived_assignments(
            result,
            raw_root,
            fixtures[name]["pin"]["ast"],
        )
        fixture_results[name] = result
        total_pin_nodes += result["projected_node_count"]
        total_assignments += assignments
    require(total_pin_nodes == 56, f"projected Generic IVar fixture census changed: {total_pin_nodes} pin nodes")
    require(total_assignments == 5, f"synthetic assignment census changed: {total_assignments}")

    default_name = "path-and-nilable-default-preservation"
    default_fixture_path = FIXTURE_DIR / PIN_BINDINGS[default_name][0]
    default_row = candidate_rows[default_name]
    default_source = fixtures[default_name]["source"].encode("ascii")
    selected_ast = fixture_results[default_name]["ast"]
    omitted = project_green_row(
        normalizer,
        candidate_document,
        default_row,
        default_fixture_path,
        selector=None,
    )
    legacy_selector = project_green_row(
        normalizer,
        candidate_document,
        default_row,
        default_fixture_path,
        selector=None,
        old_assignment_selector=True,
    )
    require(selected_ast == omitted["ast"] == legacy_selector["ast"],
            "Path/Nilable IVar defaults changed under selector omission or the old schema path")
    check_selector_combinations(normalizer, default_source)

    generic_name = "generic-ivar-direct-generic-root-supplement"
    generic_fixture = fixtures[generic_name]
    generic_row = candidate_rows[generic_name]
    generic_root = generic_row["tree"]["root"]
    generic_source = generic_fixture["source"].encode("ascii")
    expect_projection_reject(
        normalizer, generic_source, generic_root,
        selector=None,
        expected="typed method parameter requires",
        label="omitted-selector Generic IVar denial",
    )

    method = find_raw_node(generic_root, "MethodDef")
    expect_projection_reject(
        normalizer, generic_source, method,
        context="visibility-method",
        expected="typed method parameter requires",
        label="visibility-method context denies Generic IVar parameters",
    )

    default_wire_row = candidate_rows[default_name]
    default_wire_root = default_wire_row["tree"]["root"]
    default_wrapper_donor = next(
        node for node in raw_nodes(default_wire_root)
        if node.get("kind") == "ParameterDefault"
    )
    default_mutants = [
        ("generic-ivar-direct-generic-root-supplement", "direct Generic restriction"),
        ("generic-ivar-nested-nullable-positive", "Nilable(Generic) restriction"),
    ]
    for name, label in default_mutants:
        source = fixtures[name]["source"].encode("ascii")
        forged_root = copy.deepcopy(candidate_rows[name]["tree"]["root"])
        parameter = find_raw_parameter(forged_root)
        parameter["children"].append(copy.deepcopy(default_wrapper_donor))
        expect_projection_reject(
            normalizer, source, forged_root,
            expected="Generic-containing instance-variable parameter restriction cannot have a default",
            label=f"{label} default denial",
        )

    argument_mutants = ["UnionType", "GroupedType", "SelfType"]
    for forbidden_kind in argument_mutants:
        forged_root = copy.deepcopy(generic_root)
        generic_type = find_raw_node(forged_root, "GenericType")
        require(len(generic_type.get("children", [])) >= 2,
                "Generic candidate donor no longer has an ordered type argument")
        generic_type["children"][1]["kind"] = forbidden_kind
        expect_projection_reject(
            normalizer,
            generic_source,
            forged_root,
            expected="GenericType is only admitted in an exact generic method or stored-owner type slot",
            label=f"Generic IVar {forbidden_kind} argument denial",
        )

    parameter_mutant = copy.deepcopy(generic_root)
    ivar_parameter = find_raw_parameter(parameter_mutant)
    ivar_parameter["name"] = "forged"
    expect_projection_reject(
        normalizer,
        generic_source,
        parameter_mutant,
        expected="instance-variable parameter name does not match its authored token",
        label="source-owned Generic IVar parameter name guard",
    )
    print(
        "generic IVar projection GREEN passed: "
        f"18 status rows {4 + production_complete} Complete/{7 + production_unsupported} Unsupported/0 rejected "
        f"(7 production barriers {production_complete} Complete/{production_unsupported} later Unsupported); "
        f"4 captured pin ASTs/{total_pin_nodes} pin nodes/328 source bytes; "
        f"{total_assignments} normalizer-derived IVar assignments; "
        "Path/Nilable defaults equal with selector enabled/omitted; "
        "selector combinations, owner, Generic-default, recursive child, and source-name guards passed"
    )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--expect-red", nargs=2, metavar=("STATUS_WIRE", "FULL_AST_WIRE"),
                      help="authenticate the frozen pre-implementation parser RED baseline")
    mode.add_argument("--green", nargs=2, metavar=("STATUS_WIRE", "FULL_AST_WIRE"),
                      help="check all statuses and project the four selected candidate trees")
    args = parser.parse_args()
    try:
        if args.expect_red:
            run_expect_red(Path(args.expect_red[0]), Path(args.expect_red[1]))
        else:
            run_green(Path(args.green[0]), Path(args.green[1]))
    except (CheckError, KeyError, TypeError, ValueError) as error:
        print(f"generic IVar projection check failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
