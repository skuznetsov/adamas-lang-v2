#!/usr/bin/env python3
"""Check source-bound TypeAlias Pin normalization and scoped falsifiers.

Captured parity uses only Pin and candidate artifacts produced by the bound
capture adapter. Separate source-owned helper controls build synthetic graphs
and make no capture or Pin-parity claim.
"""
from __future__ import annotations

import argparse
import copy
import dataclasses
import hashlib
import importlib.util
import json
import math
from pathlib import Path
import re
import sys
from typing import Any, Callable

ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))
if not ((ROOT / "shard.yml").is_file() and
        (ROOT / "tools/candidate/source_closure_ast_comparison/normalize.py").is_file()):
    raise RuntimeError("checker must be copied to spec/frontend in the repository")

FIXTURE_ROOT = Path(__file__).resolve().parent / "fixtures/type_alias_pin_projection_live_epoch_10"
FIXTURE_RELATIVE_ROOT = "spec/frontend/fixtures/type_alias_pin_projection_live_epoch_10"
FIXTURE_LOGICAL_ROOT = "spec/frontend/fixtures/type_alias_pin_projection"
MANIFEST_PATH = FIXTURE_ROOT / "capture-manifest.json"
EXPECTED_MANIFEST_SHA256: str | None = "f4fba26877893e3e013cdfd81bf51ccdf130e4ca223fc1d0fb3fc24c2474d8fc"  # Bound to the fresh epoch 10 candidate pair and preserved Pins.
EXPECTED_BATCH_RESULT_SHA256 = "78ae0272763b8ba70254b61bc714d7f162a9def5213523c8f7422b702670e90f"
EXPECTED_PRIOR_MANIFEST_SHA256 = "cce1f16e7a118379ee9b8052e7940e2347ba5df798757d93600ebb7106c9c38d"
V5_ID = "adamas-v2-candidate-syntax-graph/v5"
PIN_IDENTITY = {
    "version": "1.21.1",
    "commit": "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef",
    "tree": "730a7bb495489de56f9d9681e2f6fbcf86d64794",
}
PIN_SCHEMA_SHA256 = "feae9121410ddd2a414db15d1c5006f8868ee27ead9e2389fc9a2b6cb746e00d"
PIN_CHECKER_PATH = ROOT / "tools/oracle/check_source_closure_full_ast_pin.py"
V5_WIRE_PATH = ROOT / "tools/candidate/source_closure_candidate_tree/wire.py"
MAX_JSON_BYTES = 16 * 1024 * 1024


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def sha256(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()

def capture_receipt_tree_sha256(value: Any) -> str:
    # SUP09 receipt domain: sorted compact ASCII-escaped JSON, UTF-8, with no trailing LF.
    raw = json.dumps(
        value, ensure_ascii=True, sort_keys=True, separators=(",", ":")
    ).encode("utf-8")
    return sha256(raw)



def canonical_json(value: Any) -> bytes:
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")


def _pairs_no_duplicates(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key {key!r}")
        result[key] = value
    return result


def _reject_constant(value: str) -> Any:
    raise ValueError(f"non-JSON numeric constant {value!r}")


def strict_json(raw: bytes, label: str, *, allow_receipt_floats: bool = False) -> Any:
    require(type(raw) is bytes and len(raw) <= MAX_JSON_BYTES, f"{label}: exceeds the local byte bound")

    def parse_float(value: str) -> float:
        if not allow_receipt_floats:
            raise ValueError(f"float not admitted: {value}")
        parsed = float(value)
        if not math.isfinite(parsed):
            raise ValueError(f"non-finite float not admitted: {value}")
        return parsed

    return json.loads(
        raw.decode("utf-8", "strict"),
        object_pairs_hook=_pairs_no_duplicates,
        parse_constant=_reject_constant,
        parse_float=parse_float,
    )


def read_regular(path: Path, *, expected_sha256: str | None = None, label: str) -> bytes:
    require(path.is_absolute(), f"{label}: path must be absolute")
    require(not path.is_symlink() and path.is_file(), f"{label}: absent, aliased, or not a regular file")
    require(path.resolve(strict=True) == path, f"{label}: path is not canonical")
    raw = path.read_bytes()
    if expected_sha256 is not None:
        require(sha256(raw) == expected_sha256, f"{label}: SHA-256 differs from its frozen binding")
    return raw


def load_module(path: Path, name: str) -> Any:
    spec = importlib.util.spec_from_file_location(name, path)
    require(spec is not None and spec.loader is not None, f"cannot load public module {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(name, None)
        raise
    return module


def _repo_file(relative_path: str, *, expected_sha256: str, label: str) -> bytes:
    require(type(relative_path) is str and relative_path and "\\" not in relative_path,
            f"{label}: repository-relative path is malformed")
    relative = Path(relative_path)
    require(not relative.is_absolute() and ".." not in relative.parts and "." not in relative.parts,
            f"{label}: path escapes the repository fixture root")
    path = ROOT.joinpath(*relative.parts)
    try:
        path.resolve(strict=True).relative_to(ROOT)
    except (OSError, ValueError) as exc:
        raise AssertionError(f"{label}: path is absent or escapes the repository root") from exc
    return read_regular(path, expected_sha256=expected_sha256, label=label)


def load_bindings(current_map_sha256: str) -> dict[str, Any]:
    require(type(current_map_sha256) is str and re.fullmatch(r"[0-9a-f]{64}", current_map_sha256) is not None,
            "authoritative loader digest is malformed")
    require(type(EXPECTED_MANIFEST_SHA256) is str and
            re.fullmatch(r"[0-9a-f]{64}", EXPECTED_MANIFEST_SHA256) is not None,
            "fresh TypeAlias capture manifest digest is not finalized")
    raw = read_regular(MANIFEST_PATH, expected_sha256=EXPECTED_MANIFEST_SHA256,
                       label="fresh current-epoch TypeAlias fixture manifest")
    value = strict_json(raw, "fresh current-epoch TypeAlias fixture manifest")
    require(type(value) is dict and set(value) == {"schema", "capture_batch", "capture", "fixtures"} and
            value.get("schema") == "adamas-v2-type-alias-pin-projection-fixtures/v1",
            "fresh TypeAlias fixture manifest has an unsupported closed shape")
    batch = value["capture_batch"]
    require(type(batch) is dict and batch == json.loads('{"artifact_count":12,"binding_bytes":136676839,"binding_count":5405,"candidate_schema":{"id":"adamas-v2-candidate-syntax-graph/v5","map":"tools/candidate/source_closure_candidate_schema_v5.json","map_canonical_sha256":"6563afcc75304dd810b90035c4a51eac36a4c45c0992af05ca331f67d734c61a","map_raw_sha256":"c29d791c5c57033801a3062f800b4f1a1e2f826c4e8ecd11358360851bf2067c","version":5},"capture_adapter_sha256":"c3c57de36f18452dc12bd4ce6dd9fb86a5daefa742a95a2150f027b1fe1b04ac","capture_driver_sha256":"971207a9e0e2bb475cbeaf405d71e4e8bd2542a1e1eb3308adc39e974d90d915","capture_finalizer_sha256":null,"capture_result_ref":"/private/tmp/adamas-v2-postsplit-v5-epoch-refresh-prep-20261012-03/execution-01/capture-result.json","capture_result_sha256":"78ae0272763b8ba70254b61bc714d7f162a9def5213523c8f7422b702670e90f","capture_result_status":"captured_only_no_mapping_claim","child_count":12,"fresh_pin_child_count":0,"head":"bd159c3d6086961080a052f24892fa4f36cec082","history_map":{"path":"tools/candidate/schema_history/source_closure_candidate_schema_v5.241b0f3b054c60126dd5746a1fc437908b1470589bd259b41f466e1e624a711f.json","sha256":"241b0f3b054c60126dd5746a1fc437908b1470589bd259b41f466e1e624a711f"},"identity_scope":"Twelve fresh public Parser/MemberSerializer outputs under the exact frozen successor raw map. The supplied head is recorded as an identity coordinate for the frozen working-tree bytes; no CaptureRunner/VerifiedView certification, fresh Pin production, Pin equality, or semantic parity is claimed.","input_snapshot_sha256":"e718ce084a105b09a5a0e8006b7004f346e6cbecbc97f3841c3f7ce52ef43d59","input_snapshot_unchanged":true,"map_source_count":62,"pin":{"checker":"tools/oracle/check_source_closure_full_ast_pin.py","checker_sha256":"3890bd62c482e7da91d385ff145d8f4fabf85a52a01a31f0eba70ce4a61c700e","commit":"73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef","schema_map":"tools/oracle/pin_full_ast_projection/schema-v1.json","schema_sha256":"feae9121410ddd2a414db15d1c5006f8868ee27ead9e2389fc9a2b6cb746e00d","tree":"730a7bb495489de56f9d9681e2f6fbcf86d64794","version":"1.21.1"},"pin_policy":"Prior immutable Pin artifacts are only byte-verified inputs; any future epoch copy must retain exact bytes and cite its prior path/hash.","prepared_binding_bytes":136676839,"prepared_binding_count":5405,"prepared_snapshot_sha256":"e718ce084a105b09a5a0e8006b7004f346e6cbecbc97f3841c3f7ce52ef43d59","prepared_state_sha256":"358bde32eabdea78c15983faabd7471016ade23419b879795592ba8e21950026","prepared_state_status":"prepared_not_captured","source_freeze_manifest_ref":"/private/tmp/adamas-v2-postsplit-v5-epoch-refresh-prep-20261012-03/root-source-freeze.json","source_freeze_manifest_sha256":"abeb1af5f53333d47e8ec4fb966df0587b646cb682fb1a0bc3bf8d1f002ed6c5","source_manifest_member_count":12,"source_manifest_ref":"/private/tmp/adamas-v2-postsplit-v5-epoch-refresh-prep-20261012-03/source-manifest.json","source_manifest_sha256":"6ae0fadff48b64029885ea303e51494b48b18c571cf4b4d58d64b7922eeefaa6","supervisor_sha256":"8dfecbe7f8792825d12c3f24366cef00f52d49919fa1486dd9b56e6b6f8865c2"}'),
            "capture batch differs from the exact frozen 12-output provenance")
    capture = value["capture"]
    require(type(capture) is dict and set(capture) == {
        "head", "pin", "candidate", "candidate_adapter", "local_capture", "pin_preservation",
    }, "fixture capture lineage has an unexpected shape")
    require(type(capture["head"]) is str and re.fullmatch(r"[0-9a-f]{40}", capture["head"]) is not None,
            "fresh fixture source-state HEAD is malformed")
    require(capture["pin"] == {
        "version": PIN_IDENTITY["version"], "commit": PIN_IDENTITY["commit"],
        "tree": PIN_IDENTITY["tree"], "schema_sha256": PIN_SCHEMA_SHA256,
        "schema_map": "tools/oracle/pin_full_ast_projection/schema-v1.json",
        "checker": "tools/oracle/check_source_closure_full_ast_pin.py",
        "checker_sha256": "3890bd62c482e7da91d385ff145d8f4fabf85a52a01a31f0eba70ce4a61c700e",
        "capture_source": "tools/oracle/source_closure_full_ast_pin.cr",
        "capture_source_sha256": "01c80268bfdb9f6a1c56b50a4f64f809da96e12046d4b2961dd8ee77074e22f6",
    }, "Pin source/schema/checker lineage changed")
    candidate = capture["candidate"]
    require(type(candidate) is dict and set(candidate) == {
        "schema_id", "schema_map", "schema_sha256", "wire", "wire_sha256",
    } and candidate.get("schema_id") == V5_ID and
        candidate.get("schema_map") == "tools/candidate/source_closure_candidate_schema_v5.json" and
        candidate.get("schema_sha256") == current_map_sha256 and
        candidate.get("wire") == "tools/candidate/source_closure_candidate_tree/wire.py" and
        type(candidate.get("wire_sha256")) is str and
        re.fullmatch(r"[0-9a-f]{64}", candidate["wire_sha256"]) is not None,
        "fresh candidate capture is not bound to the loader-authenticated V5 map and current wire")
    adapter = capture["candidate_adapter"]
    require(type(adapter) is dict and set(adapter) == {"sha256", "origin"} and
            type(adapter.get("sha256")) is str and re.fullmatch(r"[0-9a-f]{64}", adapter["sha256"]) is not None and
            type(adapter.get("origin")) is str and bool(adapter["origin"]) and
            adapter.get("sha256") == "c3c57de36f18452dc12bd4ce6dd9fb86a5daefa742a95a2150f027b1fe1b04ac",
            "fresh local candidate-adapter lineage is malformed")
    local = capture["local_capture"]
    require(type(local) is dict and set(local) == {
        "capture_result_sha256", "capture_result_status", "prepared_state_sha256",
        "prepared_state_status", "prepared_snapshot_sha256", "prepared_binding_count",
        "prepared_binding_bytes", "capture_driver_sha256", "capture_adapter_sha256",
        "supervisor_sha256", "child_count", "artifact_count", "input_snapshot_unchanged",
        "identity_scope", "receipt_scope", "capture_runner_identity", "verified_view_certification",
        "fresh_pin_capture_count", "child_stream_receipts",
    }, "local capture evidence has an unexpected shape")
    for field in ("capture_result_sha256", "prepared_state_sha256", "prepared_snapshot_sha256",
                  "capture_driver_sha256", "capture_adapter_sha256", "supervisor_sha256"):
        require(type(local[field]) is str and re.fullmatch(r"[0-9a-f]{64}", local[field]) is not None,
                f"fresh local capture {field} is malformed")
    require(local["capture_result_status"] == "captured_only_no_mapping_claim" and
            local["prepared_state_status"] == "prepared_not_captured" and
            type(local["prepared_binding_count"]) is int and local["prepared_binding_count"] > 0 and
            type(local["prepared_binding_bytes"]) is int and local["prepared_binding_bytes"] > 0 and
            local["child_count"] == 12 and local["artifact_count"] == 12 and
            local["fresh_pin_capture_count"] == 0 and
            local["input_snapshot_unchanged"] is True and
            local["identity_scope"] == "Twelve fresh public Parser/MemberSerializer outputs under the exact frozen successor raw map. The supplied head is recorded as an identity coordinate for the frozen working-tree bytes; no CaptureRunner/VerifiedView certification, fresh Pin production, Pin equality, or semantic parity is claimed." and
            local["receipt_scope"] == "The two listed child receipts are only the fresh TypeAlias candidate captures; the other ten batch outputs are bound by capture_batch. Pins were copied from the prior immutable epoch and have no fresh child receipts." and
            local["capture_runner_identity"] is False and
            local["verified_view_certification"] is False,
            "fresh local capture scope or bounded receipt fields changed")
    receipts = local["child_stream_receipts"]
    expected_names = ["type_alias_path_alias", "type_alias_path_union_alias"]
    require(type(receipts) is list and len(receipts) == len(expected_names),
            "fresh local capture stream receipt count differs")
    pin_provenance = capture["pin_preservation"]
    require(type(pin_provenance) is dict and pin_provenance == {
        "prior_epoch": "spec/frontend/fixtures/type_alias_pin_projection_live_epoch_09",
        "prior_manifest_path": "spec/frontend/fixtures/type_alias_pin_projection_live_epoch_09/capture-manifest.json",
        "prior_manifest_sha256": EXPECTED_PRIOR_MANIFEST_SHA256,
        "fresh_pin_capture_count": 0, "preserved_pin_count": 2, "rows": pin_provenance.get("rows"),
        "prior_pin_receipts": pin_provenance.get("prior_pin_receipts"),
    } and type(pin_provenance.get("rows")) is list and len(pin_provenance["rows"]) == 2,
        "Pin artifacts are not explicitly linked to the immutable epoch-09 producer lineage")
    prior_manifest_raw = _repo_file(pin_provenance["prior_manifest_path"],
        expected_sha256=EXPECTED_PRIOR_MANIFEST_SHA256, label="immutable prior TypeAlias manifest")
    prior_manifest = strict_json(prior_manifest_raw, "immutable prior TypeAlias manifest")
    prior_local = prior_manifest["capture"]["local_capture"]
    require(prior_local["child_count"] == 4 and prior_local["artifact_count"] == 4 and
            [row["name"] for row in prior_local["child_stream_receipts"]] == [
                "pin-path_alias", "candidate-path_alias", "pin-path_union_alias", "candidate-path_union_alias"],
            "prior epoch does not retain its actual two Pin and two candidate child receipts")
    require(pin_provenance["prior_pin_receipts"] == [
                row for row in prior_local["child_stream_receipts"] if row.get("name", "").startswith("pin-")],
            "preserved Pin producer receipts differ from the immutable prior epoch")
    for receipt, name in zip(receipts, expected_names):
        require(type(receipt) is dict and set(receipt) == {
            "name", "exit_code", "status", "timed_out", "streams_complete",
            "process_group_absent_after_cleanup", "stdout", "stderr",
        } and receipt["name"] == name and receipt["exit_code"] == 0 and
            receipt["status"] == "PASS" and receipt["timed_out"] is False and
            receipt["streams_complete"] is True and
            receipt["process_group_absent_after_cleanup"] is True,
            f"fresh capture step receipt is not a completed bounded pass: {name}")
        for channel in ("stdout", "stderr"):
            stream = receipt[channel]
            require(type(stream) is dict and set(stream) == {"bytes", "sha256"} and
                type(stream["bytes"]) is int and stream["bytes"] >= 0 and
                type(stream["sha256"]) is str and
                re.fullmatch(r"[0-9a-f]{64}", stream["sha256"]) is not None,
                f"fresh capture {channel} receipt is malformed: {name}")
        require(receipt["stdout"]["bytes"] > 0 and receipt["stderr"]["bytes"] == 0 and
            receipt["stderr"]["sha256"] ==
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
            f"fresh capture stream outcome differs from the audited receipt: {name}")
    fixtures = value["fixtures"]
    require(type(fixtures) is list and [row.get("stem") for row in fixtures if type(row) is dict] ==
            ["path_alias", "path_union_alias"], "fixture roster/order differs from the exact fresh capture pair")
    enriched: list[dict[str, Any]] = []
    logical_prefix = FIXTURE_LOGICAL_ROOT + "/"
    physical_prefix = FIXTURE_RELATIVE_ROOT + "/"
    for fixture in fixtures:
        require(type(fixture) is dict and set(fixture) == {
            "stem", "source", "artifacts", "capture_receipt", "alias_name", "rhs_kind", "rhs_names",
        }, "fixture row has an unexpected shape")
        raw_rhs_names = fixture["rhs_names"]
        require(type(raw_rhs_names) is list and bool(raw_rhs_names) and
                all(type(path_names) is list and bool(path_names) and
                    all(type(name) is str and bool(name) for name in path_names)
                    for path_names in raw_rhs_names),
                f"{fixture['stem']} rhs_names must be nonempty JSON arrays of nonempty strings")
        require(type(fixture["alias_name"]) is str and bool(fixture["alias_name"]) and
                type(fixture["rhs_kind"]) is str and fixture["rhs_kind"] in {"Path", "UnionType"},
                f"{fixture['stem']} Alias name or RHS kind is malformed")
        source_meta = fixture["source"]
        require(type(source_meta) is dict and set(source_meta) == {
            "path", "fixture_path", "bytes", "sha256",
        }, "fixture source binding has an unexpected shape")
        logical_path = source_meta["path"]
        fixture_path = source_meta["fixture_path"]
        require(type(logical_path) is str and logical_path.startswith(logical_prefix),
                "fixture source logical path changed")
        require(type(fixture_path) is str and fixture_path.startswith(physical_prefix),
                "fixture source file is not stored in the fresh live-epoch directory")
        source = _repo_file(fixture_path, expected_sha256=source_meta["sha256"],
                            label=f"{fixture['stem']} source fixture")
        require(len(source) == source_meta["bytes"], f"{fixture['stem']} source length differs from its binding")
        artifacts = fixture["artifacts"]
        require(type(artifacts) is dict and set(artifacts) == {"pin", "candidate"},
                f"{fixture['stem']} artifact pair is incomplete")
        expected_names = {
            "pin": f"{physical_prefix}{fixture['stem']}.pin-full-ast.json",
            "candidate": f"{physical_prefix}{fixture['stem']}.candidate-v5.json",
        }
        for kind, artifact in artifacts.items():
            expected_artifact_keys = {"path", "bytes", "sha256", "preserved_from"} if kind == "pin" else {"path", "bytes", "sha256"}
            require(type(artifact) is dict and set(artifact) == expected_artifact_keys,
                    f"{fixture['stem']} {kind} artifact binding has an unexpected shape")
            require(artifact["path"] == expected_names[kind],
                    f"{fixture['stem']} {kind} artifact does not use its fixed live-epoch path")
            if kind == "pin":
                require(artifact["preserved_from"] == "spec/frontend/fixtures/type_alias_pin_projection_live_epoch_09/" + fixture["stem"] + ".pin-full-ast.json",
                        f"{fixture['stem']} Pin source is not the immutable epoch-09 artifact")
        receipt = fixture["capture_receipt"]
        require(type(receipt) is dict and receipt.get("capture_result_sha256") == EXPECTED_BATCH_RESULT_SHA256
                and receipt.get("capture_id") == "type_alias_" + fixture["stem"]
                and receipt.get("status") == "PASS" and receipt.get("exit_code") == 0
                and receipt.get("timed_out") is False and receipt.get("streams_complete") is True
                and receipt.get("process_group_absent_after_cleanup") is True
                and receipt.get("stderr") == {"bytes": 0, "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"}
                and receipt.get("producer_receipt_sha256") == receipt.get("stdout", {}).get("sha256")
                and receipt.get("tree_sha256") == receipt.get("prior_tree_sha256"),
                f"{fixture['stem']}: TypeAlias candidate receipt is not a fresh child pass")
        pin_row = next((row for row in pin_provenance["rows"] if row.get("stem") == fixture["stem"]), None)
        require(type(pin_row) is dict and pin_row.get("source_path") == artifacts["pin"]["preserved_from"]
                and pin_row.get("destination_path") == artifacts["pin"]["path"]
                and pin_row.get("sha256") == artifacts["pin"]["sha256"]
                and pin_row.get("bytes") == artifacts["pin"]["bytes"],
                f"{fixture['stem']}: Pin copy lineage differs from the exact manifest binding")
        row = dict(fixture)
        row["rhs_names"] = tuple(tuple(path_names) for path_names in raw_rhs_names)
        row.update({"logical_path": logical_path, "bytes": source_meta["bytes"],
                    "sha256": source_meta["sha256"], "source": source})
        enriched.append(row)
    value["fixtures"] = enriched
    return value

def _slot(ref: Any) -> int:
    require(type(ref) is dict and set(ref) == {"arena_ref", "slot"} and ref.get("arena_ref") == "a0" and
            type(ref.get("slot")) is int, "candidate child reference is malformed")
    return ref["slot"]


def _span(node: dict[str, Any]) -> tuple[int, int]:
    raw = node.get("span")
    require(type(raw) is dict and set(raw) == {"revision_ref", "start_byte", "end_byte"} and
            raw.get("revision_ref") == "r0" and type(raw.get("start_byte")) is int and
            type(raw.get("end_byte")) is int, f"candidate node {node.get('ref')} has a malformed span")
    return raw["start_byte"], raw["end_byte"]


def _source_alias_range(fixture: dict[str, Any], source: bytes) -> tuple[int, int]:
    require(source == fixture["source"], "fixture bytes differ from the source literal bound in the checker")
    require(len(source) == fixture["bytes"] and sha256(source) == fixture["sha256"],
            "fixture byte length or digest differs from its exact source binding")
    lines = [(offset, line) for offset, line in _line_rows(source)]
    rows = [(offset, line) for offset, line in lines if line.startswith(b"  alias ")]
    require(len(rows) == 1, "fixture must contain exactly one direct alias source line")
    line_start, line = rows[0]
    require(line.endswith(b"\n") and line.count(b"=") == 1, "fixture alias line grammar changed")
    alias_start = line_start + len(b"  ")
    return alias_start, line_start + len(line) - 1


def _line_rows(source: bytes) -> list[tuple[int, bytes]]:
    rows: list[tuple[int, bytes]] = []
    offset = 0
    for line in source.splitlines(keepends=True):
        rows.append((offset, line))
        offset += len(line)
    require(offset == len(source), "fixture line walk did not cover all source bytes")
    return rows


def _candidate_inventory(document: dict[str, Any], source: bytes, fixture: dict[str, Any], graph: Any) -> tuple[Any, set[Any]]:
    root_ref = graph.root
    root = graph.nodes[root_ref]
    require(root["kind"] == "ModuleDef", "fixture root is not a direct ModuleDef")
    root_children = [_slot(value) for value in root["children"]]
    require(len(root_children) == 2, "fixture ModuleDef must own only its name Path and final body")
    body_ref = graph.by_slot[root_children[1]]
    body = graph.nodes[body_ref]
    require(body["kind"] == "NominalBody", "fixture ModuleDef has no direct final NominalBody")
    alias_start, alias_end = _source_alias_range(fixture, source)
    matches = [
        ref for ref, node in graph.nodes.items()
        if node["kind"] == "TypeAlias" and _span(node) == (alias_start, alias_end)
    ]
    require(len(matches) == 1, "source-bound candidate graph must contain one TypeAlias at its exact source span")
    alias_ref = matches[0]
    require(graph.parent_of[alias_ref] == body_ref, "TypeAlias is not a direct child of the final ModuleDef NominalBody")
    alias_node = graph.nodes[alias_ref]
    children = [_slot(value) for value in alias_node["children"]]
    require(len(children) == 2, "TypeAlias must preserve exactly ordered name/value slots")
    name_ref, value_ref = (graph.by_slot[slot] for slot in children)
    require(graph.nodes[name_ref]["kind"] == "Path", "TypeAlias name slot must be Path")
    name_children = graph.nodes[name_ref]["children"]
    require(type(name_children) is list and len(name_children) == 1,
            "fixture TypeAlias name Path must contain exactly one segment")
    name_segment = graph.nodes[graph.by_slot[_slot(name_children[0])]]
    require(name_segment["kind"] == "PathSegment" and name_segment["name"] == fixture["alias_name"],
            "TypeAlias name Path differs from the authored source identifier")
    require(graph.nodes[value_ref]["kind"] == fixture["rhs_kind"], "TypeAlias RHS candidate kind differs from its fixture form")
    rhs_names: list[tuple[str, ...]] = []
    value_children = [value_ref]
    if fixture["rhs_kind"] == "UnionType":
        union_node = graph.nodes[value_ref]
        union_children = [_slot(value) for value in union_node["children"]]
        require(len(union_children) == 2, "selected UnionType must have exactly two ordered arms")
        value_children = [graph.by_slot[slot] for slot in union_children]
    for path_ref in value_children:
        path = graph.nodes[path_ref]
        require(path["kind"] == "Path", "selected TypeAlias RHS paths must be Path nodes")
        segments = [graph.nodes[graph.by_slot[_slot(child)]] for child in path["children"]]
        require(all(segment["kind"] == "PathSegment" for segment in segments),
                "selected TypeAlias RHS Path contains a non-PathSegment child")
        names = tuple(segment["name"] for segment in segments)
        rhs_names.append(names)
    require(tuple(rhs_names) == fixture["rhs_names"], "TypeAlias RHS path names or order differ from the source fixture")
    subtree = _candidate_subtree(graph, alias_ref)
    return alias_ref, subtree


def _candidate_subtree(graph: Any, root_ref: Any) -> set[Any]:
    found: set[Any] = set()
    pending = [root_ref]
    while pending:
        ref = pending.pop()
        if ref in found:
            continue
        found.add(ref)
        pending.extend(type(ref)(child["arena_ref"], child["slot"]) for child in graph.nodes[ref]["children"])
    return found


def _expected_component_roles(graph: Any, refs: set[Any]) -> set[Any]:
    prefixes = tuple(f"tree.nodes[a0:{ref.slot}]" for ref in refs)
    return {
        role for role in graph.source_roles
        if any(role.role == prefix or role.role.startswith(prefix + ".") for prefix in prefixes)
    }


def _pin_fields(row: dict[str, Any]) -> dict[str, Any]:
    fields = row.get("fields")
    require(type(fields) is list and all(type(item) is dict and set(item) == {"name", "value"} for item in fields),
            f"Pin row {row.get('id')} has malformed fields")
    result: dict[str, Any] = {}
    for field in fields:
        require(field["name"] not in result, f"Pin row {row.get('id')} repeats getter {field['name']}")
        result[field["name"]] = field["value"]
    return result


def _ref_id(value: Any, label: str) -> int:
    require(type(value) is dict and set(value) == {"$ref", "kind", "type"} and
            type(value.get("$ref")) is int, f"{label} is not a Pin identity reference")
    return value["$ref"]


def _pin_row(rows: dict[int, dict[str, Any]], value: Any, label: str) -> dict[str, Any]:
    object_id = _ref_id(value, label)
    require(object_id in rows, f"{label} points outside the Pin object table")
    return rows[object_id]


def _pin_location(value: Any, label: str, expected_filename: str) -> tuple[int, int]:
    require(type(value) is dict and set(value) == {"$record", "fields"} and
            value.get("$record") == "Crystal::Location",
            f"{label} is not the observed inline Crystal::Location record")
    raw_fields = value.get("fields")
    require(type(raw_fields) is list and
            all(type(item) is dict and set(item) == {"name", "value"} for item in raw_fields),
            f"{label} has malformed inline Location fields")
    names = [item["name"] for item in raw_fields]
    require(names == ["filename", "line_number", "column_number"],
            f"{label} inline Location field layout differs from the captured Crystal record")
    fields = {item["name"]: item["value"] for item in raw_fields}
    require(fields.get("filename") == expected_filename,
            f"{label} filename differs from the exact captured fixture path")
    line, column = fields.get("line_number"), fields.get("column_number")
    require(type(line) is int and type(column) is int and line > 0 and column > 0,
            f"{label} has invalid line/column coordinates")
    return line, column


def _source_position(source: bytes, offset: int) -> tuple[int, int]:
    require(0 <= offset <= len(source), "source offset is outside the bound fixture")
    line = source.count(b"\n", 0, offset) + 1
    previous = source.rfind(b"\n", 0, offset)
    return line, offset - previous


def _pin_alias_id(pin_tree: dict[str, Any], fixture: dict[str, Any], source: bytes,
                  alias_start: int, alias_end: int) -> tuple[int, dict[int, dict[str, Any]]]:
    objects = pin_tree.get("objects")
    require(type(objects) is list, "Pin tree has no object table")
    rows = {row["id"]: row for row in objects if type(row) is dict and type(row.get("id")) is int}
    require(len(rows) == len(objects), "Pin object identities are duplicated or malformed")
    require(alias_end > alias_start and alias_end <= len(source),
            "source-bound Alias range is empty or outside the exact fixture bytes")
    expected_location = _source_position(source, alias_start)
    # Candidate spans are half-open; Crystal::Alias.end_location names the
    # final source character, so translate from the exclusive end byte.
    expected_end_location = _source_position(source, alias_end - 1)
    matches: list[int] = []
    for object_id, row in rows.items():
        if row.get("identity_kind") != "ast" or row.get("type") != "Crystal::Alias":
            continue
        fields = _pin_fields(row)
        name_value = fields.get("name")
        if not (type(name_value) is dict and "$ref" in name_value):
            continue
        name_path = _pin_row(rows, name_value, "Alias.name")
        if name_path.get("type") != "Crystal::Path":
            continue
        path_fields = _pin_fields(name_path)
        names = path_fields.get("names")
        if type(names) is not dict or names.get("$sequence") != "Array(String)" or names.get("items") != [fixture["alias_name"]]:
            continue
        if _pin_location(fields.get("location"), "Alias.location", fixture["logical_path"]) != expected_location:
            continue
        require(_pin_location(fields.get("end_location"), "Alias.end_location", fixture["logical_path"]) ==
                expected_end_location,
                "Pin Alias end_location differs from the exact source-bound Alias end")
        require(fields.get("doc") is None and fields.get("name_location") is None and
                type(fields.get("name_size")) is int and fields["name_size"] == 0 and
                fields.get("visibility") == {
                    "$enum": "Crystal::Visibility", "declared_type": "Visibility", "name": "Public", "value": 0,
                },
                "Pin Alias doc/name_location/name_size/visibility baseline differs from the observed Pin projection")
        matches.append(object_id)
    require(len(matches) == 1, "full-parser Pin capture must contain one Alias matching exact name and source start")
    return matches[0], rows


def pin_subtree(tree: dict[str, Any], root_id: int) -> dict[str, Any]:
    rows = tree["objects"]
    by_id = {row["id"]: row for row in rows}
    require(len(by_id) == len(rows) and root_id in by_id, "Pin graph has duplicate/missing object identity")
    reachable: set[int] = set()
    pending = [root_id]
    while pending:
        object_id = pending.pop()
        if object_id in reachable:
            continue
        require(object_id in by_id, "Pin subtree contains a dangling reference")
        reachable.add(object_id)
        pending.extend(_refs_in(by_id[object_id]["fields"]))
    ordered = sorted(reachable)
    remap = {old: new for new, old in enumerate(ordered)}

    def rewrite(value: Any) -> Any:
        if type(value) is dict:
            changed = {key: rewrite(item) for key, item in value.items()}
            if "$ref" in changed:
                changed["$ref"] = remap[changed["$ref"]]
            return changed
        if type(value) is list:
            return [rewrite(item) for item in value]
        return value

    new_rows = []
    for old in ordered:
        row = copy.deepcopy(by_id[old])
        row["id"] = remap[old]
        row["fields"] = rewrite(row["fields"])
        new_rows.append(row)
    original_root = by_id[root_id]
    return {"root": {"$ref": remap[root_id], "kind": original_root["identity_kind"], "type": original_root["type"]},
            "objects": new_rows}


def _refs_in(value: Any) -> list[int]:
    refs: list[int] = []
    pending = [value]
    while pending:
        current = pending.pop()
        if type(current) is dict:
            if "$ref" in current:
                require(type(current["$ref"]) is int, "Pin reference ID is malformed")
                refs.append(current["$ref"])
            else:
                pending.extend(current.values())
        elif type(current) is list:
            pending.extend(current)
    return refs


def _adapter_identity_digest(tag: str, fixture: dict[str, Any]) -> str:
    material = {
        "adapter_identity": "isolated-alias-fixture/v1",
        "tag": tag,
        "logical_path": fixture["logical_path"],
        "source_bytes": fixture["bytes"],
        "source_sha256": fixture["sha256"],
    }
    return sha256(json.dumps(material, ensure_ascii=True, separators=(",", ":")).encode("utf-8"))


def _capture_identity(fixture: dict[str, Any], head: str, map_sha256: str) -> dict[str, Any]:
    manifest = _adapter_identity_digest("manifest", fixture)
    closure = _adapter_identity_digest(f"closure:{manifest}", fixture)
    return {
        "manifest_sha256": manifest,
        "closure_sha256": closure,
        "head": head,
        "pin": PIN_IDENTITY,
        "schema_sha256": map_sha256,
        "candidate_schema_id": V5_ID,
        "candidate_schema_version": 5,
    }


def load_artifacts(bindings: dict[str, Any], fixture: dict[str, Any],
                   pin_checker: Any, pin_schema: dict[str, Any], pin_effective: Any,
                   candidate_wire: Any, candidate_schema: dict[str, Any], map_raw: bytes,
                   current_map_sha256: str) -> dict[str, Any]:
    require(sha256(map_raw) == current_map_sha256, "loader digest differs from the current map bytes")
    loaded: dict[str, Any] = {"fixture": fixture, "source": fixture["source"]}
    for kind in ("pin", "candidate"):
        binding = fixture["artifacts"][kind]
        raw = _repo_file(binding["path"], expected_sha256=binding["sha256"],
                         label=f"{kind} {fixture['stem']} artifact")
        require(len(raw) == binding["bytes"], f"{kind} artifact byte count differs from its binding")
        document = strict_json(raw, f"{kind} {fixture['stem']} artifact")
        if kind == "pin":
            preserved_from = binding.get("preserved_from")
            if preserved_from is not None:
                prior_pin_raw = _repo_file(preserved_from, expected_sha256=binding["sha256"],
                                           label=f"{fixture['stem']} prior Pin source")
                require(raw == prior_pin_raw, f"{fixture['stem']}: Pin bytes changed during epoch copy")
            require(document.get("schema") == "adamas-pin-full-ast-result-v1" and
                    document.get("parse_status") == "accepted" and document.get("projection_status") == "projected",
                    "Pin artifact was not fully parsed/projected")
            require(document.get("source") == {"path": fixture["logical_path"], "bytes": fixture["bytes"], "sha256": fixture["sha256"]},
                    "Pin artifact source identity differs from the fixture")
            require(document.get("pin") == PIN_IDENTITY and document.get("schema_map_sha256") == PIN_SCHEMA_SHA256,
                    "Pin artifact implementation/schema identity changed")
            try:
                pin_checker.validate_wire(document["tree"], pin_schema, pin_effective)
            except Exception as exc:
                raise AssertionError(f"public Pin full-AST wire validator refused {fixture['stem']}: {exc}") from exc
            loaded["pin_raw"], loaded["pin_doc"] = raw, document
        else:
            receipt = fixture["capture_receipt"]
            require(receipt.get("artifact") == {"bytes": len(raw), "sha256": sha256(raw)} and
                    receipt.get("tree_sha256") == capture_receipt_tree_sha256(document["tree"]),
                    f"{fixture['stem']}: fresh TypeAlias candidate/tree receipt differs")
            expected_member = {"order": 0, "path": fixture["logical_path"], "bytes": fixture["bytes"], "sha256": fixture["sha256"]}
            capture = _capture_identity(fixture, bindings["capture"]["head"], current_map_sha256)
            require(document.get("capture", {}).get("schema_sha256") == current_map_sha256,
                    "fresh candidate artifact capture digest differs from the loader-bound current V5 map")
            try:
                validated = candidate_wire.validate_artifact_bytes(
                    raw, expected_sha256=binding["sha256"], expected_member=expected_member,
                    capture=capture, schema=candidate_schema, source_bytes=fixture["source"],
                    candidate_schema_id=V5_ID,
                )
            except Exception as exc:
                raise AssertionError(f"public V5 candidate wire validator refused {fixture['stem']}: {exc}") from exc
            require(validated["parse"] == {"status": "Complete", "issue": None} and
                    validated["projection"] == {"status": "Complete", "issue": None},
                    "captured candidate parser/serializer status is not Complete")
            loaded["candidate_raw"], loaded["candidate_doc"] = raw, validated
    return loaded

def normalize(document: dict[str, Any], raw: bytes, source: bytes, fixture: dict[str, Any],
              candidate_schema: dict[str, Any], map_raw: bytes, route: Any, pin_schema: dict[str, Any],
              current_map_sha256: str) -> Any:
    require(sha256(map_raw) == current_map_sha256, "loader digest differs from the current map bytes")
    from tools.candidate.source_closure_ast_comparison import normalize as normalize_module
    return normalize_module.normalize_member(
        raw,
        expected_artifact_sha256=sha256(raw),
        expected_member={"order": 0, "path": fixture["logical_path"], "bytes": fixture["bytes"], "sha256": fixture["sha256"]},
        capture=document["capture"],
        candidate_schema=candidate_schema,
        source_bytes=source,
        pin_schema=pin_schema,
        candidate_schema_id=V5_ID,
        candidate_route=route,
        candidate_schema_sha256=current_map_sha256,
        candidate_schema_bytes=map_raw,
    )


def _map_component(graph: Any, alias_ref: Any, *, source: bytes, member_path: str, pin_schema: dict[str, Any]) -> tuple[dict[str, Any], Any]:
    from tools.candidate.source_closure_ast_comparison import normalize as normalize_module
    mapping = normalize_module._mapping
    context = mapping._Context(
        graph, source, pin_schema, member_path, normalize_module._locations.SourceIndex(source), None,
    )
    mapped = mapping._MappingAPI(context).map_node(alias_ref)
    return mapping._serialize(mapped, pin_schema), context


def _assert_component_generated_provenance(context: Any, subtree: set[Any], pin_component: dict[str, Any]) -> None:
    """Validate every reported generated node without assuming there are none."""
    from tools.candidate.source_closure_ast_comparison import normalize as normalize_module
    generated = context.generated
    require(type(generated) is list, "component generated-node ledger is malformed")
    pin_types = {row["type"] for row in pin_component["objects"]}
    for row in generated:
        require(isinstance(row, normalize_module._mapping.GeneratedConstructorNode),
                "generated constructor ledger contains an unknown record")
        require(type(row.pin_kind) is str and row.pin_kind.startswith("Crystal::") and row.pin_kind in pin_types,
                "generated constructor kind is not present in the selected captured Pin subtree")
        require(type(row.role) is str and row.role, "generated constructor role is absent")
        require(type(row.source_refs) is tuple and row.source_refs,
                "generated constructor has no source-node provenance")
        require(all(ref in subtree for ref in row.source_refs),
                "generated constructor provenance escapes the selected Alias subtree")


def check_red(loaded: dict[str, Any], bindings: dict[str, Any], candidate_schema: dict[str, Any],
              map_raw: bytes, route: Any, pin_schema: dict[str, Any],
              current_map_sha256: str) -> None:
    from tools.candidate.source_closure_ast_comparison.compare import Equal, compare_graphs
    from tools.candidate.source_closure_ast_comparison import normalize as normalize_module
    fixture, source = loaded["fixture"], loaded["source"]
    pin_tree = loaded["pin_doc"]["tree"]
    self_check = compare_graphs(pin_tree, pin_tree)
    require(isinstance(self_check, Equal), f"captured Pin graph failed its own schema comparison: {self_check}")
    graph = normalize_module._graph.build_candidate_graph(loaded["candidate_doc"], candidate_schema)
    alias_ref, _ = _candidate_inventory(loaded["candidate_doc"], source, fixture, graph)
    result = normalize(
        loaded["candidate_doc"], loaded["candidate_raw"], source, fixture,
        candidate_schema, map_raw, route, pin_schema, current_map_sha256,
    )
    expected_path = f"tree.nodes[a0:{alias_ref.slot}].kind"
    require(result.candidate_parse_status == "Complete" and result.candidate_projection_status == "Complete",
            "mapper refusal occurred before complete candidate parse and projection")
    require(result.normalization_status == "Unsupported" and result.tree is None and result.issue is not None,
            "pre-mapper baseline did not refuse tree-free")
    require((result.issue.code, result.issue.path) == ("ConstructorMappingNotImplemented", expected_path),
            f"pre-mapper TypeAlias refusal differs: {(result.issue.code, result.issue.path)!r}")


def check_supported(loaded: dict[str, Any], bindings: dict[str, Any], candidate_schema: dict[str, Any],
                    map_raw: bytes, route: Any, pin_schema: dict[str, Any], candidate_wire: Any,
                    pin_checker: Any, pin_effective: dict[str, list[dict[str, Any]]],
                    current_map_sha256: str) -> None:
    from tools.candidate.source_closure_ast_comparison.compare import Equal, Mismatch, compare_graphs
    from tools.candidate.source_closure_ast_comparison import normalize as normalize_module
    fixture, source = loaded["fixture"], loaded["source"]
    candidate_doc, candidate_raw = loaded["candidate_doc"], loaded["candidate_raw"]
    pin_tree = loaded["pin_doc"]["tree"]
    graph = normalize_module._graph.build_candidate_graph(candidate_doc, candidate_schema)
    alias_ref, component_refs = _candidate_inventory(candidate_doc, source, fixture, graph)
    alias_start, alias_end = _source_alias_range(fixture, source)
    pin_alias_id, pin_rows = _pin_alias_id(pin_tree, fixture, source, alias_start, alias_end)
    pin_component = pin_subtree(pin_tree, pin_alias_id)
    _pin_getter_counterfactuals(pin_checker, pin_schema, pin_effective, pin_tree, pin_alias_id)

    # The full authenticated graph supplies the real Alias parent chain. Do not
    # extract/re-root a candidate subtree before the owner-sensitive mapping.
    component_tree, component_context = _map_component(
        graph, alias_ref, source=source, member_path=fixture["logical_path"], pin_schema=pin_schema,
    )
    require(component_tree["root"] == {"$ref": 0, "kind": "ast", "type": "Crystal::Alias"},
            "selected component mapper did not serialize Crystal::Alias as its root")
    component_result = compare_graphs(component_tree, pin_component)
    require(isinstance(component_result, Equal),
            f"selected Alias component differs from the exact captured Pin subtree: {component_result}")

    expected_roles = _expected_component_roles(graph, component_refs)
    require(component_context.consumed_roles == expected_roles,
            "selected Alias consumed roles differ from Alias/descendant-owned roles")
    owner_ref = graph.parent_of[alias_ref]
    owner_prefix = f"tree.nodes[a0:{owner_ref.slot}]"
    incoming = {
        role for role in graph.source_roles
        if role.candidate_ref == alias_ref and role.role.startswith(owner_prefix + ".children[")
    }
    require(incoming and incoming.isdisjoint(expected_roles),
            "component role partition claimed the NominalBody-owned incoming Alias edge")
    require(not (component_context.consumed_roles & incoming),
            "selected Alias mapper consumed the NominalBody-owned incoming edge")
    _assert_component_generated_provenance(component_context, component_refs, pin_component)

    # Whole-member normalization is an independent result, not inferred from
    # selected component equality.
    full = normalize(candidate_doc, candidate_raw, source, fixture, candidate_schema, map_raw, route, pin_schema,
                     current_map_sha256)
    require(full.normalization_status == "Complete" and full.tree is not None,
            f"whole-member normalization did not complete: {full.issue}")
    require(full.candidate_parse_status == "Complete" and full.candidate_projection_status == "Complete",
            "whole-member normalization lost parser/serializer completion")
    require(full.provenance.unconsumed_candidate_roles == (),
            "whole-member normalization left candidate semantic roles unconsumed")
    require(set(full.provenance.consumed_source_roles) == set(graph.source_roles) and
            len(full.provenance.consumed_source_roles) == len(graph.source_roles),
            "whole-member consumed-role inventory differs from the complete candidate graph")
    whole_result = compare_graphs(full.tree, pin_tree)
    require(isinstance(whole_result, Equal), f"whole-member graph differs from captured Pin: {whole_result}")

    _wire_attack_controls(
        loaded, candidate_schema, map_raw, route, pin_schema, candidate_wire,
        pin_tree, fixture, alias_ref, graph, current_map_sha256,
    )
    _helper_only_mapper_controls(graph, alias_ref, source, fixture, pin_schema)


def _pin_getter_counterfactuals(pin_checker: Any, pin_schema: dict[str, Any],
                                pin_effective: dict[str, list[dict[str, Any]]],
                                pin_tree: dict[str, Any], alias_id: int) -> None:
    """Change one Pin Alias getter at a time on negative clones only."""
    from tools.candidate.source_closure_ast_comparison.compare import Mismatch, compare_graphs

    aliases = [row for row in pin_tree["objects"] if row.get("id") == alias_id]
    require(len(aliases) == 1, "counterfactual source Alias identity is absent or duplicated")
    baseline = aliases[0]

    def field_row(row: dict[str, Any], name: str) -> dict[str, Any]:
        matches = [item for item in row["fields"] if item.get("name") == name]
        require(len(matches) == 1, f"Pin Alias getter {name} is absent or duplicated")
        return matches[0]

    def change_location(tree: dict[str, Any], getter: str) -> None:
        row = next(item for item in tree["objects"] if item.get("id") == alias_id)
        record = field_row(row, getter)["value"]
        require(type(record) is dict and record.get("$record") == "Crystal::Location" and
                type(record.get("fields")) is list,
                f"{getter} counterfactual no longer has the captured inline Location record")
        columns = [item for item in record["fields"] if item.get("name") == "column_number"]
        require(len(columns) == 1 and type(columns[0].get("value")) is int,
                f"{getter} counterfactual has no exact integer column_number")
        columns[0]["value"] += 1

    def change_scalar(tree: dict[str, Any], getter: str, value: Any) -> None:
        row = next(item for item in tree["objects"] if item.get("id") == alias_id)
        field_row(row, getter)["value"] = value

    baseline_name_size = field_row(baseline, "name_size")["value"]
    require(type(baseline_name_size) is int and 0 <= baseline_name_size < (1 << 31) - 1,
            "captured Alias name_size cannot be shifted within Int32")
    counterfactuals: dict[str, Callable[[dict[str, Any]], None]] = {
        "location": lambda tree: change_location(tree, "location"),
        "end_location": lambda tree: change_location(tree, "end_location"),
        "name_size": lambda tree: change_scalar(tree, "name_size", baseline_name_size + 1),
        "visibility": lambda tree: change_scalar(tree, "visibility", {
            "$enum": "Crystal::Visibility", "declared_type": "Visibility", "name": "Protected", "value": 1,
        }),
        "doc": lambda tree: change_scalar(tree, "doc", "counterfactual Alias doc"),
    }
    for getter, change in counterfactuals.items():
        mutated = copy.deepcopy(pin_tree)
        change(mutated)
        pin_checker.SCHEMA = pin_schema
        pin_checker.validate_wire(mutated, pin_schema, pin_effective)
        comparison = compare_graphs(mutated, pin_tree)
        require(isinstance(comparison, Mismatch),
                f"Pin Alias {getter} counterfactual did not compare as an authenticated Mismatch: {comparison}")


def _wire_rejects_or_mismatches(mutated: dict[str, Any], label: str, loaded: dict[str, Any],
                                fixture: dict[str, Any], candidate_schema: dict[str, Any],
                                map_raw: bytes, route: Any, pin_schema: dict[str, Any],
                                candidate_wire: Any, pin_tree: dict[str, Any],
                                current_map_sha256: str) -> str:
    from tools.candidate.source_closure_ast_comparison.compare import Equal, Mismatch, compare_graphs

    raw = json.dumps(mutated, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    try:
        validated = candidate_wire.validate_artifact_bytes(
            raw, expected_sha256=sha256(raw),
            expected_member={"order": 0, "path": fixture["logical_path"], "bytes": fixture["bytes"], "sha256": fixture["sha256"]},
            capture=_capture_identity(fixture, loaded["candidate_doc"]["capture"]["head"], current_map_sha256),
            schema=candidate_schema, source_bytes=loaded["source"], candidate_schema_id=V5_ID,
        )
    except candidate_wire.CandidateWireError:
        return "wire-refused"
    result = normalize(validated, raw, loaded["source"], fixture, candidate_schema, map_raw, route, pin_schema,
                       current_map_sha256)
    if result.normalization_status in {"Unsupported", "Rejected"}:
        require(result.tree is None, f"{label}: refusal leaked a partial normalized tree")
        return "mapper-refused"
    require(result.normalization_status == "Complete" and result.tree is not None,
            f"{label}: mutation did not produce a typed refusal or complete tree")
    comparison = compare_graphs(result.tree, pin_tree)
    require(isinstance(comparison, Mismatch),
            f"{label}: complete-graph comparison was not a typed Mismatch: {comparison}")
    return "whole-member-mismatch"


def _wire_attack_controls(loaded: dict[str, Any], candidate_schema: dict[str, Any], map_raw: bytes,
                          route: Any, pin_schema: dict[str, Any], candidate_wire: Any,
                          pin_tree: dict[str, Any], fixture: dict[str, Any], alias_ref: Any, graph: Any,
                          current_map_sha256: str) -> None:
    document = loaded["candidate_doc"]
    nodes = document["tree"]["nodes"]
    alias = nodes[alias_ref.slot]
    outcomes: dict[str, str] = {}

    def mutate(label: str, change: Callable[[dict[str, Any]], None]) -> None:
        changed = copy.deepcopy(document)
        change(changed)
        outcomes[label] = _wire_rejects_or_mismatches(
            changed, label, loaded, fixture, candidate_schema, map_raw, route, pin_schema,
            candidate_wire, pin_tree, current_map_sha256,
        )

    def wrong_owner(changed: dict[str, Any]) -> None:
        root_slot = _slot(changed["tree"]["root"])
        body_slot = _slot(changed["tree"]["nodes"][root_slot]["children"][1])
        changed["tree"]["nodes"][body_slot]["kind"] = "ClassDef"

    def swapped_alias_slots(changed: dict[str, Any]) -> None:
        slot = alias_ref.slot
        children = changed["tree"]["nodes"][slot]["children"]
        children[0], children[1] = children[1], children[0]

    def changed_name(changed: dict[str, Any]) -> None:
        alias_slot = alias_ref.slot
        name_path_slot = _slot(changed["tree"]["nodes"][alias_slot]["children"][0])
        segment_slot = _slot(changed["tree"]["nodes"][name_path_slot]["children"][0])
        segment = changed["tree"]["nodes"][segment_slot]
        name = segment["name"]
        replacement = "Q" + name[1:]
        require(len(replacement.encode("utf-8")) == len(name.encode("utf-8")) and replacement != name,
                "same-width Alias-name mutation is malformed")
        segment["name"] = replacement

    def changed_value(changed: dict[str, Any]) -> None:
        value_slot = _slot(changed["tree"]["nodes"][alias_ref.slot]["children"][1])
        value_node = changed["tree"]["nodes"][value_slot]
        path_slot = _slot(value_node["children"][-1]) if value_node["kind"] == "UnionType" else value_slot
        path = changed["tree"]["nodes"][path_slot]
        segment_slot = _slot(path["children"][-1])
        segment = changed["tree"]["nodes"][segment_slot]
        name = segment["name"]
        replacement = name[:-1] + ("X" if name[-1] != "X" else "Y")
        require(len(replacement.encode("utf-8")) == len(name.encode("utf-8")),
                "same-width Alias-value mutation changed width")
        segment["name"] = replacement

    def shifted_alias_span(changed: dict[str, Any]) -> None:
        span = changed["tree"]["nodes"][alias_ref.slot]["span"]
        start, end = _span(changed["tree"]["nodes"][alias_ref.slot])
        require(end < len(loaded["source"]), "same-width Alias span shift would exceed the bound source")
        span["start_byte"], span["end_byte"] = start + 1, end + 1

    mutate("wrong_nominal_owner", wrong_owner)
    mutate("swapped_alias_name_value_slots", swapped_alias_slots)
    mutate("same_width_alias_name", changed_name)
    mutate("same_width_alias_value", changed_value)
    mutate("same_width_alias_span_shift", shifted_alias_span)
    if fixture["rhs_kind"] == "UnionType":
        def reverse_union(changed: dict[str, Any]) -> None:
            value_slot = _slot(changed["tree"]["nodes"][alias_ref.slot]["children"][1])
            arms = changed["tree"]["nodes"][value_slot]["children"]
            arms[0], arms[1] = arms[1], arms[0]
        mutate("reversed_union_arms", reverse_union)

    changed_source = loaded["source"].replace(b"AdamasV2", b"AdamasV3", 1)
    require(changed_source != loaded["source"] and len(changed_source) == len(loaded["source"]),
            "source binding negative must preserve byte length while changing identity")
    try:
        candidate_wire.validate_artifact_bytes(
            loaded["candidate_raw"], expected_sha256=sha256(loaded["candidate_raw"]),
            expected_member={"order": 0, "path": fixture["logical_path"], "bytes": fixture["bytes"], "sha256": fixture["sha256"]},
            capture=loaded["candidate_doc"]["capture"], schema=candidate_schema, source_bytes=changed_source,
            candidate_schema_id=V5_ID,
        )
    except candidate_wire.CandidateWireError:
        outcomes["changed_source_binding"] = "wire-refused"
    else:
        raise AssertionError("candidate wire validator accepted the same-length changed source binding")

    # Omission tests the whole member only. The source still contains the Alias;
    # if transport accepts this incomplete graph, normalize+Pin must not Equal.
    omitted = copy.deepcopy(document)
    body_slot = _slot(omitted["tree"]["nodes"][_slot(omitted["tree"]["root"])]["children"][1])
    omitted["tree"]["nodes"][body_slot]["children"] = [
        child for child in omitted["tree"]["nodes"][body_slot]["children"] if _slot(child) != alias_ref.slot
    ]
    omitted = _compact_candidate(omitted)
    outcomes["omitted_source_alias"] = _wire_rejects_or_mismatches(
        omitted, "omitted_source_alias", loaded, fixture, candidate_schema,
        map_raw, route, pin_schema, candidate_wire, pin_tree, current_map_sha256,
    )
    expected_controls = {
        "wrong_nominal_owner", "swapped_alias_name_value_slots", "same_width_alias_name",
        "same_width_alias_value", "same_width_alias_span_shift", "changed_source_binding", "omitted_source_alias",
    }
    if fixture["rhs_kind"] == "UnionType":
        expected_controls.add("reversed_union_arms")
    require(set(outcomes) == expected_controls and
            all(value in {"wire-refused", "mapper-refused", "whole-member-mismatch"}
                for value in outcomes.values()),
            "wire-authenticated falsifier set is incomplete or has an unknown result")


def _compact_candidate(document: dict[str, Any]) -> dict[str, Any]:
    changed = copy.deepcopy(document)
    tree = changed["tree"]
    nodes = tree["nodes"]
    root_slot = _slot(tree["root"])
    reachable: set[int] = set()
    pending = [root_slot]
    while pending:
        slot = pending.pop()
        if slot in reachable:
            continue
        require(0 <= slot < len(nodes), "candidate mutation contains an out-of-range child")
        reachable.add(slot)
        pending.extend(_slot(child) for child in nodes[slot]["children"])
    ordered = [slot for slot in range(len(nodes)) if slot in reachable]
    remap = {old: new for new, old in enumerate(ordered)}
    rewritten = []
    for old in ordered:
        row = copy.deepcopy(nodes[old])
        row["ref"]["slot"] = remap[old]
        for child in row["children"]:
            child["slot"] = remap[_slot(child)]
        rewritten.append(row)
    tree["nodes"] = rewritten
    tree["root"]["slot"] = remap[root_slot]
    tree["allocated_node_count"] = len(rewritten)
    return changed


def _helper_mapping_context(graph: Any, source: bytes, fixture: dict[str, Any], pin_schema: dict[str, Any]) -> tuple[Any, Any]:
    from tools.candidate.source_closure_ast_comparison import normalize as normalize_module

    mapping = normalize_module._mapping
    context = mapping._Context(graph, source, pin_schema, fixture["logical_path"],
                               normalize_module._locations.SourceIndex(source), None)
    return mapping, context


def _expect_helper_mapping_refusal(graph: Any, target_ref: Any, source: bytes, fixture: dict[str, Any],
                                   pin_schema: dict[str, Any], *, expected_code: str,
                                   expected_path: str, label: str) -> None:
    """Assert a tree-free refusal at the internal mapper seam, never at wire validation."""
    mapping, context = _helper_mapping_context(graph, source, fixture, pin_schema)
    try:
        mapping._MappingAPI(context).map_node(target_ref)
    except mapping.MappingUnsupported as exc:
        require((exc.code, exc.path) == (expected_code, expected_path),
                f"{label}: expected typed refusal {(expected_code, expected_path)!r}, got {(exc.code, exc.path)!r}")
        require(type(exc.reason) is str and bool(exc.reason), f"{label}: refusal has no reason")
        require(not context.cache and not context.consumed_roles and not context.generated,
                f"{label}: mapper performed work before its structural guard refused")
        require(exc.consumed_source_roles == () and exc.generated_constructor_nodes == (),
                f"{label}: refusal reports partial source-role or constructor effects")
        return
    raise AssertionError(f"{label}: helper-only invalid ownership unexpectedly mapped")


def _with_graph_changes(graph: Any, *, node_changes: dict[Any, dict[str, Any]] | None = None,
                        parent_changes: dict[Any, Any] | None = None,
                        extra_nodes: dict[Any, dict[str, Any]] | None = None,
                        extra_parents: dict[Any, Any] | None = None) -> Any:
    nodes = dict(graph.nodes)
    nodes.update(node_changes or {})
    parents = dict(graph.parent_of)
    parents.update(parent_changes or {})
    by_slot = graph.by_slot
    if extra_nodes:
        nodes.update(extra_nodes)
        by_slot = (*by_slot, *extra_nodes.keys())
    if extra_parents:
        parents.update(extra_parents)
    return dataclasses.replace(graph, nodes=nodes, parent_of=parents, by_slot=by_slot)


def _helper_only_mapper_controls(graph: Any, alias_ref: Any, source: bytes, fixture: dict[str, Any],
                                 pin_schema: dict[str, Any]) -> None:
    """Exercise mapper ownership guards on forged graph clones, not wire artifacts."""
    from tools.candidate.source_closure_ast_comparison import normalize as normalize_module

    alias_node = graph.nodes[alias_ref]
    alias_children = [_slot(child) for child in alias_node["children"]]
    name_ref, value_ref = (graph.by_slot[slot] for slot in alias_children)
    owner_body_ref = graph.parent_of[alias_ref]
    owner_ref = graph.parent_of[owner_body_ref]
    alias_path = f"tree.nodes[a0:{alias_ref.slot}].children"

    # Missing and wrongly typed direct Alias parents are separate graph shapes.
    missing_parent = _with_graph_changes(graph, parent_changes={alias_ref: None})
    _expect_helper_mapping_refusal(
        missing_parent, alias_ref, source, fixture, pin_schema,
        expected_code="UnsupportedTypeAliasOwner", expected_path=alias_path,
        label="Alias with no direct parent",
    )
    wrong_parent = _with_graph_changes(graph, parent_changes={alias_ref: owner_ref})
    _expect_helper_mapping_refusal(
        wrong_parent, alias_ref, source, fixture, pin_schema,
        expected_code="UnsupportedTypeAliasOwner", expected_path=alias_path,
        label="Alias attached directly to ModuleDef",
    )

    missing_body_owner = _with_graph_changes(graph, parent_changes={owner_body_ref: None})
    _expect_helper_mapping_refusal(
        missing_body_owner, alias_ref, source, fixture, pin_schema,
        expected_code="UnsupportedTypeAliasOwner", expected_path=alias_path,
        label="NominalBody with no direct ModuleDef owner",
    )

    # The body must be owned by the one admitted ModuleDef kind. These
    # helper-only clones keep the real NominalBody and Alias identities.
    for rejected_kind in ("ClassDef", "StructDef", "EnumDef", "MethodDef", "VisibilityModifier"):
        changed_owner = copy.deepcopy(graph.nodes[owner_ref])
        changed_owner["kind"] = rejected_kind
        forged = _with_graph_changes(graph, node_changes={owner_ref: changed_owner})
        _expect_helper_mapping_refusal(
            forged, alias_ref, source, fixture, pin_schema,
            expected_code="UnsupportedTypeAliasOwner", expected_path=alias_path,
            label=f"NominalBody under {rejected_kind}",
        )

    # The exact ModuleDef must retain the NominalBody as its final child.
    # Append a synthetic helper-only sibling and leave the source/authenticated
    # candidate document untouched.
    extra_ref = normalize_module._graph.NodeRef("a0", max(ref.slot for ref in graph.by_slot) + 1)
    segment_ref = next(ref for ref, node in graph.nodes.items() if node["kind"] == "PathSegment")
    extra_node = copy.deepcopy(graph.nodes[segment_ref])
    extra_node["ref"] = {"arena_ref": extra_ref.arena_ref, "slot": extra_ref.slot}
    changed_owner = copy.deepcopy(graph.nodes[owner_ref])
    changed_owner["children"] = [*changed_owner["children"],
                                  {"arena_ref": extra_ref.arena_ref, "slot": extra_ref.slot}]
    nonfinal = _with_graph_changes(
        graph, node_changes={owner_ref: changed_owner}, extra_nodes={extra_ref: extra_node},
        extra_parents={extra_ref: owner_ref},
    )
    _expect_helper_mapping_refusal(
        nonfinal, alias_ref, source, fixture, pin_schema,
        expected_code="UnsupportedTypeAliasOwner", expected_path=alias_path,
        label="NominalBody is not the final ModuleDef child",
    )

    if fixture["rhs_kind"] == "UnionType":
        union_ref = value_ref
        union_path = f"tree.nodes[a0:{union_ref.slot}].children"
        # First, keep the Alias child slot but forge the Union's direct parent.
        for parent_label, forged_parent in (("missing", None), ("not Alias", name_ref)):
            outside = _with_graph_changes(graph, parent_changes={union_ref: forged_parent})
            _expect_helper_mapping_refusal(
                outside, union_ref, source, fixture, pin_schema,
                expected_code="UnsupportedTypeAliasUnionOwner", expected_path=union_path,
                label=f"Union with {parent_label} direct parent",
            )

        # Then keep the parent map but move the Union out of Alias child slot 1.
        changed_alias = copy.deepcopy(alias_node)
        changed_alias["children"] = [alias_node["children"][0], alias_node["children"][0]]
        outside_second = _with_graph_changes(graph, node_changes={alias_ref: changed_alias})
        _expect_helper_mapping_refusal(
            outside_second, union_ref, source, fixture, pin_schema,
            expected_code="UnsupportedTypeAliasUnionOwner", expected_path=union_path,
            label="Union is not Alias child slot 1",
        )

        # A Union reached through an Alias with a broken outer owner chain must
        # report the Alias owner boundary, not misclassify this as a Union edge
        # failure.
        invalid_alias_owner = _with_graph_changes(graph, parent_changes={alias_ref: owner_ref})
        _expect_helper_mapping_refusal(
            invalid_alias_owner, union_ref, source, fixture, pin_schema,
            expected_code="UnsupportedTypeAliasOwner", expected_path=alias_path,
            label="Union under Alias with invalid Alias owner chain",
        )

        union_node = graph.nodes[union_ref]
        union_arm_refs = [graph.by_slot[_slot(child)] for child in union_node["children"]]
        require(len(union_arm_refs) == 2, "captured Union fixture no longer has two direct arms")

        def preserve_union_owner_chain(forged: Any, label: str) -> None:
            require(forged.parent_of.get(union_ref) == alias_ref and
                    forged.parent_of.get(alias_ref) == owner_body_ref and
                    forged.parent_of.get(owner_body_ref) == owner_ref and
                    forged.nodes[owner_ref]["kind"] == "ModuleDef" and
                    forged.nodes[owner_body_ref]["kind"] == "NominalBody" and
                    _slot(forged.nodes[owner_ref]["children"][-1]) == owner_body_ref.slot,
                    f"{label}: synthetic Union shape changed the admitted ModuleDef/NominalBody/Alias owner chain")

        # These are deliberately forged mapper-seam graphs. They bypass wire
        # validation so each refusal proves the typed Union shape guard itself.
        one_arm_node = copy.deepcopy(union_node)
        one_arm_node["children"] = [union_node["children"][0]]
        one_arm = _with_graph_changes(graph, node_changes={union_ref: one_arm_node})
        preserve_union_owner_chain(one_arm, "one-arm Union")
        _expect_helper_mapping_refusal(
            one_arm, union_ref, source, fixture, pin_schema,
            expected_code="UnsupportedTypeAliasUnion", expected_path=union_path,
            label="one-arm Alias RHS Union",
        )

        # Add a fresh path and segment with the captured arm's source geometry,
        # preserving one parent per node while exceeding the admitted arity.
        next_slot = max(ref.slot for ref in graph.by_slot) + 1
        third_path_ref = normalize_module._graph.NodeRef("a0", next_slot)
        third_segment_ref = normalize_module._graph.NodeRef("a0", next_slot + 1)
        third_path = copy.deepcopy(graph.nodes[union_arm_refs[0]])
        third_path["ref"] = {"arena_ref": third_path_ref.arena_ref, "slot": third_path_ref.slot}
        third_path["children"] = [{"arena_ref": third_segment_ref.arena_ref, "slot": third_segment_ref.slot}]
        source_segment_ref = graph.by_slot[_slot(graph.nodes[union_arm_refs[0]]["children"][0])]
        third_segment = copy.deepcopy(graph.nodes[source_segment_ref])
        third_segment["ref"] = {"arena_ref": third_segment_ref.arena_ref, "slot": third_segment_ref.slot}
        three_arm_node = copy.deepcopy(union_node)
        three_arm_node["children"] = [
            *union_node["children"],
            {"arena_ref": third_path_ref.arena_ref, "slot": third_path_ref.slot},
        ]
        three_arms = _with_graph_changes(
            graph, node_changes={union_ref: three_arm_node},
            extra_nodes={third_path_ref: third_path, third_segment_ref: third_segment},
            extra_parents={third_path_ref: union_ref, third_segment_ref: third_path_ref},
        )
        preserve_union_owner_chain(three_arms, "three-arm Union")
        _expect_helper_mapping_refusal(
            three_arms, union_ref, source, fixture, pin_schema,
            expected_code="UnsupportedTypeAliasUnion", expected_path=union_path,
            label="more-than-two-arm Alias RHS Union",
        )

        non_path_arm = copy.deepcopy(graph.nodes[union_arm_refs[0]])
        non_path_arm["kind"] = "NumberLiteral"
        non_path = _with_graph_changes(graph, node_changes={union_arm_refs[0]: non_path_arm})
        preserve_union_owner_chain(non_path, "non-Path arm Union")
        _expect_helper_mapping_refusal(
            non_path, union_ref, source, fixture, pin_schema,
            expected_code="UnsupportedTypeAliasUnion", expected_path=union_path,
            label="non-Path Alias RHS Union arm",
        )

        nested_union_arm = copy.deepcopy(graph.nodes[union_arm_refs[0]])
        nested_union_arm["kind"] = "UnionType"
        nested_union = _with_graph_changes(graph, node_changes={union_arm_refs[0]: nested_union_arm})
        preserve_union_owner_chain(nested_union, "nested Union arm")
        _expect_helper_mapping_refusal(
            nested_union, union_ref, source, fixture, pin_schema,
            expected_code="UnsupportedTypeAliasUnion", expected_path=union_path,
            label="nested Union arm in Alias RHS",
        )

    # The constant name is a closed one-segment, relative Path. These
    # helper-only forgeries bypass the transport checker on purpose.
    name_node = graph.nodes[name_ref]
    absolute_name = copy.deepcopy(name_node)
    absolute_name["path_is_absolute"] = True
    _expect_helper_mapping_refusal(
        _with_graph_changes(graph, node_changes={name_ref: absolute_name}), alias_ref,
        source, fixture, pin_schema,
        expected_code="UnsupportedTypeAliasName", expected_path=alias_path,
        label="absolute Alias name Path",
    )

    name_segment_ref = graph.by_slot[_slot(name_node["children"][0])]
    extra_name_ref = normalize_module._graph.NodeRef("a0", max(ref.slot for ref in graph.by_slot) + 1)
    extra_name_segment = copy.deepcopy(graph.nodes[name_segment_ref])
    extra_name_segment["ref"] = {"arena_ref": extra_name_ref.arena_ref, "slot": extra_name_ref.slot}
    changed_name = copy.deepcopy(name_node)
    changed_name["children"] = [*changed_name["children"],
                                 {"arena_ref": extra_name_ref.arena_ref, "slot": extra_name_ref.slot}]
    multisegment = _with_graph_changes(
        graph, node_changes={name_ref: changed_name}, extra_nodes={extra_name_ref: extra_name_segment},
        extra_parents={extra_name_ref: name_ref},
    )
    _expect_helper_mapping_refusal(
        multisegment, alias_ref, source, fixture, pin_schema,
        expected_code="UnsupportedTypeAliasName", expected_path=alias_path,
        label="multi-segment Alias name Path",
    )


def _source_owned_node(slot: int, kind: str, start: int, end: int, *,
                       children: tuple[int, ...] = (), name: str | None = None,
                       value: str | None = None, path_is_absolute: bool = False) -> dict[str, Any]:
    """Build a source-owned semantic row for isolated helper-dispatch controls."""
    return {
        "ref": {"arena_ref": "a0", "slot": slot},
        "kind": kind,
        "span": {"revision_ref": "r0", "start_byte": start, "end_byte": end},
        "name": name,
        "value": value,
        "call_form": None,
        "name_span": None,
        "path_is_absolute": path_is_absolute,
        "is_struct": False,
        "is_abstract": False,
        "visibility": None,
        "end_span": None,
        "integer_literal": None,
        "header_span": None,
        "children": [{"arena_ref": "a0", "slot": child} for child in children],
        "block_parameters": [],
    }


def _source_owned_graph(rows: list[dict[str, Any]]) -> Any:
    """Create a tree-free CandidateGraph for mapper helper controls only."""
    from tools.candidate.source_closure_ast_comparison import normalize as normalize_module

    graph_module = normalize_module._graph
    require(bool(rows), "source-owned helper graph cannot be empty")
    refs = tuple(graph_module.NodeRef("a0", slot) for slot in range(len(rows)))
    nodes = {refs[index]: row for index, row in enumerate(rows)}
    parent_of: dict[Any, Any | None] = {refs[0]: None}
    for parent_ref, row in nodes.items():
        for child in row["children"]:
            child_ref = graph_module.NodeRef(child["arena_ref"], child["slot"])
            require(child_ref not in parent_of, "source-owned helper graph has repeated or multiple parents")
            parent_of[child_ref] = parent_ref
    require(set(parent_of) == set(refs), "source-owned helper graph has an unreachable row")
    return graph_module.CandidateGraph(
        document={}, root=refs[0], nodes=nodes, by_slot=refs, parent_of=parent_of,
        preorder=refs, transport_roles=(), source_roles=(),
    )


def _source_owned_map(rows: list[dict[str, Any]], source: bytes, member_path: str,
                      pin_schema: dict[str, Any]) -> Any:
    """Exercise constructor_mapping's full dispatch with helper-only source rows."""
    from tools.candidate.source_closure_ast_comparison import normalize as normalize_module

    graph = _source_owned_graph(rows)
    return normalize_module._mapping._map_authenticated_graph(
        graph, source, pin_schema, member_path,
        normalize_module._locations.SourceIndex(source),
    )


def _source_owned_helper_mapping_controls(pin_schema: dict[str, Any]) -> None:
    """Preserve existing SelfType/TypeDeclaration dispatch outside Alias capture parity."""
    helper_path = "helper-only/type-alias-pin-projection.cr"
    public_visibility = {
        "$enum": "Crystal::Visibility", "declared_type": "Visibility", "name": "Public", "value": 0,
    }

    def location(source: bytes, offset: int) -> dict[str, Any]:
        line, column = _source_position(source, offset)
        return {"$record": "Crystal::Location", "fields": [
            {"name": "filename", "value": helper_path},
            {"name": "line_number", "value": line},
            {"name": "column_number", "value": column},
        ]}

    self_source = b"self"
    self_result = _source_owned_map(
        [_source_owned_node(0, "SelfType", 0, 4, value="self")],
        self_source, helper_path, pin_schema,
    )
    self_rows = {row["id"]: row for row in self_result.tree["objects"]}
    self_root = self_rows[self_result.tree["root"]["$ref"]]
    self_fields = _pin_fields(self_root)
    require(self_root["type"] == "Crystal::Self" and self_fields.get("location") == {
        "$record": "Crystal::Location", "fields": [
            {"name": "filename", "value": helper_path},
            {"name": "line_number", "value": 1},
            {"name": "column_number", "value": 1},
        ],
    } and self_fields.get("end_location") is None and self_fields.get("doc") is None and
        self_fields.get("name_location") is None and self_fields.get("name_size") == 0 and
        self_fields.get("visibility") == public_visibility,
        "source-owned SelfType dispatch no longer preserves its expected Crystal::Self getters")
    require(self_result.consumed_source_roles == () and self_result.generated_constructor_nodes == (),
            "source-owned SelfType control unexpectedly claims candidate roles or generated nodes")

    malformed_source = b"SELF"
    try:
        _source_owned_map(
            [_source_owned_node(0, "SelfType", 0, 4, value="self")],
            malformed_source, helper_path, pin_schema,
        )
    except Exception as exc:
        from tools.candidate.source_closure_ast_comparison import normalize as normalize_module
        mapping = normalize_module._mapping
        require(isinstance(exc, mapping.MappingUnsupported) and
                (exc.code, exc.path) == ("SelfTypeSourceMismatch", "tree.nodes[a0:0].span"),
                f"malformed source-owned SelfType refusal changed: {type(exc).__name__}: {exc}")
        require(exc.consumed_source_roles == () and exc.generated_constructor_nodes == (),
                "malformed source-owned SelfType refusal reports partial effects")
    else:
        raise AssertionError("source-owned malformed SelfType unexpectedly mapped")

    def type_declaration_rows(source: bytes, variable_kind: str, variable_name: str,
                              variable_end: int, type_start: int) -> list[dict[str, Any]]:
        type_end = len(source)
        return [
            _source_owned_node(0, "TypeDeclaration", 0, type_end, children=(1, 2)),
            _source_owned_node(1, variable_kind, 0, variable_end, name=variable_name),
            _source_owned_node(2, "Path", type_start, type_end, children=(3,)),
            _source_owned_node(3, "PathSegment", type_start, type_end, name="Bar"),
        ]

    for source, variable_kind, variable_name, variable_end, type_start, expected_type in (
        (b"foo : Bar", "Var", "foo", 3, 6, "Crystal::Var"),
        (b"@foo : Bar", "InstanceVariable", "@foo", 4, 7, "Crystal::InstanceVar"),
    ):
        result = _source_owned_map(
            type_declaration_rows(source, variable_kind, variable_name, variable_end, type_start),
            source, helper_path, pin_schema,
        )
        rows_by_id = {row["id"]: row for row in result.tree["objects"]}
        root = rows_by_id[result.tree["root"]["$ref"]]
        fields = _pin_fields(root)
        variable = _pin_row(rows_by_id, fields.get("var"), "TypeDeclaration.var")
        variable_fields = _pin_fields(variable)
        declared_type = _pin_row(rows_by_id, fields.get("declared_type"), "TypeDeclaration.declared_type")
        type_fields = _pin_fields(declared_type)
        require(root["type"] == "Crystal::TypeDeclaration" and variable["type"] == expected_type and
                variable_fields.get("name") == variable_name and fields.get("name_size") == len(variable_name.encode("ascii")) and
                fields.get("doc") is None and fields.get("value") is None and
                fields.get("visibility") == public_visibility and
                fields.get("location") == location(source, 0) and
                fields.get("end_location") == location(source, len(source) - 1) and
                fields.get("name_location") is None and
                declared_type["type"] == "Crystal::Path" and
                type_fields.get("names") == {"$sequence": "Array(String)", "items": ["Bar"]} and
                type_fields.get("global") is False and type_fields.get("name_size") == len(b"Bar") and
                type_fields.get("location") == location(source, type_start) and
                type_fields.get("end_location") == location(source, len(source) - 1) and
                type_fields.get("visibility") == public_visibility,
                f"source-owned {variable_kind} TypeDeclaration branch changed its constructor/getter projection")
        require(result.consumed_source_roles == () and result.generated_constructor_nodes == (),
                f"source-owned {variable_kind} TypeDeclaration control unexpectedly claims candidate roles or generated nodes")

    initializer_source = b"foo : Bar = 1"
    initializer_rows = [
        _source_owned_node(0, "TypeDeclaration", 0, len(initializer_source), children=(1, 2, 4)),
        _source_owned_node(1, "Var", 0, 3, name="foo"),
        _source_owned_node(2, "Path", 6, 9, children=(3,)),
        _source_owned_node(3, "PathSegment", 6, 9, name="Bar"),
        _source_owned_node(4, "NumberLiteral", 12, 13, value="1"),
    ]
    try:
        _source_owned_map(initializer_rows, initializer_source, helper_path, pin_schema)
    except Exception as exc:
        from tools.candidate.source_closure_ast_comparison import normalize as normalize_module
        mapping = normalize_module._mapping
        require(isinstance(exc, mapping.MappingUnsupported) and
                (exc.code, exc.path) == ("UnsupportedTypeDeclaration", "tree.nodes[a0:0].children"),
                f"TypeDeclaration initializer refusal changed: {type(exc).__name__}: {exc}")
        require(exc.consumed_source_roles == () and exc.generated_constructor_nodes == (),
                "TypeDeclaration initializer refusal reports partial effects")
    else:
        raise AssertionError("source-owned TypeDeclaration with initializer unexpectedly mapped")


def run(mode: str) -> None:
    from tools.candidate.source_closure_candidate_schema_route import select_candidate_schema
    from tools.candidate import source_closure_candidate_schema_v5 as schema_v5

    route = select_candidate_schema(V5_ID)
    require(route.schema_id == V5_ID and route.version == 5 and
            route.map_path == "tools/candidate/source_closure_candidate_schema_v5.json",
            "active candidate schema route differs from V5")
    map_path = ROOT / route.map_path
    candidate_schema, current_map_sha256 = schema_v5.load_verified_schema_binding(ROOT, map_path)
    map_raw = read_regular(map_path, expected_sha256=current_map_sha256,
                           label="authoritative loader-bound V5 schema map")
    require(sha256(map_raw) == current_map_sha256 and strict_json(map_raw, "authoritative V5 schema map") == candidate_schema,
            "current V5 map bytes differ from the authoritative loader result")
    bindings = load_bindings(current_map_sha256)

    pin_checker = load_module(PIN_CHECKER_PATH, "alias_pin_full_ast_checker")
    pin_schema, pin_schema_bytes = pin_checker.read_schema()
    require(sha256(pin_schema_bytes) == PIN_SCHEMA_SHA256, "public Pin schema bytes differ from the pinned capture schema")
    pin_checker.SCHEMA = pin_schema
    pin_effective = pin_checker.effective_fields(pin_schema)
    candidate_wire_raw = read_regular(V5_WIRE_PATH,
                                      expected_sha256=bindings["capture"]["candidate"]["wire_sha256"],
                                      label="fresh capture-bound candidate wire")
    candidate_wire = load_module(V5_WIRE_PATH, "alias_candidate_v5_wire")

    fixtures = bindings["fixtures"]
    for fixture in fixtures:
        captured = load_artifacts(bindings, fixture, pin_checker, pin_schema, pin_effective,
                                  candidate_wire, candidate_schema, map_raw, current_map_sha256)
        if mode == "red":
            check_red(captured, bindings, candidate_schema, map_raw, route, pin_schema, current_map_sha256)
        else:
            check_supported(captured, bindings, candidate_schema, map_raw, route, pin_schema,
                            candidate_wire, pin_checker, pin_effective, current_map_sha256)
    _source_owned_helper_mapping_controls(pin_schema)
    print(f"PASS mode={mode} fixtures={len(fixtures)} source-owned-helper-controls=5 "
          f"Pin=1.21.1 V5-loader-sha256={current_map_sha256}")

def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mode", choices=("red", "supported"), default="supported")
    args = parser.parse_args(argv)
    run(args.mode)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
