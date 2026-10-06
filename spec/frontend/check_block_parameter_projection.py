#!/usr/bin/env python3
"""Validate the frozen Block-parameter Pin projection and source-owned wire guards."""
from __future__ import annotations

import argparse
import copy
import hashlib
import importlib.util
import json
import math
import os
import re
import sys
import subprocess
from pathlib import Path
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
CHECKER_PATH = Path(__file__).resolve()
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
BLOCK_HELPER_PATH = ROOT / "tools/candidate/source_span_block_parameter_projection.py"
FIXTURE_PATH = ROOT / "spec/frontend/fixtures/parser_block_parameter/call_block_params_pin_ast_v1.json"
FIXTURE_SHA256 = "44d6e42a8bb63d5a66212c1a85816aaf986d1661dd708a7b2a477e89a2f705a5"
PIN_COMMIT = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
CAPTURE_LABEL = "call-block-params-candidate-20261006-02"
CAPTURE_HEAD = "c4d5928a9e442c721208e185ba9afdf7d75d4344"
CAPTURE_RECORD_SHA256 = "f827d0a5462e43baaf7d4c8ce8beb2d706b931b9a1f4e0b43ef449d5f9e47e38"
CAPTURE_PRECHILD_SHA256 = "0b116b834548671893ccd2823cbeb84ef218dd2a39cfad269beb1aeb9c1aa16d"
CAPTURE_INDEX_SHA256 = "fb4435dda1b5ac855c81127156d34fdba0c252e98205693c102dd028e7440080"
PROFILE = "call-block-params-full-ast-v1"
AST_SCHEMA = "call-block-params-v1"
DEF_SCHEMA = "call-block-full-ast-v1"
ROW_IDS = (
    "one-authored-block-parameter",
    "ordered-two-authored-parameters",
    "nested-shadowed-block-parameters",
    "zero-parameter-compatibility",
    "postfix-if-block-condition",
    "postfix-unless-block-condition",
    "return-postfix-block-condition",
)
ROW_FACTS = {
    "one-authored-block-parameter": (92, 8, "ce6684a8e758080de2301b4d4f2e716a1d9ff20c404a8990cc57f9231bb1b381"),
    "ordered-two-authored-parameters": (104, 11, "5b4a61cc8a3c311e6816e0bafaf6e8e79c1d5e20dfe957d927d96e2c9e79f3ab"),
    "nested-shadowed-block-parameters": (163, 17, "08550f29ff53d0429ce9a5a6c3d9dc22964c3216f179b7bf0d3a1fe4dd86aa36"),
    "zero-parameter-compatibility": (80, 7, "73a3a8d51c3d1164d10f68fe72512a4ec2352c6d5f6fd0130773b1ddd83f0669"),
    "postfix-if-block-condition": (103, 12, "c2415387e287e7ff30af186e7c49eb2d00bacb26a61a9bde5bd798670dd17e79"),
    "postfix-unless-block-condition": (111, 12, "2f81cc6d9e12d01404c780226841e1c811a8d48fe0af182138d7c4b2494e12e9"),
    "return-postfix-block-condition": (118, 13, "89814fd6414d10339943e87269ab8690c308126eb469cba5566c9982f7e11f10"),
}


class CheckFailure(RuntimeError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckFailure(message)


def sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def strict_pairs(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise CheckFailure(f"duplicate JSON object key: {key}")
        result[key] = value
    return result


def reject_constant(value: str) -> None:
    raise CheckFailure(f"non-finite JSON constant is forbidden: {value}")


def strict_json(data: bytes, label: str) -> Any:
    try:
        value = json.loads(data.decode("utf-8"), object_pairs_hook=strict_pairs, parse_constant=reject_constant)
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise CheckFailure(f"{label}: invalid UTF-8 JSON: {error}") from error
    pending = [value]
    while pending:
        current = pending.pop()
        if isinstance(current, float):
            if not math.isfinite(current):
                raise CheckFailure(f"{label}: non-finite JSON number is forbidden")
        elif isinstance(current, dict):
            pending.extend(current.values())
        elif isinstance(current, list):
            pending.extend(current)
    return value


def import_normalizer() -> Any:
    spec = importlib.util.spec_from_file_location("source_span_pin_normalizer", NORMALIZER_PATH)
    require(spec is not None and spec.loader is not None, "cannot load SourceSpan projector")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def import_block_helper() -> Any:
    spec = importlib.util.spec_from_file_location("source_span_block_parameter_projection", BLOCK_HELPER_PATH)
    require(spec is not None and spec.loader is not None, "cannot load Block-parameter projector")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def projector_for(normalizer: Any, source: bytes, *, block_parameters: bool = True) -> Any:
    """Build the generic AST projector, opting into Block metadata explicitly."""
    kwargs: dict[str, Any] = {
        "def_field_schema": DEF_SCHEMA,
        "ast_field_schema": "generic-types-v2",
    }
    if block_parameters:
        kwargs["block_parameter_schema"] = AST_SCHEMA
    return normalizer.SourceSpanProjector(source, **kwargs)


def pin_walk(node: dict[str, Any]):
    yield node
    for child in node.get("children", []):
        yield from pin_walk(child["node"])


def raw_walk(node: dict[str, Any]):
    yield node
    for child in node.get("children", []):
        yield from raw_walk(child)


def load_fixture(path: Path) -> tuple[dict[str, Any], dict[str, dict[str, Any]], bytes]:
    raw = path.read_bytes()
    require(sha(raw) == FIXTURE_SHA256, "tracked seven-row fixture hash changed")
    document = strict_json(raw, "fixture")
    require(
        isinstance(document, dict)
        and set(document) == {
            "schema", "profile", "projection_profile", "status", "source_encoding", "pin",
            "captures", "counts", "rows",
        }
        and document.get("schema") == 1
        and type(document.get("schema")) is int
        and document.get("profile") == PROFILE
        and document.get("projection_profile") == AST_SCHEMA
        and document.get("pin", {}).get("commit") == PIN_COMMIT
        and document.get("pin", {}).get("tree") == "730a7bb495489de56f9d9681e2f6fbcf86d64794"
        and document.get("source_encoding") == "UTF-8, LF, final LF",
        "fixture envelope/profile/Pin lineage differs from the reviewed contract",
    )
    require(document.get("status") == "PIN_CAPTURED_CANDIDATE_PENDING", "fixture status changed unexpectedly")
    require(document.get("counts") == {"rows": 7, "accepted_pin_asts": 7, "pin_nodes": 80, "source_bytes": 771},
            "fixture aggregate counts changed")
    rows = document.get("rows")
    require(isinstance(rows, list) and tuple(row.get("id") for row in rows) == ROW_IDS,
            "fixture row roster/order changed")
    indexed: dict[str, dict[str, Any]] = {}
    total_nodes = 0
    total_bytes = 0
    for row in rows:
        row_id = row["id"]
        expected_bytes, expected_nodes, expected_sha = ROW_FACTS[row_id]
        source = row.get("source")
        pin_ast = row.get("pin_ast")
        require(isinstance(source, str) and isinstance(pin_ast, dict), f"{row_id}: missing source/Pin tree")
        source_bytes = source.encode("utf-8")
        count = sum(1 for _ in pin_walk(pin_ast))
        ids = [node.get("id") for node in pin_walk(pin_ast)]
        require(
            len(source_bytes) == expected_bytes
            and row.get("source_bytes") == expected_bytes
            and sha(source_bytes) == expected_sha == row.get("source_sha256")
            and row.get("pin_status") == "Accepted"
            and row.get("pin_root_kind") == "Crystal::ClassDef"
            and pin_ast.get("kind") == "Crystal::ClassDef"
            and count == expected_nodes == row.get("pin_node_count")
            and sorted(ids) == list(range(count)),
            f"{row_id}: source identity or complete Pin tree accounting mismatch",
        )
        require(source.endswith("\n") and "\r" not in source, f"{row_id}: source is not the frozen LF form")
        indexed[row_id] = row
        total_nodes += count
        total_bytes += len(source_bytes)
    require(total_nodes == 80 and total_bytes == 771, "aggregate fixture node/source count mismatch")
    return document, indexed, raw


def _byte_pair(value: Any, source_len: int, label: str) -> tuple[int, int]:
    require(
        isinstance(value, list) and len(value) == 2
        and type(value[0]) is int and type(value[1]) is int
        and 0 <= value[0] <= value[1] <= source_len,
        f"{label}: expected bounded half-open byte pair",
    )
    return value[0], value[1]


def pin_blocks(pin_root: dict[str, Any]) -> list[dict[str, Any]]:
    return [node for node in pin_walk(pin_root) if node.get("kind") == "Crystal::Block"]


def pin_block_parameters(block: dict[str, Any], source: bytes, label: str) -> list[dict[str, Any]]:
    children = block.get("children")
    require(isinstance(children, list), f"{label}: Pin Block has no child list")
    argument_nodes = [child["node"] for child in children if isinstance(child, dict) and child.get("edge", "").startswith("args[")]
    for index, node in enumerate(argument_nodes):
        require(
            node.get("kind") == "Crystal::Var"
            and isinstance(node.get("fields"), dict)
            and isinstance(node["fields"].get("name"), str)
            and node.get("end_location") is None
            and node.get("name_location") is None,
            f"{label}: Pin parameter {index} is not an authored source-located Var",
        )
    parameters: list[dict[str, Any]] = []
    for node in argument_nodes:
        name = node["fields"]["name"]
        start = node["location"]["byte_offset"]
        end = start + len(name.encode("utf-8"))
        require(source[start:end].decode("utf-8") == name, f"{label}: Pin Var parameter does not own its source name")
        parameters.append({"name": name, "name_span": [start, end]})
    return parameters


def expected_header(
    block: dict[str, Any], parameters: list[dict[str, Any]], source: bytes, label: str
) -> list[int] | None:
    do_start = block["location"]["byte_offset"]
    end_start = block["end_location"]["byte_offset"]
    require(source[do_start:do_start + 2] == b"do", f"{label}: Pin Block does not start at do")
    cursor = do_start + 2
    while cursor < end_start and source[cursor] in b" \t":
        cursor += 1
    if not parameters:
        require(cursor >= end_start or source[cursor:cursor + 1] != b"|", f"{label}: zero-parameter Pin Block has a pipe header")
        return None
    require(cursor < end_start and source[cursor:cursor + 1] == b"|", f"{label}: parameterized Pin Block has no opening pipe")
    close = source.find(b"|", cursor + 1, end_start)
    require(close >= 0, f"{label}: parameterized Pin Block has no closing pipe")
    header = source[cursor + 1:close]
    observed = re.fullmatch(rb"[ \t]*([A-Za-z_][A-Za-z0-9_]*(?:[ \t]*,[ \t]*[A-Za-z_][A-Za-z0-9_]*)*)[ \t]*", header)
    require(observed is not None, f"{label}: header is outside the simple ordered identifier grammar")
    names = [part.strip(b" \t").decode("ascii") for part in observed.group(1).split(b",")]
    expected_names = [parameter["name"] for parameter in parameters]
    require(names == expected_names and len(names) == len(set(names)), f"{label}: Pin header names/order are inconsistent")
    return [cursor, close + 1]


def validate_raw_tree(source: bytes, raw_root: dict[str, Any], pin_root: dict[str, Any], label: str) -> dict[int, dict[str, Any]]:
    nodes = list(raw_walk(raw_root))
    refs = [node.get("ref") for node in nodes]
    require(all(type(ref) is int and ref >= 0 for ref in refs), f"{label}: invalid raw ref")
    require(len(refs) == len(set(refs)) and sorted(refs) == list(range(len(refs))),
            f"{label}: refs must be unique dense syntax-arena IDs")
    raw_blocks = [node for node in nodes if node.get("kind") == "Block"]
    expected_blocks = pin_blocks(pin_root)
    require(len(raw_blocks) == len(expected_blocks), f"{label}: candidate/Pin Block count differs")
    pin_by_start = {node["location"]["byte_offset"]: node for node in expected_blocks}
    require(len(pin_by_start) == len(expected_blocks), f"{label}: duplicate Pin Block start")
    by_start: dict[int, dict[str, Any]] = {}
    for raw in nodes:
        kind = raw.get("kind")
        require(isinstance(raw.get("children"), list), f"{label}: {kind} children are not an array")
        if kind != "Block":
            require("block_parameters" not in raw and "header_span" not in raw,
                    f"{label}: non-Block node carries Block-only metadata")
            continue
        require(
            set(raw) == {"ref", "kind", "span", "end_span", "path_is_absolute", "is_struct", "is_abstract",
                         "block_parameters", "header_span", "children"},
            f"{label}: Block raw keys do not match call-block-params-v1",
        )
        require(all(raw.get(flag) is False for flag in ("path_is_absolute", "is_struct", "is_abstract")),
                f"{label}: Block flags must remain exact false values")
        start, end = _byte_pair(raw.get("span"), len(source), f"{label} Block span")
        end_start, end_end = _byte_pair(raw.get("end_span"), len(source), f"{label} Block end span")
        require(end_start < end_end and source[end_start:end_end] == b"end" and end == end_end,
                f"{label}: Block/end span does not own its closing end token")
        require(start in pin_by_start and start not in by_start, f"{label}: Block start is foreign or duplicated")
        pin_block = pin_by_start[start]
        # Crystal's Block end_location is anchored at the final scalar of the
        # `end` token, while our raw half-open span owns all three bytes.
        require(end_end - 1 == pin_block["end_location"]["byte_offset"],
                f"{label}: Block closes at a foreign Pin end")
        expected_parameters = pin_block_parameters(pin_block, source, label)
        expected_header_span = expected_header(pin_block, expected_parameters, source, label)
        actual_parameters = raw.get("block_parameters")
        require(isinstance(actual_parameters, list), f"{label}: Block parameter metadata must be an array")
        require(all(isinstance(item, dict) and set(item) == {"name", "name_span"} for item in actual_parameters),
                f"{label}: each parameter row must have exact name/name_span keys")
        require(actual_parameters == expected_parameters, f"{label}: ordered parameter metadata differs from authored Pin Vars")
        header_span = raw.get("header_span")
        if expected_header_span is None:
            require(header_span is None, f"{label}: parameterless Block must have a null header span")
            require(actual_parameters == [], f"{label}: parameterless Block must have an empty parameter list")
        else:
            require(header_span == expected_header_span, f"{label}: header span does not own the exact authored pipes")
            hs, he = _byte_pair(header_span, len(source), f"{label} header span")
            require(source[hs:hs + 1] == b"|" and source[he - 1:he] == b"|", f"{label}: header span excludes a pipe")
            require(all(hs <= p["name_span"][0] < p["name_span"][1] <= he for p in expected_parameters),
                    f"{label}: parameter name escapes its source header")
        # The raw Block children are exclusively its body topology. Parameter
        # Vars are projection-derived metadata and must never become raw nodes.
        require(raw["children"], f"{label}: Block has no body child")
        body_start = min(child.get("span", [len(source), len(source)])[0] for child in raw["children"])
        require(body_start >= (expected_header_span[1] if expected_header_span else start + 2),
                f"{label}: Block body begins inside its do/header region")
        by_start[start] = raw
    for node in nodes:
        if node.get("kind") == "CallWithBlock":
            children = node["children"]
            require(len(children) == 2 and [child.get("kind") for child in children] == ["Call", "Block"],
                    f"{label}: CallWithBlock children must be exactly receiver Call then Block")
    return by_start


def validate_envelope(
    wire: dict[str, Any], row_id: str, row: dict[str, Any], expected_status: str
) -> dict[str, Any]:
    source = row["source"].encode("utf-8")
    require(
        set(wire) == {"schema", "candidate", "ast_field_schema", "cases"}
        and type(wire.get("schema")) is int and wire.get("schema") == 1
        and wire.get("candidate") == "AdamasV2",
            f"{row_id}: candidate wire schema/producer mismatch")
    require(wire.get("ast_field_schema") == AST_SCHEMA, f"{row_id}: candidate wire lost the new AST schema tag")
    cases = wire.get("cases")
    require(isinstance(cases, list) and len(cases) == 1, f"{row_id}: expected exactly one candidate case")
    case = cases[0]
    require(
        isinstance(case, dict)
        and set(case) == {"name", "status", "tree"}
        and case.get("name") == "source-span",
        f"{row_id}: candidate case identity or exact fields mismatch",
    )
    require(case.get("status") == expected_status == "Complete", f"{row_id}: intended witness is not Complete")
    tree = case.get("tree")
    require(isinstance(tree, dict), f"{row_id}: Complete case omitted its tree")
    require(set(tree) == {"source_sha256", "node_count", "root"},
            f"{row_id}: tree envelope fields changed")
    require(tree.get("source_sha256") == row["source_sha256"], f"{row_id}: tree source SHA mismatch")
    require(type(tree.get("node_count")) is int and isinstance(tree.get("root"), dict),
            f"{row_id}: malformed tree envelope")
    require(tree["root"].get("kind") == "ClassDef", f"{row_id}: candidate root must remain a whole ClassDef")
    return tree


def project_and_compare(normalizer: Any, source: bytes, root: dict[str, Any], pin_root: dict[str, Any], label: str) -> int:
    projector = projector_for(normalizer, source)
    projected = projector.project(root)
    difference = normalizer.first_difference(projected["ast"], pin_root)
    require(difference is None, f"{label}: recursive Pin AST mismatch: {difference}")
    require(projected["projected_node_count"] == sum(1 for _ in pin_walk(pin_root)),
            f"{label}: projected node count differs from Pin")
    require(projected["candidate_refs_seen"] == len(list(raw_walk(root))),
            f"{label}: projector candidate-ref census differs from raw tree")
    return projected["projected_node_count"]


def expect_projector_rejects(normalizer: Any, source: bytes, root: dict[str, Any], label: str) -> None:
    try:
        projector_for(normalizer, source).project(root)
    except normalizer.ProjectionError:
        return
    raise CheckFailure(f"projection accepted forged wire mutation: {label}")


def confined_path(path: Path, anchor: Path, *, directory: bool, label: str) -> Path:
    """Resolve a capture member without accepting symlinked path components."""
    anchor = anchor.resolve(strict=True)
    lexical = Path(os.path.abspath(path if path.is_absolute() else ROOT / path))
    try:
        relative = lexical.relative_to(anchor)
    except ValueError as error:
        raise CheckFailure(f"{label}: path escapes the authenticated capture root") from error
    cursor = anchor
    for component in relative.parts:
        cursor = cursor / component
        require(not cursor.is_symlink(), f"{label}: symlinked capture path is forbidden")
    try:
        resolved = lexical.resolve(strict=True)
    except OSError as error:
        raise CheckFailure(f"{label}: capture path is missing: {error}") from error
    try:
        resolved.relative_to(anchor)
    except ValueError as error:
        raise CheckFailure(f"{label}: resolved path escapes the authenticated capture root") from error
    if directory:
        require(resolved.is_dir(), f"{label}: expected a capture directory")
    else:
        require(resolved.is_file(), f"{label}: expected a regular capture file")
    return resolved


def snapshot_digest(rows: list[dict[str, Any]]) -> str:
    return sha(json.dumps(rows, sort_keys=True, separators=(",", ":")).encode("utf-8"))


def validate_capture_receipt(
    capture_dir: Path,
    index_raw: bytes,
    index: dict[str, Any],
    index_rows: list[dict[str, Any]],
    rows: dict[str, dict[str, Any]],
    fixture_raw: bytes,
    capture_anchor: Path,
) -> tuple[dict[str, Any], dict[str, Any], dict[str, Any]]:
    """Authenticate the immutable capture transport before trusting its wires."""
    require(capture_dir.name == CAPTURE_LABEL, "capture label differs from the frozen receipt")
    record_path = confined_path(capture_dir / "record.json", capture_anchor, directory=False, label="capture record")
    prechild_path = confined_path(capture_dir / "prechild.json", capture_anchor, directory=False, label="capture prechild")
    record_raw = record_path.read_bytes()
    prechild_raw = prechild_path.read_bytes()
    require(sha(record_raw) == CAPTURE_RECORD_SHA256, "capture record hash differs from the authenticated terminal receipt")
    require(sha(prechild_raw) == CAPTURE_PRECHILD_SHA256, "prechild hash differs from the authenticated terminal receipt")
    require(sha(index_raw) == CAPTURE_INDEX_SHA256, "capture index hash differs from the authenticated terminal receipt")
    record = strict_json(record_raw, "capture record")
    prechild = strict_json(prechild_raw, "capture prechild")

    require(
        isinstance(record, dict)
        and record.get("schema") == 1
        and record.get("profile") == "call-block-params-candidate-capture-v1"
        and record.get("label") == CAPTURE_LABEL
        and record.get("state") == "transport_completed_validation_pending"
        and record.get("child_launched") is True,
        "capture record does not authenticate one complete launched run",
    )
    require(
        isinstance(prechild, dict)
        and prechild.get("schema") == 1
        and prechild.get("profile") == "call-block-params-candidate-prechild-v1"
        and prechild.get("label") == CAPTURE_LABEL
        and prechild.get("child_launched") is False,
        "prechild identity/profile mismatch",
    )
    require(record.get("head_before") == record.get("head_after") == prechild.get("head") == CAPTURE_HEAD,
            "capture crossed a Git HEAD change or differs from the frozen revision")
    try:
        live_head = subprocess.run(
            ["git", "rev-parse", "HEAD"], cwd=ROOT, check=True, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, timeout=5,
        ).stdout.decode("ascii").strip()
    except (OSError, subprocess.SubprocessError, UnicodeDecodeError) as error:
        raise CheckFailure(f"cannot verify live capture HEAD: {error}") from error
    # HEAD identifies when the immutable capture was made. A later docs-only
    # commit does not alter the captured producer bytes; live input hashing
    # below is the freshness authority for this replay.

    require(record.get("fixture_path") == str(FIXTURE_PATH.resolve())
            and record.get("fixture_sha256") == sha(fixture_raw)
            and prechild.get("fixture") == {
                "path": str(FIXTURE_PATH.resolve()), "sha256": sha(fixture_raw), "row_count": len(ROW_IDS),
            }, "record/prechild fixture binding differs")
    require(record.get("index_path") == str((capture_dir / "capture.index.json").resolve())
            and record.get("index_sha256") == sha(index_raw)
            and record.get("prechild_path") == str(prechild_path)
            and record.get("prechild_sha256") == sha(prechild_raw),
            "record does not bind the exact prechild and index artifacts")
    require(record.get("exporter_path") == str((ROOT / "tools/candidate/source_span_candidate_wire.cr").resolve())
            and record.get("helper_path") == str((ROOT / "tools/candidate/source_span_block_parameter_projection.py").resolve())
            and record.get("normalizer_path") == str(NORMALIZER_PATH.resolve())
            and record.get("block_projection_path") == str((ROOT / "tools/candidate/source_span_block_projection.py").resolve())
            and record.get("compare_path") == str((ROOT / "tools/candidate/compare_parser_slice.py").resolve())
            and record.get("capture_runner_path") == str((ROOT / ".cache/oracle/verification/call-attached-block/block-parameter-candidate/capture_block_parameter_candidate.py").resolve())
            and record.get("final_gate_path") == str((ROOT / ".cache/oracle/verification/call-attached-block/block-parameter-final-gates/block_parameter_final_gate.py").resolve()),
            "record tool path roster differs from the reviewed capture contract")

    limits = {
        "per_child_timeout_seconds": 115,
        "whole_run_timeout_seconds": 360,
        "postprocessing_reserve_seconds": 15,
        "combined_raw_output_cap_bytes": 1_048_576,
        "whole_run_timeout_is_enforced": True,
    }
    require(record.get("limits") == limits and prechild.get("limits") == limits,
            "capture bounds differ from the frozen run contract")
    env_keys = ["CRYSTAL_CACHE_DIR", "CRYSTAL_PATH", "DEVELOPER_DIR", "HOME", "LC_ALL", "LLVM_CONFIG", "PATH", "SDKROOT", "TEMP", "TMP", "TMPDIR"]
    require(record.get("private_env_keys") == env_keys and prechild.get("private_env_keys") == env_keys
            and sorted((record.get("private_env_paths") or {}).keys()) == env_keys
            and record.get("private_env_paths") == prechild.get("private_env_paths"),
            "capture private environment key set/binding differs")

    before = record.get("input_snapshot_before")
    after = record.get("input_snapshot_after")
    pre_snapshot = prechild.get("input_snapshot")
    require(isinstance(before, list) and before == after == pre_snapshot,
            "record/prechild input snapshots are not identical")
    require(record.get("inputs_stable") is True and len(before) == 2252
            and record.get("input_count") == prechild.get("input_count") == len(before),
            "capture input closure is incomplete or unstable")
    expected_snapshot_hash = snapshot_digest(before)
    require(record.get("input_snapshot_before_sha256") == expected_snapshot_hash
            and record.get("input_snapshot_after_sha256") == expected_snapshot_hash
            and prechild.get("input_snapshot_sha256") == expected_snapshot_hash,
            "capture input snapshot digest mismatch")
    previous_path = ""
    seen_paths: set[str] = set()
    captured_checker: dict[str, Any] | None = None
    for item in before:
        require(isinstance(item, dict) and set(item) == {"path", "bytes", "sha256"}
                and type(item["bytes"]) is int and item["bytes"] >= 0
                and type(item["sha256"]) is str and re.fullmatch(r"[0-9a-f]{64}", item["sha256"]),
                "malformed capture input snapshot row")
        path_text = item["path"]
        require(type(path_text) is str and path_text.startswith("/") and path_text > previous_path
                and path_text not in seen_paths,
                "capture input paths are not unique absolute sorted paths")
        previous_path = path_text
        seen_paths.add(path_text)
        path = Path(path_text)
        require(path.is_file(), f"captured input is no longer a file: {path_text}")
        if path.resolve() == CHECKER_PATH:
            # This checker was edited after the immutable candidate capture to
            # add receipt validation. Preserve the captured checker identity
            # from the authenticated snapshot, but report the live validator
            # revision separately instead of invalidating producer evidence.
            captured_checker = item
            continue
        data = path.read_bytes()
        require(len(data) == item["bytes"] and sha(data) == item["sha256"],
                f"captured input changed since candidate run: {path_text}")
    require(captured_checker is not None, "capture snapshot did not bind the validation checker")

    snapshot_by_path = {item["path"]: item for item in before}
    explicit_tools = (
        ("exporter_path", "exporter_sha256"), ("helper_path", "helper_sha256"),
        ("normalizer_path", "normalizer_sha256"), ("block_projection_path", "block_projection_sha256"),
        ("compare_path", "compare_sha256"), ("capture_runner_path", "capture_runner_sha256"),
        ("final_gate_path", "final_gate_sha256"),
    )
    for path_field, hash_field in explicit_tools:
        tool_path = record.get(path_field)
        require(type(tool_path) is str and tool_path in snapshot_by_path
                and record.get(hash_field) == snapshot_by_path[tool_path]["sha256"],
                f"capture tool identity is not bound by the input snapshot: {path_field}")

    pin = record.get("pin_identity")
    require(isinstance(pin, dict) and pin.get("version") == "1.21.1"
            and pin.get("commit") == PIN_COMMIT
            and pin.get("tree") == "730a7bb495489de56f9d9681e2f6fbcf86d64794"
            and pin.get("binary_sha256") == "a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6",
            "capture Pin identity differs from the frozen compiler")
    for path_key, sha_key in (("binary_path", "binary_sha256"),
                              ("parser_source_path", "parser_source_sha256"),
                              ("ast_source_path", "ast_source_sha256")):
        path_text = pin.get(path_key)
        require(type(path_text) is str and path_text in snapshot_by_path
                and snapshot_by_path[path_text]["sha256"] == pin.get(sha_key),
                f"capture Pin identity is not bound by the input snapshot: {path_key}")

    planned = prechild.get("argv_rows")
    captured = record.get("rows")
    require(isinstance(planned, list) and isinstance(captured, list)
            and len(planned) == len(captured) == len(ROW_IDS),
            "capture does not contain one prepared/terminal row per fixture row")
    require(record.get("raw_bytes_total", -1) <= limits["combined_raw_output_cap_bytes"],
            "capture exceeded its combined raw byte cap")
    raw_total = 0
    for expected_id, plan, receipt, index_row in zip(ROW_IDS, planned, captured, index_rows):
        require(plan.get("id") == receipt.get("id") == index_row.get("id") == expected_id,
                "capture prepared/terminal/index row ordering differs")
        row = rows[expected_id]
        source_bytes = row["source"].encode("utf-8")
        require(plan.get("source_sha256") == receipt.get("source_sha256") == index_row.get("source_sha256") == row["source_sha256"]
                and plan.get("source_bytes") == len(source_bytes),
                f"{expected_id}: source copy binding differs")
        copy_path = confined_path(Path(receipt["input_copy"]), capture_dir, directory=False,
                                  label=f"{expected_id} copied input")
        require(str(copy_path) == plan.get("input_copy") == receipt.get("input_copy")
                and copy_path.parent == capture_dir / "inputs"
                and sha(copy_path.read_bytes()) == receipt.get("input_copy_sha256") == plan.get("input_copy_sha256"),
                f"{expected_id}: copied input identity mismatch")
        copied = strict_json(copy_path.read_bytes(), f"{expected_id} copied input")
        require(copied == {"source": row["source"], "source_sha256": row["source_sha256"]},
                f"{expected_id}: copied source differs from frozen fixture")
        expected_wire_path = str((capture_dir / "wires" / f"{expected_id}.json").resolve())
        expected_argv = [pin["binary_path"], "run", record["exporter_path"], "--", str(copy_path), expected_wire_path, AST_SCHEMA]
        require(plan.get("argv") == receipt.get("argv") == expected_argv
                and plan.get("wire_path") == expected_wire_path
                and receipt.get("wire") == index_row.get("wire") == f"wires/{expected_id}.json",
                f"{expected_id}: candidate argv/wire destination differs")
        require(receipt.get("child_exit_code") == 0 and receipt.get("child_timed_out") is False
                and receipt.get("whole_timeout") is False and receipt.get("output_limit_exceeded") is False
                and receipt.get("inputs_stable") is True
                and receipt.get("status") == index_row.get("status") == "Complete"
                and receipt.get("diagnostic") is None and index_row.get("diagnostic") is None,
                f"{expected_id}: row child did not complete within limits with stable inputs")
        for stream in ("stdout", "stderr"):
            raw_path = confined_path(Path(receipt[f"{stream}_path"]), capture_dir, directory=False,
                                     label=f"{expected_id} raw {stream}")
            require(raw_path.parent == capture_dir / "raw"
                    and str(raw_path) == receipt[f"{stream}_path"],
                    f"{expected_id}: raw {stream} path is not the fixed in-run path")
            raw = raw_path.read_bytes()
            require(len(raw) == receipt[f"{stream}_bytes"] and sha(raw) == receipt[f"{stream}_sha256"],
                    f"{expected_id}: raw {stream} receipt mismatch")
            raw_total += len(raw)
        wire_path = confined_path(capture_dir / index_row["wire"], capture_dir, directory=False,
                                  label=f"{expected_id} receipt wire")
        require(str(wire_path) == expected_wire_path
                and sha(wire_path.read_bytes()) == receipt.get("wire_sha256") == index_row.get("wire_sha256"),
                f"{expected_id}: row wire does not match its child/capture receipt")
        wire = strict_json(wire_path.read_bytes(), f"{expected_id} receipt wire")
        require(isinstance(wire, dict) and isinstance(wire.get("cases"), list) and len(wire["cases"]) == 1
                and wire["cases"][0].get("status") == "Complete"
                and isinstance(wire["cases"][0].get("tree"), dict),
                f"{expected_id}: receipt wire is not a Complete candidate tree")
        expected_stdout = f"serialized Complete candidate tree: {wire['cases'][0]['tree']['node_count']} syntax nodes\n".encode()
        stdout_path = Path(receipt["stdout_path"])
        require(stdout_path.read_bytes() == expected_stdout,
                f"{expected_id}: raw stdout is not the exporter’s tree-count receipt")
        expected_stderr_hash = "7b0ef3189fcd86dcdd4fc70b3b9e8ef2a1c7117a541c53b17a3ad47d260d2743"
        require(receipt["stderr_sha256"] == expected_stderr_hash and receipt["stderr_bytes"] == 184,
                f"{expected_id}: candidate stderr differs from the known harmless linker warning")
    require(raw_total == record.get("raw_bytes_total"), "aggregate raw output byte total mismatch")
    require(record.get("index_path") == str((capture_dir / "capture.index.json").resolve()),
            "capture index path binding mismatch")
    return record, prechild, {
        "record_sha256": sha(record_raw),
        "prechild_sha256": sha(prechild_raw),
        "captured_checker_sha256": captured_checker["sha256"],
        "live_checker_sha256": sha(CHECKER_PATH.read_bytes()),
        "live_head": live_head,
    }


def run_attacks(normalizer: Any, rows: dict[str, dict[str, Any]], wires: dict[str, dict[str, Any]]) -> dict[str, int]:
    attacks = 0

    def attack(row_id: str, label: str, mutate) -> None:
        nonlocal attacks
        root = copy.deepcopy(wires[row_id]["cases"][0]["tree"]["root"])
        mutate(root)
        expect_projector_rejects(normalizer, rows[row_id]["source"].encode("utf-8"), root, label)
        attacks += 1

    def blocks(root: dict[str, Any]) -> list[dict[str, Any]]:
        return [node for node in raw_walk(root) if node.get("kind") == "Block"]

    def set_one(block: dict[str, Any], key: str, value: Any) -> None:
        block[key] = value

    def body_variable(root: dict[str, Any]) -> dict[str, Any]:
        # Block parameters are projection metadata rather than raw children,
        # so a Var reachable here is an ordinary body expression. Pick the
        # source-owned body Var from the frozen one-parameter row.
        candidates = [node for node in raw_walk(root) if node.get("kind") == "Var"]
        require(bool(candidates), "one-parameter fixture has no raw body Var positive control")
        return candidates[0]

    def call_receiver_instance_variable(root: dict[str, Any]) -> dict[str, Any]:
        call_blocks = [node for node in raw_walk(root) if node.get("kind") == "CallWithBlock"]
        require(bool(call_blocks), "one-parameter fixture has no CallWithBlock positive control")
        call = call_blocks[0]["children"][0]
        require(call.get("kind") == "Call", "CallWithBlock receiver is not a Call")
        candidates = [node for node in raw_walk(call) if node.get("kind") == "InstanceVariable"]
        require(bool(candidates), "one-parameter fixture has no receiver InstanceVariable positive control")
        return candidates[0]

    row = "one-authored-block-parameter"
    base_block = wires[row]["cases"][0]["tree"]["root"]
    del base_block
    attack(row, "missing-block-parameters", lambda root: blocks(root)[0].pop("block_parameters"))
    attack(row, "missing-header-span", lambda root: blocks(root)[0].pop("header_span"))
    attack(row, "wrong-parameter-name", lambda root: blocks(root)[0]["block_parameters"][0].update(name="forged"))
    attack(row, "foreign-name-span", lambda root: blocks(root)[0]["block_parameters"][0].update(name_span=[68, 73]))
    attack(row, "header-start-shift", lambda root: blocks(root)[0].update(header_span=[blocks(root)[0]["header_span"][0] + 1, blocks(root)[0]["header_span"][1]]))
    attack(row, "header-end-shift", lambda root: blocks(root)[0].update(header_span=[blocks(root)[0]["header_span"][0], blocks(root)[0]["header_span"][1] - 1]))
    attack(row, "header-span-wrong-type", lambda root: blocks(root)[0].update(header_span="|value|"))
    attack(row, "header-span-out-of-bounds", lambda root: blocks(root)[0].update(header_span=[-1, len(rows[row]["source"].encode("utf-8")) + 1]))
    attack(row, "name-span-wrong-type", lambda root: blocks(root)[0]["block_parameters"][0].update(name_span=[True, 56]))
    attack(row, "wrong-closing-end", lambda root: blocks(root)[0].update(end_span=[blocks(root)[0]["end_span"][0] - 1, blocks(root)[0]["end_span"][1]]))
    attack(row, "metadata-on-non-block", lambda root: root.update(block_parameters=[], header_span=None))
    # A projector must reject Block-only metadata on every node kind rather
    # than silently dropping fields while rendering a nested body Var or the
    # receiver InstanceVariable. The unmutated complete projections above are
    # the corresponding positive controls for those exact nodes.
    attack(
        row,
        "metadata-on-nested-body-var",
        lambda root: body_variable(root).update(block_parameters=[], header_span=None),
    )
    attack(
        row,
        "metadata-on-receiver-instance-variable",
        lambda root: call_receiver_instance_variable(root).update(
            block_parameters=[{"name": "forged", "name_span": [0, 6]}],
            header_span=[0, 8],
        ),
    )
    attack(row, "forged-block-flag", lambda root: blocks(root)[0].update(is_struct=True))
    attack(row, "parameter-in-body-children", lambda root: blocks(root)[0]["children"].append(copy.deepcopy(blocks(root)[0]["children"][0])))

    two = "ordered-two-authored-parameters"
    attack(two, "reordered-parameters", lambda root: blocks(root)[0]["block_parameters"].reverse())
    attack(two, "omitted-parameter", lambda root: blocks(root)[0]["block_parameters"].pop())
    attack(two, "duplicate-parameter", lambda root: blocks(root)[0]["block_parameters"].append(copy.deepcopy(blocks(root)[0]["block_parameters"][0])))
    attack(two, "two-parameter-name-swap", lambda root: blocks(root)[0]["block_parameters"].__setitem__(0, {**blocks(root)[0]["block_parameters"][0], "name": "value"}))
    attack(two, "two-parameter-name-span-overlap", lambda root: blocks(root)[0]["block_parameters"][1].update(name_span=list(blocks(root)[0]["block_parameters"][0]["name_span"])))

    zero = "zero-parameter-compatibility"
    attack(zero, "empty-list-nonnull-header", lambda root: blocks(root)[0].update(header_span=[55, 56]))
    attack(zero, "parameterless-forged-name", lambda root: blocks(root)[0].update(block_parameters=[{"name": "ghost", "name_span": [55, 60]}]))

    nested = "nested-shadowed-block-parameters"
    attack(nested, "swap-nested-headers", lambda root: (blocks(root)[0].update(header_span=blocks(root)[1]["header_span"]), blocks(root)[1].update(header_span=[64, 70])))
    def coherently_wrong_nested_end(root: dict[str, Any]) -> None:
        outer_block, inner_block = blocks(root)
        wrapper = next(
            node for node in raw_walk(root)
            if node.get("kind") == "CallWithBlock" and node.get("children", [None, None])[1] is outer_block
        )
        outer_block["span"] = [outer_block["span"][0], inner_block["end_span"][1]]
        outer_block["end_span"] = list(inner_block["end_span"])
        wrapper["span"] = [wrapper["span"][0], inner_block["end_span"][1]]

    attack(nested, "coherently-wrong-nested-end", coherently_wrong_nested_end)

    condition = "postfix-if-block-condition"
    attack(condition, "condition-block-children-swapped", lambda root: next(n for n in raw_walk(root) if n.get("kind") == "CallWithBlock")["children"].reverse())
    attack(condition, "condition-owner-kind-drift", lambda root: next(n for n in raw_walk(root) if n.get("kind") == "If").update(kind="While"))
    attack("return-postfix-block-condition", "return-condition-block-owner-drift", lambda root: next(n for n in raw_walk(root) if n.get("kind") == "Unless").update(kind="If"))

    old_schema_rejects = 0
    root = wires[row]["cases"][0]["tree"]["root"]
    try:
        normalizer.SourceSpanProjector(
            rows[row]["source"].encode("utf-8"),
            def_field_schema=DEF_SCHEMA,
            ast_field_schema="generic-types-v2",
        ).project(root)
    except normalizer.ProjectionError:
        old_schema_rejects += 1
    else:
        raise CheckFailure("legacy generic-types-v2 silently discarded authored Block parameters")
    return {"integrated_wire_mutations_rejected": attacks, "old_schema_parameter_loss_rejected": old_schema_rejects}


def run_context_probes(normalizer: Any, helper: Any, rows: dict[str, dict[str, Any]],
                       wires: dict[str, dict[str, Any]]) -> dict[str, int]:
    invalid_contexts = ("expression", "operand", "argument", "prefix-condition", "return-value")
    probes = 0
    observed = 0
    direct_conditions: dict[str, int] = {}
    wrapper_context_rejections = 0
    wrapper_statement_controls = 0
    for row_id, wire in wires.items():
        source = rows[row_id]["source"].encode("utf-8")
        root = wire["cases"][0]["tree"]["root"]
        call_blocks = [node for node in raw_walk(root) if node.get("kind") == "CallWithBlock"]
        for call_block in call_blocks:
            block = call_block["children"][1]
            if not block.get("block_parameters"):
                continue
            observed += 1
            for context in invalid_contexts:
                projector = projector_for(normalizer, source)
                try:
                    helper.project_call_with_block(projector, call_block, context)
                except helper.BlockParameterProjectionError:
                    probes += 1
                else:
                    raise CheckFailure(f"{row_id}: parameterized CallWithBlock escaped disabled slot {context}")
            projector = projector_for(normalizer, source)
            try:
                helper.project_call_with_block(
                    projector, call_block, "method-call-block-condition", postfix_parent=None
                )
            except helper.BlockParameterProjectionError:
                probes += 1
            else:
                raise CheckFailure(f"{row_id}: condition context succeeded without its source parent")

        if row_id in {
            "postfix-if-block-condition",
            "postfix-unless-block-condition",
            "return-postfix-block-condition",
        }:
            parents = [
                node for node in raw_walk(root)
                if node.get("kind") in {"If", "Unless"}
                and len(node.get("children", [])) == 3
                and node["children"][0].get("kind") == "CallWithBlock"
                and node["children"][0].get("children", [{}, {}])[1].get("block_parameters")
            ]
            require(len(parents) == 1, f"{row_id}: expected one direct parameterized postfix condition parent")
            parent = parents[0]
            call_block = parent["children"][0]

            # Exercise the complete normalizer dispatch as well as the low-level
            # projector helper. A source-valid postfix parent must not carry its
            # condition-slot grant when that same parent is wrapped by an
            # expression/argument/operand/return-value caller.
            statement_projector = projector_for(normalizer, source)
            try:
                statement_projector.emit(parent, context="method-statement")
            except normalizer.ProjectionError as error:
                raise CheckFailure(
                    f"{row_id}: source-authenticated postfix parent failed in a method statement: {error}"
                ) from error
            wrapper_statement_controls += 1
            for outer_context in invalid_contexts:
                wrapped_projector = projector_for(normalizer, source)
                try:
                    wrapped_projector.emit(parent, context=outer_context)
                except normalizer.ProjectionError:
                    wrapper_context_rejections += 1
                else:
                    raise CheckFailure(
                        f"{row_id}: postfix parent laundered its block grant through outer {outer_context} context"
                    )

            projector = projector_for(normalizer, source)
            try:
                helper.project_call_with_block(
                    projector, call_block, "method-call-block-condition", postfix_parent=parent
                )
            except helper.BlockParameterProjectionError as error:
                raise CheckFailure(f"{row_id}: valid direct postfix condition was rejected: {error}") from error
            direct_conditions[row_id] = direct_conditions.get(row_id, 0) + 1

            forged_parents: list[tuple[str, dict[str, Any]]] = []
            wrong_kind = copy.deepcopy(parent)
            wrong_kind["kind"] = "While"
            forged_parents.append(("wrong-parent-kind", wrong_kind))
            wrong_child = copy.deepcopy(parent)
            wrong_child["children"][0]["ref"] += 1000
            forged_parents.append(("foreign-condition-child", wrong_child))
            wrong_parent_span = copy.deepcopy(parent)
            wrong_parent_span["span"] = [wrong_parent_span["span"][0] + 1, wrong_parent_span["span"][1]]
            forged_parents.append(("wrong-parent-source-span", wrong_parent_span))
            wrong_then_span = copy.deepcopy(parent)
            wrong_then_span["children"][1]["span"] = [
                wrong_then_span["children"][1]["span"][0],
                wrong_then_span["children"][1]["span"][1] + 1,
            ]
            forged_parents.append(("wrong-postfix-keyword-gap", wrong_then_span))
            for attack, forged_parent in forged_parents:
                projector = projector_for(normalizer, source)
                try:
                    helper.project_call_with_block(
                        projector, call_block, "method-call-block-condition", postfix_parent=forged_parent
                    )
                except helper.BlockParameterProjectionError:
                    probes += 1
                else:
                    raise CheckFailure(f"{row_id}: direct condition accepted forged parent: {attack}")
    require(observed >= 1, "fixture has no parameterized CallWithBlock for slot guard probes")
    require(set(direct_conditions) == {
        "postfix-if-block-condition",
        "postfix-unless-block-condition",
        "return-postfix-block-condition",
    }, "fixture did not positively exercise If, Unless, and Return-postfix condition slots")
    return {
        "parameterized_nodes_checked_for_context": observed,
        "disabled_context_probes_rejected": probes,
        "direct_postfix_condition_controls": sum(direct_conditions.values()),
        "normalizer_wrapper_statement_controls": wrapper_statement_controls,
        "normalizer_wrapper_context_rejections": wrapper_context_rejections,
    }


def _parameter_rows(source: bytes, names: list[str]) -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    cursor = 0
    for name in names:
        encoded = name.encode("ascii")
        start = source.find(encoded, cursor)
        require(start >= 0, f"helper probe cannot locate authored parameter {name!r}")
        end = start + len(encoded)
        rows.append({"name": name, "name_span": [start, end]})
        cursor = end
    return rows


def run_helper_header_probes(normalizer: Any, helper: Any) -> dict[str, int]:
    """Exercise the source-owned header predicate, separate from parser status."""

    def probe(source_text: str, names: list[str]) -> None:
        source = source_text.encode("ascii")
        do_start = source.index(b"do")
        open_pipe = source.index(b"|", do_start + 2)
        close_pipe = source.index(b"|", open_pipe + 1)
        end_start = source.rindex(b"end")
        body_start = source.index(b"1", close_pipe + 1)
        projector = projector_for(normalizer, source)
        block = {
            "span": [do_start, end_start + 3],
            "end_span": [end_start, end_start + 3],
            "block_parameters": _parameter_rows(source, names),
            "header_span": [open_pipe, close_pipe + 1],
        }
        helper._validate_parameter_header(projector, block, body_start)

    def probe_zero_parameter(source_text: str, *, reject: bool) -> None:
        source = source_text.encode("ascii")
        do_start = source.index(b"do")
        body_start = source.index(b"foo", do_start + 2)
        end_start = source.rindex(b"end")
        projector = projector_for(normalizer, source)
        block = {
            "span": [do_start, end_start + 3],
            "end_span": [end_start, end_start + 3],
            "block_parameters": [],
            "header_span": None,
        }
        try:
            helper._validate_parameter_header(projector, block, body_start)
        except helper.BlockParameterProjectionError:
            if reject:
                return
            raise
        if reject:
            raise CheckFailure("helper-level opening-do boundary probe accepted dofoo")

    accepted = 0
    probe("do |key, value|\n  1\nend", ["key", "value"])
    accepted += 1
    probe("do |item|\n  1\nend", ["item"])
    accepted += 1
    probe_zero_parameter("do\nfoo\nend", reject=False)
    accepted += 1

    rejected_cases = {
        "duplicate-authored-name": ("do |item,item|\n  1\nend", ["item", "item"]),
        "discard-name": ("do |_|\n  1\nend", ["_"]),
        "reserved-if-keyword": ("do |if|\n  1\nend", ["if"]),
        "reserved-nil-keyword": ("do |nil|\n  1\nend", ["nil"]),
        "reserved-class-keyword": ("do |class|\n  1\nend", ["class"]),
        "uppercase-parameter-name": ("do |Item|\n  1\nend", ["Item"]),
        "suffix-parameter-name": ("do |item?|\n  1\nend", ["item?"]),
        "comment-gap": ("do |key # fake\n|\n  1\nend", ["key"]),
        "newline-separated-parameters": ("do |key,\nvalue|\n  1\nend", ["key", "value"]),
        "splat-parameter": ("do |*value|\n  1\nend", ["value"]),
        "unpacked-parameters": ("do |(key, value)|\n  1\nend", ["key", "value"]),
        "trailing-comma": ("do |key,|\n  1\nend", ["key"]),
    }
    for label, (source, names) in rejected_cases.items():
        try:
            probe(source, names)
        except helper.BlockParameterProjectionError:
            continue
        raise CheckFailure(f"helper-level header probe accepted forbidden form: {label}")

    probe_zero_parameter("dofoo\nend", reject=True)

    return {
        "helper_header_positive_controls": accepted,
        "helper_header_forbidden_forms_rejected": len(rejected_cases),
        "helper_opening_do_boundary_rejected": 1,
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--fixture", type=Path, default=FIXTURE_PATH)
    parser.add_argument("--capture-dir", type=Path, required=True)
    args = parser.parse_args()

    document, rows, fixture_bytes = load_fixture(args.fixture)
    capture_anchor = (ROOT / ".cache/oracle/verification/call-attached-block").resolve(strict=True)
    capture_dir = confined_path(args.capture_dir, capture_anchor, directory=True, label="capture directory")
    index_path = confined_path(capture_dir / "capture.index.json", capture_anchor,
                               directory=False, label="capture index")
    wires_dir = confined_path(capture_dir / "wires", capture_anchor,
                              directory=True, label="candidate wire directory")
    index_raw = index_path.read_bytes()
    index = strict_json(index_raw, "capture index")
    require(
        isinstance(index, dict)
        and set(index) == {"schema", "profile", "ast_field_schema", "rows"}
        and type(index.get("schema")) is int and index.get("schema") == 1
        and index.get("profile") == "call-block-params-candidate-v1"
        and index.get("ast_field_schema") == AST_SCHEMA,
        "capture index schema/profile mismatch",
    )
    index_rows = index.get("rows")
    require(isinstance(index_rows, list) and all(isinstance(item, dict) for item in index_rows),
            "candidate index rows must be objects")
    require(tuple(item.get("id") for item in index_rows) == ROW_IDS,
            "candidate index row order/roster mismatch")
    record, prechild, receipt_hashes = validate_capture_receipt(
        capture_dir, index_raw, index, index_rows, rows, fixture_bytes, capture_anchor
    )

    normalizer = import_normalizer()
    helper = import_block_helper()
    wires: dict[str, dict[str, Any]] = {}
    total_projected = 0
    for index_row in index_rows:
        require(
            isinstance(index_row, dict)
            and set(index_row) == {"id", "wire", "wire_sha256", "source_sha256", "status", "diagnostic"},
            "capture index row fields changed",
        )
        row_id = index_row["id"]
        require(type(row_id) is str and row_id in rows, "candidate index contains an unknown row id")
        row = rows[row_id]
        wire_name = index_row.get("wire")
        require(
            type(wire_name) is str and wire_name == f"wires/{row_id}.json",
            f"{row_id}: wire path is not the fixed row-local path",
        )
        wire_path = confined_path(capture_dir / wire_name, capture_anchor,
                                  directory=False, label=f"{row_id} candidate wire")
        require(wire_path.parent == wires_dir, f"{row_id}: candidate wire escaped the capture directory")
        wire_raw = wire_path.read_bytes()
        require(sha(wire_raw) == index_row.get("wire_sha256"), f"{row_id}: candidate wire SHA mismatch")
        require(index_row.get("source_sha256") == row["source_sha256"], f"{row_id}: index source SHA mismatch")
        require(index_row.get("status") == "Complete" and index_row.get("diagnostic") is None,
                f"{row_id}: candidate index does not report a tree-bearing Complete row")
        wire = strict_json(wire_raw, f"candidate wire {row_id}")
        tree = validate_envelope(wire, row_id, row, index_row["status"])
        raw_root = tree["root"]
        validate_raw_tree(row["source"].encode("utf-8"), raw_root, row["pin_ast"], row_id)
        raw_count = len(list(raw_walk(raw_root)))
        require(tree["node_count"] == raw_count, f"{row_id}: wire node_count differs from raw refs")
        projected = project_and_compare(
            normalizer,
            row["source"].encode("utf-8"),
            raw_root,
            row["pin_ast"],
            row_id,
        )
        require(projected == row["pin_node_count"], f"{row_id}: projected node total differs from fixture")
        total_projected += projected
        wires[row_id] = wire

    require(total_projected == document["counts"]["pin_nodes"] == 80,
            "candidate projections do not cover all 80 pinned AST nodes")
    attacks = run_attacks(normalizer, rows, wires)
    helper_header = run_helper_header_probes(normalizer, helper)
    context = run_context_probes(normalizer, helper, rows, wires)
    print(json.dumps({
        "status": "passed",
        "fixture": str(args.fixture.relative_to(ROOT)),
        "fixture_sha256": sha(fixture_bytes),
        "capture_index": str(index_path.relative_to(ROOT)),
        "capture_index_sha256": sha(index_raw),
        "capture_record_sha256": receipt_hashes["record_sha256"],
        "capture_prechild_sha256": receipt_hashes["prechild_sha256"],
        "capture_state": record["state"],
        "capture_head": record["head_after"],
        "live_head": receipt_hashes["live_head"],
        "capture_input_count": record["input_count"],
        "capture_inputs_stable": record["inputs_stable"],
        "capture_raw_bytes_total": record["raw_bytes_total"],
        "captured_checker_sha256": receipt_hashes["captured_checker_sha256"],
        "live_checker_sha256": receipt_hashes["live_checker_sha256"],
        "profile": PROFILE,
        "ast_field_schema": AST_SCHEMA,
        "rows_complete_and_equal": len(ROW_IDS),
        "pin_nodes_equal": total_projected,
        **attacks,
        **helper_header,
        **context,
    }, sort_keys=True))
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except CheckFailure as error:
        print(json.dumps({"status": "failed", "error": str(error)}, sort_keys=True), file=sys.stderr)
        raise SystemExit(1)
