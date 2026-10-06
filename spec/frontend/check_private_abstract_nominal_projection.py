#!/usr/bin/env python3
"""Authenticate the bounded private/protected abstract nominal projection.

This checker consumes the sealed Crystal 1.21.1 captures in the Pin fixture and
the one candidate28 result.  It validates capture lineage, the current source
closure, all selected AST pairs, and the isolated projector's source/shape
guards.  It does not claim general Crystal compatibility or semantics.
"""

from __future__ import annotations

import copy
import argparse
import hashlib
import importlib.util
import json
import sys
from collections import Counter
from pathlib import Path
from typing import Any


ROOT = next(path for path in Path(__file__).resolve().parents if (path / "src/adamas_v2/frontend").is_dir())
FIXTURE = ROOT / "spec/frontend/fixtures/private_abstract_nominal_pin_ast_v1.json"
FIXTURE_SHA256 = "c8c6cd56f8f62f25c46600046896c2b9b029996e4599d05d2b21c4f3f08da0db"
RESULT = ROOT / ".cache/oracle/verification/visibility-receiver-class-variable-design/preparation/next-frontier/private-abstract-nominal/candidate-green-v1/runs/private-abstract-nominal-candidate28-20261005-01/candidate.result.json"
RESULT_SHA256 = "e78d0c95c394a4e4403bd5a048fce01fd7d941fabcec61e383876a76f4376dff"
RECORD = RESULT.with_name("record.json")
RECORD_SHA256 = "f9187088e89a72016e09945223995dc6788acbe4177fda4a59ba5070c3f468ba"
MANIFEST = ROOT / ".cache/oracle/verification/visibility-receiver-class-variable-design/preparation/receiver-shorthand-source-closure-green/source-closure-manifest-20261005-candidate28.json"
MANIFEST_FILE_SHA256 = "24f576ebb61d5d7051dae883157586237be03e1ab141e6519882e384c24aa7d5"
MANIFEST_SHA256 = "c49df52ba194dd34691af237435f9a71775e6d2ed9417be066c42db0b756a2a7"
CLOSURE_SHA256 = "c427a91068e1cb39b9193c99f6b097f7494215e885778bfd20cefedb13b1e89f"
ADAPTER = ROOT / "tools/candidate/private_abstract_nominal_pin_normalizer.py"
SHARED_NORMALIZER = ROOT / "tools/candidate/source_span_pin_normalizer.py"
CLOSURE_TOOL = ROOT / "tools/candidate/compare_source_closure.py"

PIN_PROFILE = "private-abstract-nominal-pin-ast-fixture-v1"
PROJECTION_PROFILE = "private-abstract-nominal-projection-v1"
CANDIDATE_PROFILE = "private-abstract-nominal-candidate-capture-v1"
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"

V4_RESULT = ROOT / ".cache/pabs-v4-20261005-01/result.json"
V4_RESULT_SHA256 = "99e50f8aa3381537eabfb2a392175718e8aeacec37fd2f3f5fc4d3a2aa5fcaa8"
V4_RECORD = V4_RESULT.with_name("record.json")
V4_RECORD_SHA256 = "c4ae02c0d6a0e9973753626e13fff56d958731572b0e4fc36e5633022cd633c8"
DIRECT_RESULT = ROOT / ".cache/oracle/verification/visibility-receiver-class-variable-design/preparation/next-frontier/private-abstract-nominal/direct-gap-v1/runs/private-abstract-direct-gap-v1-20261005-01/result.json"
DIRECT_RESULT_SHA256 = "269292055c128257fab33bb46c76682d106c8b7b63438eaafffd659b83123e44"
DIRECT_RECORD = DIRECT_RESULT.with_name("record.json")
DIRECT_RECORD_SHA256 = "e4bef92977b6ef1e1857508e97b7a448d81c0e2ab09e92536b4e27f381e329ca"
PIN03_RESULT = ROOT / ".cache/oracle/vertical-v1-20261005-01/owner-static-method-v1/runs/abstract-class-prefix-pin-20261005-03/pin.result.json"
PIN03_RESULT_SHA256 = "f15579f79e460b63542659f437937422905fbc534b8ad900546838a92f7db19b"
PIN03_RECORD = PIN03_RESULT.with_name("record.json")
PIN03_RECORD_SHA256 = "9ec5d66d33b9d2a633e530167115e95884c8ffd3a1382b9bb499faa4faeda547"

EXACT_IDS = (
    "private-abstract-class-top-level",
    "protected-abstract-class-top-level",
    "private-abstract-class-nested-in-class",
    "protected-abstract-class-nested-in-module",
    "private-abstract-class-after-visibility-newline",
    "private-abstract-comment-newline-before-class",
    "private-ordinary-class-control",
    "direct-abstract-class-control",
    "direct-abstract-class-newline",
    "direct-abstract-class-comment-newline",
    "direct-abstract-class-crlf",
    "private-abstract-class-crlf",
    "nested-abstract-class-in-struct",
    "nested-private-abstract-class-in-struct",
    "generic-abstract-class",
    "private-generic-abstract-class",
    "abstract-subclass",
    "private-abstract-subclass",
)
PIN03_IDS = {
    "direct-abstract-class-crlf",
    "private-abstract-class-crlf",
    "nested-abstract-class-in-struct",
    "nested-private-abstract-class-in-struct",
    "generic-abstract-class",
    "private-generic-abstract-class",
    "abstract-subclass",
    "private-abstract-subclass",
}
COMPLETE_IDS = set(EXACT_IDS)
UNSUPPORTED_IDS = {
    "resolver-private-abstract-class-witness",
    "private-abstract-struct-guard",
    "protected-abstract-struct-guard",
    "protected-abstract-def-in-class-guard",
    "private-abstract-module-syntax-reject",
    "protected-abstract-module-syntax-reject",
    "private-abstract-enum-syntax-reject",
    "protected-abstract-enum-syntax-reject",
    "reversed-abstract-visibility-order-syntax-reject",
}
REJECTED_IDS = {"private-own-line-before-abstract-class"}


class CheckError(RuntimeError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckError(message)


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def file_sha(path: Path) -> str:
    return sha256(path.read_bytes())


def load_json(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def import_file(path: Path, name: str) -> Any:
    spec = importlib.util.spec_from_file_location(name, path)
    require(spec is not None and spec.loader is not None, f"cannot import {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(name, None)
        raise
    return module


def json_bytes(value: Any) -> bytes:
    return json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode("utf-8")


def node_children(node: dict[str, Any]) -> list[dict[str, Any]]:
    return node["children"]


def candidate_walk(root: dict[str, Any]):
    pending = [root]
    while pending:
        node = pending.pop()
        yield node
        pending.extend(reversed(node.get("children", [])))


def pin_walk(root: dict[str, Any]):
    pending = [root]
    while pending:
        node = pending.pop()
        yield node
        pending.extend(reversed([edge["node"] for edge in node["children"]]))


def sha_json_file(path: Path, expected: str, label: str) -> Any:
    raw = path.read_bytes()
    require(sha256(raw) == expected, f"{label} digest changed")
    return json.loads(raw)


def validate_capture(
    result_path: Path,
    result_sha: str,
    record_path: Path,
    record_sha: str,
    *,
    pin03: bool = False,
) -> tuple[dict[str, Any], dict[str, Any]]:
    result_raw = result_path.read_bytes()
    require(sha256(result_raw) == result_sha, f"capture result digest changed: {result_path}")
    record = sha_json_file(record_path, record_sha, f"capture record {record_path}")
    result = json.loads(result_raw)
    if pin03:
        require(record.get("state") == "completed" and record.get("child_exit_code") == 0,
                "Pin03 capture did not complete successfully")
        require(record.get("inputs_stable") is True and record.get("output_within_cap") is True,
                "Pin03 capture input or output bound is not stable")
        stdout_info = record.get("stdout", {})
        stderr_info = record.get("stderr", {})
        stdout = Path(stdout_info.get("path", "")).read_bytes()
        stderr = Path(stderr_info.get("path", "")).read_bytes()
        require(stdout == result_raw and sha256(stdout) == result_sha, "Pin03 stdout differs from result")
        require(not stderr and sha256(stderr) == stderr_info.get("sha256"), "Pin03 stderr is not empty")
        require(record.get("result_validation_error") is None and record.get("tee_error") is None,
                "Pin03 record has a validation or tee error")
    else:
        require(record.get("status") == "completed" and record.get("exit_code") == 0,
                f"capture did not complete successfully: {record_path}")
        require(record.get("post_child_copied_inputs_unchanged") is True and
                record.get("post_child_live_inputs_unchanged") is True,
                f"capture inputs changed during execution: {record_path}")
        run_dir = record_path.parent
        stdout = (run_dir / record.get("stdout_raw", "stdout.raw")).read_bytes()
        stderr = (run_dir / record.get("stderr_raw", "stderr.raw")).read_bytes()
        require(stdout == result_raw and sha256(stdout) == record.get("stdout_sha256"),
                f"capture stdout differs from result: {record_path}")
        require(not stderr and sha256(stderr) == record.get("stderr_sha256"),
                f"capture stderr is not empty: {record_path}")
    return result, record


def capture_rows(result: dict[str, Any], *, pin03: bool = False) -> dict[str, dict[str, Any]]:
    raw_rows = result.get("rows") if pin03 else result.get("cases")
    require(isinstance(raw_rows, list), "capture rows are missing")
    mapped: dict[str, dict[str, Any]] = {}
    for row in raw_rows:
        require(isinstance(row, dict) and isinstance(row.get("id"), str), "malformed capture row")
        require(row["id"] not in mapped, "duplicate capture row ID")
        mapped[row["id"]] = row
    return mapped


def validate_pin_ast(
    ast: dict[str, Any], source: bytes, normalizer: Any, *, rich: bool, expected_nodes: int, label: str
) -> int:
    positions = normalizer.PositionMap(source)
    expected_id = 0
    count = 0
    pending = [ast]
    while pending:
        node = pending.pop()
        count += 1
        expected_keys = {"kind", "location", "end_location", "name_location", "fields", "children"}
        if rich:
            expected_keys.add("id")
        require(set(node) == expected_keys, f"{label}: Pin node keys differ from its captured wire variant")
        require(isinstance(node.get("kind"), str) and node["kind"].startswith("Crystal::"),
                f"{label}: invalid Pin node kind")
        require(isinstance(node.get("fields"), dict) and isinstance(node.get("children"), list),
                f"{label}: invalid Pin fields or children")
        if rich:
            require(type(node["id"]) is int and node["id"] == expected_id,
                    f"{label}: rich Pin IDs are not dense preorder IDs")
            expected_id += 1
        for location_key in ("location", "end_location", "name_location"):
            location = node[location_key]
            if location is None:
                continue
            location_keys = {"line", "column", "byte_offset"}
            if rich:
                location_keys.add("filename")
            require(isinstance(location, dict) and set(location) == location_keys,
                    f"{label}: {location_key} does not match its captured wire variant")
            offset = location.get("byte_offset")
            require(type(offset) is int and 0 <= offset <= len(source), f"{label}: location outside source")
            expected = positions.at(offset)
            if not rich:
                expected.pop("filename")
            require(location == expected, f"{label}: {location_key} coordinates do not match source bytes")
        for edge in node["children"]:
            require(isinstance(edge, dict) and set(edge) == {"edge", "node"} and
                    isinstance(edge["edge"], str) and isinstance(edge["node"], dict),
                    f"{label}: malformed ordered Pin child edge")
        pending.extend(reversed([edge["node"] for edge in node["children"]]))
    require(count == expected_nodes, f"{label}: Pin AST node count differs from fixture")
    normalizer.SourceSpanProjector.validate_pin_def_field_schema(ast, DEF_SCHEMA)
    normalizer.SourceSpanProjector.validate_pin_ast_field_schema(ast, AST_SCHEMA)
    return count


def canonical_pin(node: dict[str, Any], *, rich: bool) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in node.items():
        if key == "id" and rich:
            continue
        if key in {"location", "end_location", "name_location"} and isinstance(value, dict) and rich:
            result[key] = {subkey: subvalue for subkey, subvalue in value.items() if subkey != "filename"}
        elif key == "children":
            result[key] = [{"edge": child["edge"], "node": canonical_pin(child["node"], rich=rich)} for child in value]
        elif isinstance(value, dict):
            result[key] = {subkey: subvalue for subkey, subvalue in value.items()}
        else:
            result[key] = value
    return result


def validate_candidate_ast(ast: dict[str, Any], source: bytes, normalizer: Any, label: str) -> int:
    positions = normalizer.PositionMap(source)
    count = 0
    ids: list[int] = []
    pending = [ast]
    while pending:
        node = pending.pop()
        count += 1
        require(set(node) == {"id", "kind", "location", "end_location", "name_location", "fields", "children"},
                f"{label}: candidate AST node keys differ from the selected full-AST profile")
        require(type(node["id"]) is int and node["id"] == len(ids), f"{label}: candidate IDs are not dense preorder")
        ids.append(node["id"])
        require(isinstance(node["kind"], str) and node["kind"].startswith("Crystal::") and
                isinstance(node["fields"], dict) and isinstance(node["children"], list),
                f"{label}: malformed candidate AST node")
        for key in ("location", "end_location", "name_location"):
            location = node[key]
            if location is not None:
                require(isinstance(location, dict) and set(location) == {"filename", "line", "column", "byte_offset"},
                        f"{label}: malformed candidate {key}")
                offset = location["byte_offset"]
                require(type(offset) is int and 0 <= offset <= len(source), f"{label}: candidate location outside source")
                require(location == positions.at(offset), f"{label}: candidate {key} coordinates disagree with source")
        for edge in node["children"]:
            require(isinstance(edge, dict) and set(edge) == {"edge", "node"} and
                    isinstance(edge["edge"], str) and isinstance(edge["node"], dict),
                    f"{label}: malformed candidate child edge")
        pending.extend(reversed([edge["node"] for edge in node["children"]]))
    normalizer.SourceSpanProjector.validate_pin_def_field_schema(ast, DEF_SCHEMA)
    normalizer.SourceSpanProjector.validate_pin_ast_field_schema(ast, AST_SCHEMA)
    return count


def validate_candidate_raw(root: dict[str, Any], source: bytes, label: str) -> tuple[int, list[int]]:
    """Validate the candidate capture's raw arena tree before projection."""
    pending = [root]
    refs: list[int] = []
    while pending:
        node = pending.pop()
        require(isinstance(node, dict) and isinstance(node.get("kind"), str),
                f"{label}: malformed raw candidate node")
        ref = node.get("ref")
        require(type(ref) is int and ref >= 0, f"{label}: raw candidate ref is invalid")
        refs.append(ref)
        span = node.get("span")
        require(isinstance(span, list) and len(span) == 2 and
                all(type(offset) is int for offset in span) and
                0 <= span[0] <= span[1] <= len(source),
                f"{label}: raw candidate span is outside source")
        children = node.get("children")
        require(isinstance(children, list) and all(isinstance(child, dict) for child in children),
                f"{label}: raw candidate children are malformed")
        pending.extend(reversed(children))
    require(len(refs) == len(set(refs)), f"{label}: duplicate raw candidate refs")
    require(sorted(refs) == list(range(len(refs))), f"{label}: raw candidate refs are not dense")
    return len(refs), refs


def all_candidate_nodes(root: dict[str, Any]) -> list[dict[str, Any]]:
    return list(candidate_walk(root))


def class_node(root: dict[str, Any]) -> dict[str, Any]:
    matches = [node for node in candidate_walk(root) if node.get("kind") == "ClassDef"]
    require(len(matches) == 1, "selected raw tree does not contain exactly one ClassDef")
    return matches[0]


def reject_projection(adapter: Any, source: bytes, raw: dict[str, Any], label: str, *,
                      message: str | None = None, selector: str = PROJECTION_PROFILE,
                      def_schema: str = DEF_SCHEMA, ast_schema: str = AST_SCHEMA) -> None:
    try:
        adapter.project_candidate_tree(
            source, raw, private_abstract_nominal_schema=selector,
            def_field_schema=def_schema, ast_field_schema=ast_schema,
        )
    except adapter.ProjectionError as error:
        if message is not None:
            require(message in str(error), f"{label}: wrong rejection reason: {error}")
        return
    raise CheckError(f"{label}: forged or out-of-profile input was accepted")


def check_capture_lineage(fixture: dict[str, Any]) -> tuple[dict[str, dict[str, Any]], Any, Any]:
    capture_specs = [
        (V4_RESULT, V4_RESULT_SHA256, V4_RECORD, V4_RECORD_SHA256, False),
        (DIRECT_RESULT, DIRECT_RESULT_SHA256, DIRECT_RECORD, DIRECT_RECORD_SHA256, False),
        (PIN03_RESULT, PIN03_RESULT_SHA256, PIN03_RECORD, PIN03_RECORD_SHA256, True),
    ]
    capture_maps: list[tuple[dict[str, dict[str, Any]], bool]] = []
    for result_path, result_sha, record_path, record_sha, pin03 in capture_specs:
        result, _record = validate_capture(result_path, result_sha, record_path, record_sha, pin03=pin03)
        capture_maps.append((capture_rows(result, pin03=pin03), pin03))

    observed_capture_tuples = [
        (row.get("label"), row.get("result_path"), row.get("result_sha256"), row.get("record_path"), row.get("record_sha256"))
        for row in fixture.get("captures", [])
    ]
    expected_capture_tuples = [
        ("pabs-v4-20261005-01", ".cache/pabs-v4-20261005-01/result.json", V4_RESULT_SHA256,
         ".cache/pabs-v4-20261005-01/record.json", V4_RECORD_SHA256),
        ("private-abstract-direct-gap-v1-20261005-01",
         ".cache/oracle/verification/visibility-receiver-class-variable-design/preparation/next-frontier/private-abstract-nominal/direct-gap-v1/runs/private-abstract-direct-gap-v1-20261005-01/result.json",
         DIRECT_RESULT_SHA256,
         ".cache/oracle/verification/visibility-receiver-class-variable-design/preparation/next-frontier/private-abstract-nominal/direct-gap-v1/runs/private-abstract-direct-gap-v1-20261005-01/record.json",
         DIRECT_RECORD_SHA256),
        ("abstract-class-prefix-pin-20261005-03",
         ".cache/oracle/vertical-v1-20261005-01/owner-static-method-v1/runs/abstract-class-prefix-pin-20261005-03/pin.result.json",
         PIN03_RESULT_SHA256,
         ".cache/oracle/vertical-v1-20261005-01/owner-static-method-v1/runs/abstract-class-prefix-pin-20261005-03/record.json",
         PIN03_RECORD_SHA256),
    ]
    require(observed_capture_tuples == expected_capture_tuples, "fixture capture lineage changed")

    indexed: dict[str, dict[str, Any]] = {}
    for row in fixture["rows"]:
        matches: list[tuple[dict[str, Any], bool]] = []
        for rows, pin03 in capture_maps:
            captured = rows.get(row["id"])
            if captured is None:
                continue
            source_sha = captured.get("source_sha256")
            source_bytes = captured.get("source_bytes")
            status = captured.get("status") if pin03 else captured.get("pin_status")
            if source_sha == row["source_sha256"] and source_bytes == row["source_bytes"] and status == row["pin_status"]:
                matches.append((captured, pin03))
        require(bool(matches), f"{row['id']}: no authenticated Pin capture matches source/status")
        if "pin_ast" in row:
            ast_matches = []
            for captured, pin03 in matches:
                captured_ast = captured.get("ast") if pin03 else captured.get("pin_ast")
                if captured_ast is not None and captured_ast == row["pin_ast"]:
                    ast_matches.append(pin03)
            require(bool(ast_matches), f"{row['id']}: fixture AST is not byte-structurally present in its Pin capture")
            require(all(pin03 == (row["id"] in PIN03_IDS) for pin03 in ast_matches),
                    f"{row['id']}: fixture AST uses an unexpected Pin producer lineage")
        indexed[row["id"]] = row
    return indexed, capture_maps, None


def validate_fixture_and_capture(fixture: dict[str, Any], result: dict[str, Any], record: dict[str, Any],
                                 manifest: dict[str, Any], current_manifest: dict[str, Any],
                                 normalizer: Any, closure_tool: Any) -> dict[str, dict[str, Any]]:
    require(fixture.get("schema") == 1 and fixture.get("profile") == PIN_PROFILE and
            fixture.get("projection_profile") == PROJECTION_PROFILE, "unsupported Pin fixture profile/schema")
    require(fixture.get("status") ==
            "immutable measured Pin full-AST fixture; candidate baseline is historical and separate from Pin acceptance" and
            fixture.get("source_encoding") == "UTF-8",
            "fixture status or source encoding is not the frozen contract")
    require(fixture.get("pin") == {"version": "1.21.1", "commit": "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef",
                                   "tree": "730a7bb495489de56f9d9681e2f6fbcf86d64794"},
            "fixture Pin identity changed")
    rows = fixture.get("rows")
    require(isinstance(rows, list) and len(rows) == 28, "fixture row census is not 28")
    ids = [row.get("id") for row in rows]
    require(len(ids) == len(set(ids)), "fixture row IDs are duplicated")
    indexed = {row["id"]: row for row in rows}
    require(set(indexed) == COMPLETE_IDS | UNSUPPORTED_IDS | REJECTED_IDS,
            "fixture row set differs from the measured 28-row corpus")
    require(tuple(fixture.get("exact_projection_ids", [])) == EXACT_IDS,
            "fixture exact-projection roster changed")
    counts = fixture.get("counts", {})
    require(counts == {"rows": 28, "pin_ast_selectors": 22, "selected_pin_asts": 21,
                       "selected_pin_nodes": 89, "exact_projection_pairs": 18,
                       "exact_projection_pin_nodes": 75}, "fixture selected-tree counts changed")
    source_total = 0
    selected_pin_nodes = 0
    selected_accepted = 0
    for row in rows:
        source = row.get("source")
        require(isinstance(source, str), f"{row.get('id')}: source is missing")
        source_bytes = source.encode("utf-8")
        require(row.get("source_bytes") == len(source_bytes) and row.get("source_sha256") == sha256(source_bytes),
                f"{row['id']}: source bytes or digest differ")
        source_total += len(source_bytes)
        selected = row.get("pin_ast_selector")
        require(type(selected) is bool, f"{row['id']}: selector must be boolean")
        if selected:
            if row.get("pin_status") == "Accepted":
                require(isinstance(row.get("pin_ast"), dict), f"{row['id']}: accepted selector lacks AST")
                rich = row["id"] not in PIN03_IDS
                node_count = validate_pin_ast(row["pin_ast"], source_bytes, normalizer, rich=rich,
                                              expected_nodes=row.get("pin_node_count"), label=row["id"])
                selected_pin_nodes += node_count
                selected_accepted += 1
            else:
                require(row.get("pin_status") == "Rejected" and "pin_ast" not in row,
                        f"{row['id']}: non-accepted selector must preserve Pin rejection without AST")
        else:
            require("pin_ast" not in row, f"{row['id']}: unselected row carries an AST")
    require(source_total == 5765, f"fixture aggregate source bytes changed: {source_total}")
    require(selected_accepted == 21 and selected_pin_nodes == 89, "selected Pin AST count/node count differs")
    for capture in fixture["captures"]:
        for path_key, hash_key in (("result_path", "result_sha256"), ("record_path", "record_sha256")):
            path = ROOT / capture[path_key]
            expected = capture[hash_key]
            require(file_sha(path) == expected, f"fixture capture {path_key} digest changed")

    capture_index, _maps, _ = check_capture_lineage(fixture)
    require(set(capture_index) == set(indexed), "Pin capture index lost fixture rows")

    closure_tool.validate_manifest_document(manifest, profile=closure_tool.RECEIVER_SHORTHAND_SOURCE_PROFILE)
    closure_tool.validate_manifest_document(current_manifest,
                                            profile=closure_tool.RECEIVER_SHORTHAND_SOURCE_PROFILE)
    closure_tool.verify_current_inputs(current_manifest, ROOT,
                                       profile=closure_tool.RECEIVER_SHORTHAND_SOURCE_PROFILE)
    require(current_manifest.get("closure_sha256") == manifest.get("closure_sha256") and
            current_manifest.get("closure") == manifest.get("closure"),
            "current source manifest differs from the frozen capture member graph or leaf hashes")
    closure = manifest["closure"]
    require(len(closure["members"]) == 61 and closure["counts"]["source_bytes"] == 663584,
            "current source closure does not match the authenticated 61-member inventory")
    expected_closure = {
        "profile": closure_tool.RECEIVER_SHORTHAND_SOURCE_PROFILE,
        "manifest_file_sha256": MANIFEST_FILE_SHA256,
        "manifest_sha256": MANIFEST_SHA256,
        "closure_sha256": CLOSURE_SHA256,
        "head": "801b07701f6c432608e0f7c8c5d7417f710bfc33",
        "source_unit_count": 61,
        "source_bytes": 663584,
    }
    require(result.get("source_closure") == expected_closure, "candidate source_closure differs from manifest-v2")
    require(result.get("schema") == 1 and result.get("profile") == CANDIDATE_PROFILE and
            result.get("candidate") == "AdamasV2", "candidate result identity changed")
    require(result.get("fixture_sha256") == FIXTURE_SHA256, "candidate result is bound to a different fixture")
    require(result.get("case_count") == 28 and result.get("ast_selector_count") == 22 and
            result.get("aggregate_source_bytes") == source_total, "candidate result census differs from fixture")
    require(record.get("schema") == 1 and record.get("profile") == CANDIDATE_PROFILE and
            record.get("status") == "completed" and record.get("exit_code") == 0,
            "candidate capture record is not successful")
    require(record.get("result_sha256") == RESULT_SHA256 and record.get("result_bytes") == RESULT.stat().st_size,
            "candidate result is not the sealed capture result")
    require(record.get("post_child_copied_inputs_unchanged") is True and
            record.get("post_child_live_inputs_unchanged") is True, "candidate capture inputs changed")
    require(record.get("child_timeout_seconds") == 110 and record.get("combined_output_cap_bytes") == 1048576 and
            record.get("combined_output_bytes", 1048577) <= 1048576,
            "candidate capture exceeded its recorded process/output bounds")
    require(record.get("bounded_runner_error") is None and record.get("environment_keys_exact") == [
        "CC", "CRYSTAL_CACHE_DIR", "CRYSTAL_LIBRARY_PATH", "CRYSTAL_PATH", "DEVELOPER_DIR", "HOME",
        "LC_ALL", "PATH", "SDKROOT", "TMPDIR",
    ], "candidate capture wrapper/environment contract changed")
    copied = record.get("copied_inputs", {})
    require(copied == {
        "fixture.input.json": {"bytes": FIXTURE.stat().st_size, "sha256": FIXTURE_SHA256},
        "private_abstract_nominal_candidate_v1.cr": {"bytes": 8543,
            "sha256": "597ba06431aa00de14968d33fbd9c2634cc1765f0ca55e328b80ad16dcb7b2e5"},
        "source-closure-manifest.input.json": {"bytes": MANIFEST.stat().st_size,
            "sha256": MANIFEST_FILE_SHA256},
    }, "candidate capture copied inputs differ from the authenticated snapshot")
    candidate_rows = result.get("cases")
    require(isinstance(candidate_rows, list) and len(candidate_rows) == 28, "candidate row census is not 28")
    require([row.get("id") for row in candidate_rows] == ids, "candidate rows differ in order from Pin fixture")
    status_counts = Counter(row.get("candidate_status") for row in candidate_rows)
    require(status_counts == Counter({"Complete": 18, "Unsupported": 9, "Rejected": 1}),
            f"candidate status census changed: {status_counts}")
    rows_by_id = {row["id"]: row for row in candidate_rows}
    for case_id in COMPLETE_IDS:
        row = rows_by_id[case_id]
        require(row.get("candidate_status") == "Complete" and row.get("candidate_tree_present") is True and
                row.get("candidate_diagnostic") is None and isinstance(row.get("candidate_ast"), dict),
                f"{case_id}: expected Complete selected AST")
    for case_id in UNSUPPORTED_IDS:
        row = rows_by_id[case_id]
        require(row.get("candidate_status") == "Unsupported" and row.get("candidate_tree_present") is False and
                row.get("candidate_ast") is None and isinstance(row.get("candidate_diagnostic"), dict),
                f"{case_id}: expected tree-free Unsupported guard/status row")
    for case_id in REJECTED_IDS:
        row = rows_by_id[case_id]
        require(row.get("candidate_status") == "Rejected" and row.get("candidate_tree_present") is False and
                row.get("candidate_ast") is None and row.get("candidate_diagnostic", {}).get("code") == "UnexpectedToken",
                f"{case_id}: expected observed own-line visibility rejection")
    resolver = rows_by_id["resolver-private-abstract-class-witness"]
    require(resolver["candidate_diagnostic"].get("code") == "UnsupportedSyntax" and
            resolver["candidate_diagnostic"].get("range") == [1638, 4724],
            "resolver status-only witness no longer has the authenticated bounded result")
    record_counts = record.get("outcomes", {}).get("candidate_status_counts")
    require(record_counts == {"Complete": 18, "Rejected": 1, "Unsupported": 9},
            "candidate record status census differs from the result")
    return indexed


def compare_selected(adapter: Any, normalizer: Any, fixture_rows: dict[str, dict[str, Any]],
                     result: dict[str, Any]) -> tuple[int, int]:
    result_rows = {row["id"]: row for row in result["cases"]}
    total_pin_nodes = 0
    total_candidate_refs = 0
    for case_id in EXACT_IDS:
        pin_row = fixture_rows[case_id]
        candidate_row = result_rows[case_id]
        source = pin_row["source"].encode("utf-8")
        wire = candidate_row["candidate_ast"]
        require(pin_row["pin_status"] == "Accepted" and pin_row["pin_ast_selector"] is True,
                f"{case_id}: exact-pair Pin row is not selected/accepted")
        pin_ast = pin_row["pin_ast"]
        pin_count = validate_pin_ast(pin_ast, source, normalizer, rich=case_id not in PIN03_IDS,
                                     expected_nodes=pin_row["pin_node_count"], label=case_id)
        raw_count, raw_refs = validate_candidate_raw(wire["root"], source, case_id)
        require(wire.get("node_count") == raw_count, f"{case_id}: candidate capture raw node count is false")
        projected = adapter.project_candidate_tree(
            source, wire["root"], private_abstract_nominal_schema=PROJECTION_PROFILE,
            def_field_schema=DEF_SCHEMA, ast_field_schema=AST_SCHEMA,
        )
        require(projected["projected_node_count"] == pin_count, f"{case_id}: projected node count differs")
        projected_count = validate_candidate_ast(projected["ast"], source, normalizer, case_id)
        require(projected_count == pin_count, f"{case_id}: projected AST node count differs from Pin")
        refs = projected.get("candidate_ref_ids")
        require(refs == sorted(raw_refs) and projected.get("candidate_refs_seen") == len(refs),
                f"{case_id}: projector refs are not a dense, complete accounting")
        require(len(refs) == raw_count, f"{case_id}: projector did not consume every candidate node")
        total_pin_nodes += pin_count
        total_candidate_refs += len(refs)
        rich = case_id not in PIN03_IDS
        expected_ast = canonical_pin(pin_ast, rich=rich)
        actual_ast = canonical_pin(projected["ast"], rich=True)
        difference = normalizer.first_difference(actual_ast, expected_ast)
        require(difference is None, f"{case_id}: AST differs after strict captured-transport normalization: {difference}")
    require(total_pin_nodes == 75, f"exact-pair Pin node total changed: {total_pin_nodes}")
    require(total_candidate_refs == 107, f"exact-pair candidate ref total changed: {total_candidate_refs}")
    return total_pin_nodes, total_candidate_refs


def check_projector_falsifiers(adapter: Any, normalizer: Any, fixture_rows: dict[str, dict[str, Any]]) -> int:
    attacks = 0
    def run(case_id: str, label: str, mutate: Any, *, message: str | None = None,
            source_mutator: Any = None) -> None:
        nonlocal attacks
        row = fixture_rows[case_id]
        source = row["source"].encode("utf-8")
        raw = copy.deepcopy(next(item for item in load_json(RESULT)["cases"] if item["id"] == case_id)["candidate_ast"]["root"])
        forged_source = source if source_mutator is None else source_mutator(source, raw)
        mutate(raw)
        reject_projection(adapter, forged_source, raw, label, message=message)
        attacks += 1

    run("private-abstract-class-top-level", "false abstract flag", lambda root: setattr_dict(class_node(root), "is_abstract", False))
    run("private-abstract-class-top-level", "shifted class opening span",
        lambda root: class_node(root)["span"].__setitem__(0, class_node(root)["span"][0] + 1))
    run("private-abstract-class-top-level", "visibility mismatch",
        lambda root: setattr_dict(root, "visibility", "Protected"))
    run("private-abstract-class-top-level", "shortened wrapper end",
        lambda root: root["span"].__setitem__(1, root["span"][1] - 1))

    def reorder_header(root: dict[str, Any]) -> None:
        class_node(root)["children"][0], class_node(root)["children"][1] = (
            class_node(root)["children"][1], class_node(root)["children"][0]
        )
    run("generic-abstract-class", "generic/name header order", reorder_header)

    def rename_type_parameter(root: dict[str, Any]) -> None:
        param_list = next(node for node in candidate_walk(root) if node.get("kind") == "TypeParameterList")
        node_children(param_list)[0]["name"] = "U"
    run("generic-abstract-class", "generic parameter name", rename_type_parameter)

    def duplicate_ref(root: dict[str, Any]) -> None:
        nodes = list(candidate_walk(root))
        nodes[-1]["ref"] = nodes[0]["ref"]
    run("generic-abstract-class", "duplicate candidate ref", duplicate_ref, message="refs must be unique")

    for flag in ("path_is_absolute", "is_struct", "is_abstract"):
        def mutate_type_list(root: dict[str, Any], selected_flag: str = flag) -> None:
            node = next(node for node in candidate_walk(root) if node.get("kind") == "TypeParameterList")
            node[selected_flag] = True
        run("generic-abstract-class", f"TypeParameterList forged {flag}", mutate_type_list,
            message="TypeParameterList flags are not source-authentic")
    for flag in ("path_is_absolute", "is_struct", "is_abstract"):
        def mutate_nominal_body(root: dict[str, Any], selected_flag: str = flag) -> None:
            node = next(node for node in candidate_walk(root) if node.get("kind") == "NominalBody")
            node[selected_flag] = True
        run("generic-abstract-class", f"NominalBody forged {flag}", mutate_nominal_body,
            message="NominalBody flags are not source-authentic")

    def semicolon_source(source: bytes, _root: dict[str, Any]) -> bytes:
        require(source.startswith(b"abstract class "), "semicolon falsifier source drifted")
        return source.replace(b"abstract class ", b"abstract;class ", 1)
    run("direct-abstract-class-control", "semicolon before class", lambda _root: None,
        source_mutator=semicolon_source, message="requires measured whitespace/comment before class")

    def concatenate_source(source: bytes, root: dict[str, Any]) -> bytes:
        require(source.startswith(b"abstract class "), "concatenated-keyword falsifier source drifted")
        changed = source.replace(b"abstract class ", b"abstractclass ", 1)
        for node in candidate_walk(root):
            for field in ("span", "end_span"):
                span = node.get(field)
                if isinstance(span, list):
                    node[field] = [part - 1 if part >= 9 else part for part in span]
        return changed
    run("direct-abstract-class-control", "concatenated abstract/class keyword", lambda _root: None,
        source_mutator=concatenate_source, message="exact source keyword")

    def visibility_newline(source: bytes, _root: dict[str, Any]) -> bytes:
        require(source.startswith(b"private abstract "), "visibility gap falsifier source drifted")
        return source.replace(b"private abstract ", b"private\nabstract ", 1)
    run("private-abstract-class-top-level", "newline in visibility-to-abstract gap", lambda _root: None,
        source_mutator=visibility_newline, message="visibility-to-abstract boundary must be horizontal")

    decoy_source = b"abstract # Wrong\nclass Real\nend\n"
    decoy_raw = copy.deepcopy(next(item for item in load_json(RESULT)["cases"]
                                   if item["id"] == "direct-abstract-class-control")["candidate_ast"]["root"])
    decoy_class = class_node(decoy_raw)
    path = node_children(decoy_class)[0]
    segment = node_children(path)[0]
    segment.update(name="Wrong", span=[11, 16])
    path["span"] = [11, 16]
    decoy_raw["span"] = [0, 31]
    decoy_raw["end_span"] = [28, 31]
    body = node_children(decoy_class)[1]
    body["span"] = [28, 28]
    reject_projection(adapter, decoy_source, decoy_raw, "comment decoy class name")
    attacks += 1

    fake_end_source = b"abstract class A\n# end\n"
    fake_end_root = {
        "ref": 3, "kind": "ClassDef", "span": [0, 22], "end_span": [19, 22],
        "path_is_absolute": False, "is_struct": False, "is_abstract": True,
        "children": [
            {"ref": 1, "kind": "Path", "span": [15, 16], "path_is_absolute": False,
             "is_struct": False, "is_abstract": False, "children": [
                 {"ref": 0, "kind": "PathSegment", "span": [15, 16], "name": "A",
                  "path_is_absolute": False, "is_struct": False, "is_abstract": False, "children": []}]},
            {"ref": 2, "kind": "NominalBody", "span": [19, 19], "path_is_absolute": False,
             "is_struct": False, "is_abstract": False, "children": []},
        ],
    }
    reject_projection(adapter, fake_end_source, fake_end_root, "comment-owned end token",
                      message="abstract ClassDef body contains unmeasured content before end")
    attacks += 1

    generic_row = fixture_rows["generic-abstract-class"]
    generic_candidate = next(item for item in load_json(RESULT)["cases"] if item["id"] == "generic-abstract-class")
    generic_source = generic_row["source"].encode("utf-8")
    for selector, def_schema, ast_schema in (
        (None, DEF_SCHEMA, AST_SCHEMA),
        ("unknown-private-abstract-v99", DEF_SCHEMA, AST_SCHEMA),
        (PROJECTION_PROFILE, "shared-types-v1", AST_SCHEMA),
        (PROJECTION_PROFILE, DEF_SCHEMA, "shared-types-v1"),
    ):
        reject_projection(adapter, generic_source, copy.deepcopy(generic_candidate["candidate_ast"]["root"]),
                          "selector/profile isolation", selector=selector, def_schema=def_schema,
                          ast_schema=ast_schema)
        attacks += 1

    legacy_normalizer = normalizer.SourceSpanProjector
    for case_id in ("generic-abstract-class", "private-generic-abstract-class", "abstract-subclass",
                    "private-abstract-subclass"):
        row = fixture_rows[case_id]
        candidate = next(item for item in load_json(RESULT)["cases"] if item["id"] == case_id)
        raw_root = candidate["candidate_ast"]["root"]
        projector = legacy_normalizer(row["source"].encode("utf-8"),
                                      def_field_schema=DEF_SCHEMA, ast_field_schema=AST_SCHEMA)
        try:
            projector.project(copy.deepcopy(raw_root))
        except normalizer.ProjectionError as error:
            require("generic/superclass ClassDef is outside this exact SourceSpan grammar" in str(error),
                    f"legacy profile rejected {case_id} for an unrelated reason: {error}")
        else:
            raise CheckError(f"legacy shared projector unexpectedly admitted {case_id}")
        attacks += 1
    return attacks


def setattr_dict(node: dict[str, Any], key: str, value: Any) -> None:
    node[key] = value


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--current-source-manifest",
        type=Path,
        help="freshly enumerated manifest used to authenticate live sources after HEAD/worktree changes",
    )
    args = parser.parse_args()
    require(file_sha(FIXTURE) == FIXTURE_SHA256, "Pin fixture digest changed")
    require(file_sha(RESULT) == RESULT_SHA256, "candidate result digest changed")
    require(file_sha(RECORD) == RECORD_SHA256, "candidate record digest changed")
    require(file_sha(MANIFEST) == MANIFEST_FILE_SHA256, "current source manifest digest changed")
    fixture = load_json(FIXTURE)
    result = load_json(RESULT)
    record = load_json(RECORD)
    manifest = load_json(MANIFEST)
    current_manifest_path = args.current_source_manifest.resolve() if args.current_source_manifest else MANIFEST
    current_manifest = load_json(current_manifest_path)
    normalizer = import_file(SHARED_NORMALIZER, "private_abstract_shared_source_span_normalizer")
    adapter = import_file(ADAPTER, "private_abstract_nominal_pin_normalizer")
    closure_tool = import_file(CLOSURE_TOOL, "private_abstract_source_closure_tool")

    fixture_rows = validate_fixture_and_capture(fixture, result, record, manifest, current_manifest,
                                                normalizer, closure_tool)
    pin_nodes, candidate_refs = compare_selected(adapter, normalizer, fixture_rows, result)
    attack_count = check_projector_falsifiers(adapter, normalizer, fixture_rows)
    print(
        "private-abstract-nominal projection check: "
        f"28 rows, 18 exact AST pairs/{pin_nodes} Pin nodes/{candidate_refs} candidate refs, "
        f"9 Unsupported + 1 Rejected guard/status rows, {attack_count} adversarial checks PASS"
    )


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        print(f"private-abstract-nominal projection check FAILED: {error}", file=sys.stderr)
        raise
