#!/usr/bin/env python3
"""Check authenticated Union/Grouped pin fixtures and candidate projections.

This is a Python-only verifier. It consumes the fixed combined candidate wire
envelope and the two captured pin outputs; it never launches Crystal.
"""

from __future__ import annotations

import argparse
import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import sys
import tempfile
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
PROVENANCE = ROOT / "spec/frontend/fixtures/union_type_full_ast_provenance.json"
FIXTURE_DIR = ROOT / "spec/frontend/fixtures/parser_source_span_union_v1"
BASELINE = ROOT / ".cache/oracle/verification/union-type-design/preparation/candidate-baseline-v4/runs/union-type-candidate-baseline-20261004-04/candidate.stdout.json"
BASELINE_SHA256 = "1cbbe926bcf7b138e450ce3bf4b93913566af8df4e51fbe0df9b07a911dfcf6c"
DEF_SCHEMA = "shared-types-v1"
AST_SCHEMA = "generic-types-v2"
LEGACY_DEF_SCHEMA = "shared-types-v1"
LEGACY_AST_SCHEMA = "shared-types-v1"
PROVENANCE_SHA256 = "cd4b1c9c17413c85cc21c2dc6253222ff6fa60e29ef53d18207aa83bb8f36370"
PIN_COMMIT = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
PIN_TREE = "730a7bb495489de56f9d9681e2f6fbcf86d64794"
PIN_BINARY_SHA256 = "a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6"
CAPTURE_PATHS = {
    "union-type-pin-observation-20261004-01": ROOT / ".cache/oracle/verification/union-type-design/drafts/runs/union-type-pin-observation-20261004-01/stdout.json",
    "union-type-admission-pin-20261004-02": ROOT / ".cache/oracle/verification/union-type-design/preparation/admission-v2/runs/union-type-admission-pin-20261004-02/stdout.json",
}

EXPECTED_FIXTURES = [
    "current_nominal_getter_union",
    "union_in_nominal_generic_argument",
    "grouped_nilable_union_inside_generic",
    "top_result_union_parameter",
    "top_result_three_arm_union_parameter",
    "top_result_path_nilable_union",
    "top_result_nested_union_groups",
    "top_result_grouped_nilable_groups",
    "top_result_grouped_nilable_singleton",
    "nominal_typed_getter_path_union",
    "nominal_typed_getter_generic_union",
    "nominal_method_logical_or_control",
    "ivar_method_parameter_union",
    "nominal_ivar_grouped_nilable_union",
]

# Two wire names are aliases for already captured source rows. Keep both rows
# distinct because candidate status is reported per case, not per source hash.
EXPECTED_COMPLETE_ROWS = {
    "current_nominal_getter_union",
    "union_in_nominal_generic_argument",
    "grouped_nilable_union_inside_generic",
    "top_result_union_parameter",
    "top_result_three_arm_union_parameter",
    "top_result_path_nilable_union",
    "top_result_nested_union_groups",
    "top_result_grouped_nilable_groups",
    "top_result_grouped_nilable_singleton",
    "nominal_typed_getter_path_union",
    "nominal_typed_getter_generic_union",
    "nominal_method_logical_or_control",
    "ivar_method_parameter_union",
    "nominal_ivar_grouped_nilable_union",
    "nominal_generic_union_parameter",
    "nominal_grouped_nilable_generic_parameter",
}

EXPECTED_BASELINE_COMPLETE = {"nominal_method_logical_or_control"}
EXPECTED_CASE_NAMES = [
    "current_nominal_getter_union",
    "default_parameter_union",
    "production_path_union_nilable_arm",
    "grouped_union_then_nilable",
    "singleton_group",
    "union_in_nominal_generic_argument",
    "grouped_nilable_union_inside_generic",
    "default_generic_owner_control",
    "legacy_logical_or_control",
    "type_context_double_pipe_control",
    "malformed_leading_union",
    "malformed_trailing_union",
    "malformed_unclosed_group",
    "top_result_union_parameter",
    "top_result_three_arm_union_parameter",
    "top_result_path_nilable_union",
    "top_result_nested_union_groups",
    "top_result_grouped_nilable_groups",
    "top_result_grouped_nilable_singleton",
    "nominal_generic_union_parameter",
    "nominal_grouped_nilable_generic_parameter",
    "nominal_typed_getter_path_union",
    "nominal_typed_getter_generic_union",
    "nominal_method_logical_or_control",
    "top_result_generic_nested_under_union",
    "top_result_generic_nested_under_group",
    "nominal_self_union_parameter",
    "nominal_ivar_generic_nested_under_union",
    "top_result_union_return_type",
    "property_union_declaration",
    "stored_field_union_declaration",
    "cast_union_target",
    "receiver_method_union_parameter",
    "ivar_method_parameter_union",
    "nominal_ivar_grouped_nilable_union",
    "private_method_union_parameter",
    "nominal_defaulted_union_parameter",
    "production-source-span-syntax-payloads",
]
MALFORMED_ROWS = {
    "type_context_double_pipe_control": (9, "fbf39da4156a930e7e22f2283dc34aad63932607b96b40eebd49f0a309aac5a0", 20),
    "malformed_leading_union": (10, "1dda237af1a58d7bff71c65fe233e3827634c7b8460963ac94d066bce2b29196", 14),
    "malformed_trailing_union": (11, "903194a67e7ad7907cb43847d74c853d246046382bb0f44a3789814201438ded", 21),
    "malformed_unclosed_group": (12, "3d8b4160d810fd258c3eba536fe5fb98ca17963c4a2f02616bf7c5888cad68d4", 31),
}
NO_RESULT_ROWS = {
    "default_parameter_union": (1, "d641318ee2c8a99eefd7f418ec846b33eea9918f4ecc83aa7a7e4cd626c09f8b"),
    "default_generic_owner_control": (7, "ee627c5863715ca8f6bfe644a539b0fbf552732927ba1706b964c000ced58a19"),
}
PRODUCTION_WITNESS = (
    "production-source-span-syntax-payloads",
    "87866307d6151203e13feeb6d991d6928d3d14f0b44bff92955cbee5c14b531b",
    37,
)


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
    path = ROOT / "tools/candidate/source_span_pin_normalizer.py"
    module_name = "_union_projection_normalizer"
    if module_name in sys.modules:
        return sys.modules[module_name]
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise CheckError("cannot load SourceSpan normalizer")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(module_name, None)
        raise
    return module


def visit_ast(node: Any, source: bytes, positions: Any, expected_id: list[int]) -> int:
    require(isinstance(node, dict), "pin AST child is not a node object")
    require(set(node) == {"id", "kind", "location", "end_location", "name_location", "fields", "children"},
            "pin AST node fields differ from the frozen full-AST envelope")
    require(type(node["id"]) is int and node["id"] == expected_id[0], "pin AST ids are not contiguous pre-order ids")
    expected_id[0] += 1
    require(isinstance(node["kind"], str) and node["kind"].startswith("Crystal::"), "pin AST node has invalid kind")
    require(isinstance(node["fields"], dict), "pin AST fields are not an object")
    require(isinstance(node["children"], list), "pin AST children are not ordered")

    for location_key in ("location", "end_location", "name_location"):
        location = node[location_key]
        if location is None:
            continue
        require(isinstance(location, dict) and set(location) == {"filename", "line", "column", "byte_offset"},
                f"pin AST {location_key} has an unexpected location envelope")
        offset = location["byte_offset"]
        require(type(offset) is int and 0 <= offset <= len(source), f"pin AST {location_key} is outside its source")
        require(location == positions.at(offset), f"pin AST {location_key} coordinates disagree with UTF-8 source bytes")

    total = 1
    for child in node["children"]:
        require(isinstance(child, dict) and set(child) == {"edge", "node"}, "pin AST edge envelope is malformed")
        require(isinstance(child["edge"], str) and child["edge"], "pin AST child edge is empty")
        total += visit_ast(child["node"], source, positions, expected_id)
    return total


def validate_capture_and_fixtures(normalizer: Any) -> tuple[dict[str, dict[str, Any]], int, int]:
    require(sha256_file(PROVENANCE) == PROVENANCE_SHA256, "union provenance digest changed")
    manifest = load_json(PROVENANCE)
    require(manifest.get("schema") == 1 and manifest.get("profile") == "union-type-full-ast-v1",
            "unsupported union provenance contract")
    require(manifest.get("pin") == {
        "commit": PIN_COMMIT,
        "tree": PIN_TREE,
        "binary_sha256": PIN_BINARY_SHA256,
        "ast_source_sha256": "4d66c0ea89fed790eae6955a810633c446ab9fc3a5e277785b6a83ee6582a912",
        "parse_mode": "Normal",
    }, "pin lineage differs from the authenticated Crystal 1.21.1 identity")
    fixtures = manifest.get("fixtures")
    require(isinstance(fixtures, list) and [row.get("name") for row in fixtures] == EXPECTED_FIXTURES,
            "union fixture inventory/order changed")
    expected_files = {f"{name}.json" for name in EXPECTED_FIXTURES}
    actual_files = {path.name for path in FIXTURE_DIR.glob("*.json")}
    require(actual_files == expected_files, "union fixture directory contains missing or unlisted JSON files")

    capture_rows: dict[str, dict[str, Any]] = {}
    for capture in manifest.get("captures", []):
        label = capture["label"]
        path = CAPTURE_PATHS.get(label)
        require(path is not None and path.exists(), f"authenticated pin capture is missing: {label}")
        raw_bytes = path.read_bytes()
        require(len(raw_bytes) == capture["stdout_bytes"] and sha256_bytes(raw_bytes) == capture["stdout_sha256"],
                f"raw pin capture identity changed: {label}")
        output = json.loads(raw_bytes)
        require(output.get("pin_commit") == PIN_COMMIT and output.get("pin_tree") == PIN_TREE and
                output.get("parse_mode") == "Normal", f"pin capture lineage changed: {label}")
        rows = output.get("cases")
        require(isinstance(rows, list) and len(rows) == capture["case_count"], f"pin capture case count changed: {label}")
        accepted = sum(row.get("pin_status") == "Accepted" for row in rows)
        rejected = sum(row.get("pin_status") == "Rejected" for row in rows)
        nodes = sum(row.get("pin_node_count", 0) for row in rows)
        source_bytes = sum(len(row.get("source", "").encode("utf-8")) for row in rows)
        require((accepted, rejected, nodes, source_bytes) == (
            capture["accepted_count"], capture["rejected_count"], capture["pin_node_count"], capture["source_bytes"]
        ), f"pin capture observed totals changed: {label}")
        require(capture.get("inputs_stable") is True and capture.get("exit_code") == 0,
                f"pin capture was not a stable successful observation: {label}")
        for row in rows:
            require(row["id"] not in capture_rows, f"duplicate pin case id {row['id']}")
            capture_rows[row["id"]] = row

    fixture_by_name: dict[str, dict[str, Any]] = {}
    total_nodes = 0
    total_source_bytes = 0
    for entry in fixtures:
        name = entry["name"]
        path = ROOT / entry["fixture_path"]
        raw_bytes = path.read_bytes()
        require(sha256_bytes(raw_bytes) == entry["fixture_sha256"], f"fixture file digest changed: {name}")
        fixture = json.loads(raw_bytes)
        source = fixture.get("source", "").encode("utf-8")
        require(fixture.get("schema") == 1 and fixture.get("profile") == "union-type-full-ast-v1",
                f"fixture profile changed: {name}")
        require(sha256_bytes(source) == fixture.get("source_sha256") == entry["source_sha256"],
                f"fixture source digest changed: {name}")
        pin = fixture.get("pin", {})
        require(pin.get("commit") == PIN_COMMIT and pin.get("parse_mode") == "Normal" and
                pin.get("compiler_sha256") == PIN_BINARY_SHA256 and pin.get("parse_status") == "accepted",
                f"fixture pin identity/status changed: {name}")
        require(pin.get("root_kind") == entry["root_kind"], f"fixture root kind changed: {name}")
        captured = capture_rows.get(entry["capture_case_id"])
        require(captured is not None and entry["capture_label"] in CAPTURE_PATHS,
                f"fixture does not map to an authenticated pin row: {name}")
        require(captured.get("pin_status") == entry["capture_status"] == "Accepted" and
                captured.get("source") == fixture["source"] and
                captured.get("source_sha256") == fixture["source_sha256"] and
                captured.get("pin_root_kind") == pin["root_kind"] and
                captured.get("pin_ast") == pin["ast"], f"fixture differs from its raw captured pin row: {name}")
        positions = normalizer.PositionMap(source)
        expected_id = [0]
        count = visit_ast(pin.get("ast"), source, positions, expected_id)
        require(count == pin.get("node_count") == entry["pin_node_count"] == captured.get("pin_node_count"),
                f"fixture node count changed: {name}")
        require(expected_id[0] == count, f"fixture node ids are incomplete: {name}")
        fixture_by_name[name] = fixture
        total_nodes += count
        total_source_bytes += len(source)

    require(total_nodes == manifest.get("pin_node_count") == 133, "union fixture pin node total changed")
    require(total_source_bytes == manifest.get("source_bytes") == 750, "union fixture source-byte total changed")
    return fixture_by_name, total_nodes, total_source_bytes


def candidate_rows(path: Path) -> tuple[dict[str, Any], list[dict[str, Any]]]:
    doc = load_json(path)
    require(set(doc) == {"schema", "candidate", "cases"} and doc.get("schema") == 1 and
            doc.get("candidate") == "AdamasV2", "candidate envelope differs from the frozen combined wire schema")
    rows = doc.get("cases")
    require(isinstance(rows, list) and len(rows) == 38, "candidate envelope must contain exactly the fixed 38 ordered cases")
    require(all(isinstance(row, dict) and set(row) == {"name", "source_sha256", "status", "issue", "tree"} for row in rows),
            "candidate case row schema changed")
    require(len({row["name"] for row in rows}) == len(rows), "candidate case names are not unique")
    require(all(row["status"] in {"Complete", "Unsupported", "Rejected", "BudgetExceeded"} for row in rows),
            "candidate row contains an unknown status")
    return doc, rows


def bind_to_baseline(rows: list[dict[str, Any]]) -> list[dict[str, Any]]:
    require(BASELINE.is_file() and sha256_file(BASELINE) == BASELINE_SHA256,
            "reviewed V4 baseline bytes changed or are missing")
    baseline = load_json(BASELINE)
    baseline_rows = baseline.get("cases")
    require(isinstance(baseline_rows, list) and len(baseline_rows) == 38 and
            [row.get("name") for row in baseline_rows] == EXPECTED_CASE_NAMES,
            "reviewed V4 baseline inventory/order changed")
    identity = [(row["name"], row["source_sha256"]) for row in rows]
    expected_identity = [(row["name"], row["source_sha256"]) for row in baseline_rows]
    require(identity == expected_identity, "candidate names/source hashes/order differ from the fixed reviewed 38-case corpus")
    return baseline_rows


def write_single_row(directory: Path, name: str, row: dict[str, Any]) -> Path:
    path = directory / f"{name}.json"
    projection_row = {**row, "name": "source-span"}
    path.write_text(json.dumps({"schema": 1, "candidate": "AdamasV2", "cases": [projection_row]}, sort_keys=True) + "\n",
                    encoding="utf-8")
    return path


def check_selector_contract(normalizer: Any) -> None:
    profile = "union-type-full-ast-v1"
    common = {"def_field_schema": DEF_SCHEMA, "ast_field_schema": AST_SCHEMA, "property_schema": None}
    cases = [
        ({}, "omitting the explicit selector"),
        ({"union_type_schema": "union-type-v1", "def_field_schema": "call-block-full-ast-v1"}, "using the full Def schema"),
        ({"union_type_schema": "union-type-v1", "property_schema": "property-nominal-v1"}, "mixing the Property selector"),
        ({"union_type_schema": "union-type-v1", "nominal_constant_schema": "nominal-constant-v1"}, "mixing the constant selector"),
        ({"union_type_schema": "union-type-v1", "ast_field_schema": "legacy-v1"}, "using the legacy AST schema"),
    ]
    for overrides, label in cases:
        arguments = {**common, **overrides}
        try:
            normalizer.validate_fixture_profile(profile, **arguments)
        except normalizer.ProjectionError:
            continue
        raise CheckError(f"union profile incorrectly accepted {label}")
    normalizer.validate_fixture_profile(profile, **common, union_type_schema="union-type-v1")

    def expect_reject(label: str, thunk: Any) -> None:
        try:
            thunk()
        except normalizer.ProjectionError:
            return
        raise CheckError(f"selector contract incorrectly accepted {label}")

    # The shared Def + generic-types-v2 pairing is available only through the
    # union profile and explicit selector. Existing profiles retain their
    # call-block-full Def requirement.
    normalizer.SourceSpanProjector(
        b"", def_field_schema=DEF_SCHEMA, ast_field_schema=AST_SCHEMA, union_type_schema="union-type-v1"
    )
    normalizer.SourceSpanProjector(
        b"", def_field_schema="call-block-full-ast-v1", ast_field_schema=AST_SCHEMA
    )
    normalizer.SourceSpanProjector(
        b"", def_field_schema="call-block-full-ast-v1", ast_field_schema=AST_SCHEMA,
        property_schema="property-nominal-v1",
    )
    normalizer.SourceSpanProjector(
        b"", def_field_schema="call-block-full-ast-v1", ast_field_schema=AST_SCHEMA,
        property_schema="property-nominal-v1", nominal_constant_schema="nominal-constant-v1",
    )
    expect_reject(
        "shared-types-v1 Def with generic-types-v2 AST under the old selector",
        lambda: normalizer.SourceSpanProjector(b"", def_field_schema=DEF_SCHEMA, ast_field_schema=AST_SCHEMA),
    )
    expect_reject(
        "union-type-v1 paired with call-block-full-ast-v1 Def",
        lambda: normalizer.SourceSpanProjector(
            b"", def_field_schema="call-block-full-ast-v1", ast_field_schema=AST_SCHEMA,
            union_type_schema="union-type-v1",
        ),
    )
    expect_reject(
        "Property selector paired with shared-types-v1 Def",
        lambda: normalizer.SourceSpanProjector(
            b"", def_field_schema=DEF_SCHEMA, ast_field_schema=AST_SCHEMA,
            property_schema="property-nominal-v1",
        ),
    )
    expect_reject(
        "nominal-constant selector paired with shared-types-v1 Def",
        lambda: normalizer.SourceSpanProjector(
            b"", def_field_schema=DEF_SCHEMA, ast_field_schema=AST_SCHEMA,
            property_schema="property-nominal-v1", nominal_constant_schema="nominal-constant-v1",
        ),
    )

    with tempfile.TemporaryDirectory(prefix="union-selector-contract-") as temporary:
        directory = Path(temporary)
        fixture_path = directory / "fixture.json"
        candidate_path = directory / "candidate.json"
        fixture = load_json(FIXTURE_DIR / "nominal_method_logical_or_control.json")
        fixture["profile"] = "source-span"
        fixture_path.write_text(json.dumps(fixture), encoding="utf-8")
        candidate_path.write_text("{}\n", encoding="utf-8")
        expect_reject(
            "shared-types-v1/generic-types-v2 through compare_files without union-type-v1",
            lambda: normalizer.compare_files(
                candidate_path, fixture_path, def_field_schema=DEF_SCHEMA, ast_field_schema=AST_SCHEMA
            ),
        )


def find_node(node: dict[str, Any], kind: str) -> dict[str, Any] | None:
    if node.get("kind") == kind:
        return node
    for child in node.get("children", []):
        found = find_node(child, kind)
        if found is not None:
            return found
    return None


def check_expression_transplant_rejected(normalizer: Any, row: dict[str, Any], fixture: dict[str, Any]) -> None:
    forged = copy.deepcopy(row)
    target = find_node(forged["tree"]["root"], "Or")
    require(target is not None, "Legacy Or control omitted its source-owned Or node")
    target["kind"] = "UnionType"
    with tempfile.TemporaryDirectory(prefix="union-forgery-check-") as temporary:
        directory = Path(temporary)
        candidate_path = write_single_row(directory, "forged", forged)
        fixture_path = directory / "fixture.json"
        fixture_path.write_text(json.dumps(fixture), encoding="utf-8")
        try:
            normalizer.compare_files(
                candidate_path,
                fixture_path,
                def_field_schema=DEF_SCHEMA,
                ast_field_schema=AST_SCHEMA,
                union_type_schema="union-type-v1",
            )
        except (normalizer.ProjectionError, TypeError, KeyError) as error:
            require("outside" in str(error).lower() or "union" in str(error).lower() or "arm" in str(error).lower(),
                    "forged expression Union failed for an unrelated reason")
            return
        raise CheckError("forged UnionType transplanted into the Legacy expression owner")


class _StubProjected:
    def __init__(self, node: dict[str, Any], span: tuple[int, int] | int, end_byte: int | None = None):
        self.node = node
        if end_byte is None:
            self.start_byte, self.end_byte = span
        else:
            self.start_byte, self.end_byte = span, end_byte


class _CompositionProbeProjector:
    """Small source-owning host for direct helper guard probes."""

    def __init__(self, normalizer: Any, source: bytes):
        self.source = source
        self.positions = normalizer.PositionMap(source)
        self.normalizer = normalizer

    def _child_kind(self, raw: dict[str, Any]) -> str:
        return raw["kind"]

    def _span(self, raw: dict[str, Any]) -> tuple[int, int]:
        return tuple(raw["span"])

    def _children(self, raw: dict[str, Any]) -> list[dict[str, Any]]:
        return raw["children"]

    def _skip_syntax_trivia(self, start: int, end: int) -> int:
        while start < end and self.source[start] in b" \t\r\n":
            start += 1
        return start

    def _make(self, kind: str, span: tuple[int, int], fields: dict[str, Any], *, children: list[Any]) -> _StubProjected:
        projected_children = []
        for edge, emit in children:
            child = emit()
            projected_children.append({"edge": edge, "node": child.node})
        return _StubProjected({
            "kind": kind,
            "location": self.positions.at(span[0]),
            "end_location": self.positions.end_at(*span),
            "fields": dict(fields),
            "children": projected_children,
        }, span)

    def emit(self, raw: dict[str, Any], *, context: str) -> _StubProjected:
        kind = self._child_kind(raw)
        span = self._span(raw)
        if kind in {"UnionType", "GroupedType"}:
            return self.normalizer._project_type_composition(self, raw, context)
        if kind == "Path":
            return _StubProjected({"kind": "Crystal::Path", "fields": {}, "children": []}, span)
        if kind == "NilableType":
            child = self.emit(self._children(raw)[0], context=context)
            return self._make(
                "Crystal::Union", span, {"parens": False, "singleton": False},
                children=[
                    ("types[0]", lambda: child),
                    ("types[1]", lambda: _StubProjected({"kind": "Crystal::Nil", "fields": {}, "children": []}, span)),
                ],
            )
        raise AssertionError(f"unexpected stub child kind {kind}")


def _raw_type(kind: str, span: tuple[int, int], children: list[dict[str, Any]] | None = None) -> dict[str, Any]:
    return {
        "ref": 0,
        "kind": kind,
        "span": list(span),
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": children or [],
    }


def check_helper_policy_probes(normalizer: Any) -> None:
    def expect_reject(label: str, thunk: Any, expected: str) -> None:
        try:
            thunk()
        except normalizer.ProjectionError as error:
            require(expected in str(error), f"{label} failed at an unintended guard: {error}")
            return
        raise CheckError(f"composition helper accepted forged policy case: {label}")

    path_left = _raw_type("Path", (0, 5))
    path_right = _raw_type("Path", (8, 14))
    flat_union = _raw_type("UnionType", (0, 14), [path_left, path_right])
    getter_projector = _CompositionProbeProjector(normalizer, b"Int32 | String")
    getter_result = normalizer._project_type_composition(getter_projector, flat_union, "union-getter-generic-argument")
    require(getter_result.node["kind"] == "Crystal::Union" and len(getter_result.node["children"]) == 2,
            "flat getter GenericArgument Path union did not project")

    nullable = _raw_type("NilableType", (8, 15), [_raw_type("Path", (8, 14))])
    getter_nullable_union = _raw_type("UnionType", (0, 15), [_raw_type("Path", (0, 5)), nullable])
    expect_reject(
        "getter GenericArgument nullable arm",
        lambda: normalizer._project_type_composition(
            _CompositionProbeProjector(normalizer, b"Int32 | String?"),
            getter_nullable_union,
            "union-getter-generic-argument",
        ),
        "caller-specific composition policy",
    )

    getter_group = _raw_type("GroupedType", (0, 7), [_raw_type("Path", (1, 6))])
    expect_reject(
        "getter GenericArgument grouped wrapper",
        lambda: normalizer._project_type_composition(
            _CompositionProbeProjector(normalizer, b"(Int32)"), getter_group, "union-getter-generic-argument"
        ),
        "outside an admitted type-composition owner slot",
    )

    grouped_nullable = _raw_type(
        "GroupedType", (0, 10), [
            _raw_type("NilableType", (1, 9), [
                _raw_type("GroupedType", (1, 8), [_raw_type("Path", (2, 7))]),
            ]),
        ],
    )
    expect_reject(
        "nested singleton Group beneath Nilable",
        lambda: normalizer._project_type_composition(
            _CompositionProbeProjector(normalizer, b"((Int32)?)"), grouped_nullable, "union-ivar-parameter"
        ),
        "nested singleton grouping",
    )

    grouped_nilable = _raw_type("GroupedType", (0, 8), [_raw_type("NilableType", (1, 7), [_raw_type("Path", (1, 6))])])
    grouped_nilable_projected = normalizer._project_type_composition(
        _CompositionProbeProjector(normalizer, b"(Int32?)"), grouped_nilable, "union-function-parameter"
    )
    require(grouped_nilable_projected.node["kind"] == "Crystal::Union" and
            grouped_nilable_projected.node["fields"] == {"parens": True, "singleton": False},
            "Grouping around a projected Nilable Union lost Crystal parens semantics")

    nested_group_union = _raw_type(
        "GroupedType", (0, 18), [
            _raw_type("GroupedType", (1, 17), [
                _raw_type("UnionType", (2, 16), [
                    _raw_type("Path", (2, 7)), _raw_type("Path", (10, 16)),
                ]),
            ]),
        ],
    )
    nested_result = normalizer._project_type_composition(
        _CompositionProbeProjector(normalizer, b"((Int32 | String))"),
        nested_group_union,
        "union-function-parameter",
    )
    require(nested_result.node["fields"] == {"parens": True, "singleton": True} and
            nested_result.node["children"][0]["node"]["fields"] == {"parens": True, "singleton": False},
            "nested captured Union grouping did not retain its distinct singleton wrapper")

    # Repeated Nilable suffixes are an existing TypeParser contract. Exercise
    # that recursive shape through the measured function-parameter owner without
    # treating this synthetic probe as a new pin fixture.
    def exact_path(ref: int, name: str, span: tuple[int, int]) -> dict[str, Any]:
        return {
            "ref": ref,
            "kind": "Path",
            "span": list(span),
            "path_is_absolute": False,
            "is_struct": False,
            "is_abstract": False,
            "children": [{
                "ref": ref + 1,
                "kind": "PathSegment",
                "span": list(span),
                "name": name,
                "path_is_absolute": False,
                "is_struct": False,
                "is_abstract": False,
                "children": [],
            }],
        }

    def exact_nilable(ref: int, span: tuple[int, int], child: dict[str, Any]) -> dict[str, Any]:
        return {
            "ref": ref,
            "kind": "NilableType",
            "span": list(span),
            "path_is_absolute": False,
            "is_struct": False,
            "is_abstract": False,
            "children": [child],
        }

    recursive_suffix_source = b"Int32 | String??"
    recursive_suffix_tree = {
        "ref": 7,
        "kind": "UnionType",
        "span": [0, len(recursive_suffix_source)],
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": [
            exact_path(0, "Int32", (0, 5)),
            exact_nilable(5, (8, 16), exact_nilable(2, (8, 15), exact_path(3, "String", (8, 14)))),
        ],
    }
    actual_projector = normalizer.SourceSpanProjector(
        recursive_suffix_source,
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
        union_type_schema="union-type-v1",
    )
    recursive_suffix = actual_projector.emit(recursive_suffix_tree, context="union-function-parameter").node
    nullable_arm = recursive_suffix["children"][1]["node"]
    nullable_path = nullable_arm["children"][0]["node"]
    require(
        recursive_suffix["kind"] == "Crystal::Union"
        and nullable_arm["kind"] == "Crystal::Union"
        and nullable_path["kind"] == "Crystal::Union"
        and [child["edge"] for child in nullable_arm["children"]] == ["types[0]", "types[1]"]
        and [child["edge"] for child in nullable_path["children"]] == ["types[0]", "types[1]"]
        and nullable_path["children"][0]["node"]["fields"]["names"] == ["String"]
        and nullable_path["children"][1]["node"]["fields"]["names"] == ["Nil"]
        and nullable_arm["children"][1]["node"]["fields"]["names"] == ["Nil"],
        "repeated Nilable suffixes did not retain ordered recursive Union structure",
    )


def issue_start(row: dict[str, Any], label: str) -> int:
    issue = row.get("issue")
    span = issue.get("range") if isinstance(issue, dict) else None
    require(isinstance(span, list) and len(span) == 2 and all(type(value) is int for value in span),
            f"{label} has no exact two-byte-boundary issue range")
    return span[0]


def compare_row(normalizer: Any, row: dict[str, Any], fixture: dict[str, Any], *, union: bool) -> dict[str, Any]:
    with tempfile.TemporaryDirectory(prefix="union-projection-row-") as temporary:
        directory = Path(temporary)
        wire_path = write_single_row(directory, row["name"], row)
        fixture_copy = copy.deepcopy(fixture)
        if not union:
            fixture_copy["profile"] = "source-span"
        fixture_path = directory / "fixture.json"
        fixture_path.write_text(json.dumps(fixture_copy), encoding="utf-8")
        return normalizer.compare_files(
            wire_path,
            fixture_path,
            def_field_schema=DEF_SCHEMA if union else LEGACY_DEF_SCHEMA,
            ast_field_schema=AST_SCHEMA if union else LEGACY_AST_SCHEMA,
            union_type_schema="union-type-v1" if union else None,
        )


def check_candidate(normalizer: Any, fixture_by_name: dict[str, Any], path: Path, expect_baseline: bool) -> None:
    _, rows = candidate_rows(path)
    baseline_rows = bind_to_baseline(rows)
    row_by_name = {row["name"]: row for row in rows}
    require(set(row_by_name) == {row["name"] for row in baseline_rows}, "candidate case set differs from baseline")

    if expect_baseline:
        require(path.resolve() == BASELINE.resolve() and sha256_file(path) == BASELINE_SHA256,
                "--expect-baseline requires the authenticated V4 candidate.stdout.json bytes")
        complete = {row["name"] for row in rows if row["status"] == "Complete"}
        require(complete == EXPECTED_BASELINE_COMPLETE, "V4 baseline statuses differ from the authenticated result")
        require(sum(row["status"] == "Unsupported" for row in rows) == 37, "V4 baseline Unsupported count changed")
        require(not any(row["status"] in {"Rejected", "BudgetExceeded"} for row in rows),
                "V4 baseline unexpectedly reported a Rejected or BudgetExceeded row")
        require(all((row["status"] == "Complete") == (row["tree"] is not None) for row in rows),
                "V4 baseline tree/status relationship changed")
    else:
        production_name = PRODUCTION_WITNESS[0]
        complete = {row["name"] for row in rows if row["status"] == "Complete" and row["name"] != production_name}
        require(complete == EXPECTED_COMPLETE_ROWS,
                f"candidate fixture Complete rows differ from the measured projection set: {sorted(complete ^ EXPECTED_COMPLETE_ROWS)}")
        rejected = {row["name"] for row in rows if row["status"] == "Rejected" and row["name"] != production_name}
        require(rejected == set(MALFORMED_ROWS),
                f"candidate malformed Rejected rows differ from the four controls: {sorted(rejected ^ set(MALFORMED_ROWS))}")
        unsupported = {
            row["name"] for row in rows
            if row["name"] not in EXPECTED_COMPLETE_ROWS | set(MALFORMED_ROWS) | {PRODUCTION_WITNESS[0]}
        }
        require(all(row_by_name[name]["status"] == "Unsupported" for name in unsupported),
                "a non-production deny/control row changed from Unsupported")
        require(all(row["tree"] is not None for row in rows if row["status"] == "Complete"),
                "a Complete candidate row has no tree")
        require(all(row["tree"] is None for row in rows if row["status"] != "Complete"),
                "a non-Complete candidate row carries a tree")

        for name, (index, source_hash, start) in MALFORMED_ROWS.items():
            row = rows[index]
            require(row["name"] == name and row["source_sha256"] == source_hash,
                    f"malformed control row identity changed: {name}")
            require(row["status"] == "Rejected" and issue_start(row, name) == start,
                    f"malformed control did not reject at its measured starting byte {start}: {name}")

    for name, (index, source_hash) in NO_RESULT_ROWS.items():
        row = rows[index]
        require(row["name"] == name and row["source_sha256"] == source_hash,
                f"no-result deny row identity changed: {name}")
        require(row["status"] == "Unsupported" and row["tree"] is None,
                f"no-result deny row advanced beyond its existing inferred-result barrier: {name}")

    production_name, production_hash, production_index = PRODUCTION_WITNESS
    production = rows[production_index]
    require(production["name"] == production_name and production["source_sha256"] == production_hash,
            "production witness row binding changed")
    if expect_baseline:
        require(production["status"] == "Unsupported" and production["tree"] is None and
                production.get("issue", {}).get("range") == [337, 596],
                "V4 production witness status/barrier changed")
    else:
        require((production["status"] == "Complete") == (production["tree"] is not None),
                "candidate production witness tree/status relationship is inconsistent")
        print(f"production witness observed: {production['status']}; issue={production.get('issue')}")

    fixture_to_rows = {name: {name} for name in EXPECTED_FIXTURES}
    fixture_to_rows["union_in_nominal_generic_argument"].add("nominal_generic_union_parameter")
    fixture_to_rows["grouped_nilable_union_inside_generic"].add("nominal_grouped_nilable_generic_parameter")
    for fixture_name in EXPECTED_FIXTURES:
        fixture = fixture_by_name[fixture_name]
        aliases = fixture_to_rows[fixture_name]
        for wire_name in aliases:
            row = row_by_name.get(wire_name)
            require(row is not None and row["source_sha256"] == fixture["source_sha256"],
                    f"candidate wire source identity does not bind to pin fixture {fixture_name}/{wire_name}")
            if expect_baseline and wire_name not in EXPECTED_BASELINE_COMPLETE:
                require(row["status"] != "Complete" and row["tree"] is None,
                        f"baseline unexpectedly projects union row {wire_name}")
            else:
                require(row["status"] == "Complete" and isinstance(row["tree"], dict),
                        f"candidate row {wire_name} is not Complete with a tree")
                compare_row(normalizer, row, fixture, union=fixture_name != "nominal_method_logical_or_control")

    # Check both old-selector preservation and new-selector routing for the
    # existing Legacy Or control, and seed one owner-forgery sensitivity test.
    fixture = fixture_by_name["nominal_method_logical_or_control"]
    row = row_by_name["nominal_method_logical_or_control"]
    compare_row(normalizer, row, fixture, union=False)
    compare_row(normalizer, row, fixture, union=True)
    check_expression_transplant_rejected(normalizer, row, fixture)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("candidate", type=Path, help="combined {schema,candidate,cases} candidate wire envelope")
    parser.add_argument("--expect-baseline", action="store_true",
                        help="require the authenticated V4 baseline (no union candidate result yet)")
    args = parser.parse_args()
    normalizer = None
    try:
        normalizer = load_normalizer()
        fixture_by_name, nodes, source_bytes = validate_capture_and_fixtures(normalizer)
        check_selector_contract(normalizer)
        check_helper_policy_probes(normalizer)
        check_candidate(normalizer, fixture_by_name, args.candidate, args.expect_baseline)
    except Exception as error:
        print(f"union projection check failed: {type(error).__name__}: {error}")
        return 1
    if args.expect_baseline:
        print(f"union projection baseline passed: 14 exact pin fixtures, {nodes} nodes/{source_bytes} source bytes; V4 is 1 Complete/37 Unsupported, union results unobserved")
    else:
        print(f"union projection passed: 14 exact pin fixtures, {nodes} nodes/{source_bytes} source bytes; 16 expected Complete wire rows projected; deny rows remain tree-free")
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
