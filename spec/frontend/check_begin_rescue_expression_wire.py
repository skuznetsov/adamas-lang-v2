#!/usr/bin/env python3
"""Check frozen historical Begin/Rescue V5 artifacts and active wire guards.

The four accepted artifacts are immutable Parser -> MemberSerializer captures.
The mutations in this checker are separate synthetic wire/source falsifiers;
they do not claim parser parity, Pin equality, or runtime exception semantics.
"""
from __future__ import annotations

import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import sys
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
HISTORICAL_FIXTURE_DIR = ROOT / "spec/frontend/fixtures/begin_rescue_expression/current-v5-successor-c29d791c"
FIXTURE_DIR = HISTORICAL_FIXTURE_DIR
MANIFEST_PATH = FIXTURE_DIR / "capture-manifest.json"
EXPECTED_MANIFEST_SHA256 = "741bebb207d6e629944137ed0a95ba2ecd1d361ee60821938507474004bd60f1"
CAPTURE_RESULT_SHA256 = "78ae0272763b8ba70254b61bc714d7f162a9def5213523c8f7422b702670e90f"
ACTIVE_MAP_PATH = ROOT / "tools/candidate/source_closure_candidate_schema_v5.json"
HISTORICAL_MAP_PATH = ROOT / "tools/candidate/schema_history/source_closure_candidate_schema_v5.c29d791c5c57033801a3062f800b4f1a1e2f826c4e8ecd11358360851bf2067c.json"
PREDECESSOR_PATH = ROOT / "tools/candidate/schema_history/source_closure_candidate_schema_v5.48c3f04bfdfcf5722e553a05047212718f75f7ed0fa8b60d238b4702c2cd1a26.json"
SCHEMA_LOADER_PATH = ROOT / "tools/candidate/source_closure_candidate_schema_v5.py"
WIRE_PATH = ROOT / "tools/candidate/source_closure_candidate_tree/wire.py"
V5_ID = "adamas-v2-candidate-syntax-graph/v5"
ACTIVE_SCHEMA_SHA256 = "1c65fd0292f09014f6f25e6591e3b725800b0bb1dd4cd495ab0ffa8620140578"
ACTIVE_CANONICAL_SCHEMA_SHA256 = "15caf0bb82c188e629f8e3c432a3984580206e8149e0a9b6df8179a32e4f5e9b"
HISTORICAL_SCHEMA_SHA256 = "c29d791c5c57033801a3062f800b4f1a1e2f826c4e8ecd11358360851bf2067c"
HISTORICAL_CANONICAL_SCHEMA_SHA256 = "6563afcc75304dd810b90035c4a51eac36a4c45c0992af05ca331f67d734c61a"
PREDECESSOR_SHA256 = "48c3f04bfdfcf5722e553a05047212718f75f7ed0fa8b60d238b4702c2cd1a26"
IMMEDIATE_PREDECESSOR_PATH = ROOT / "tools/candidate/schema_history/source_closure_candidate_schema_v5.241b0f3b054c60126dd5746a1fc437908b1470589bd259b41f466e1e624a711f.json"
IMMEDIATE_PREDECESSOR_SHA256 = "241b0f3b054c60126dd5746a1fc437908b1470589bd259b41f466e1e624a711f"
FAMILY_KINDS = {"BeginRescue", "RescueArm", "RescueTypeList"}
EXPECTED_CASES = (
    "assignment_control",
    "assignment_positive",
    "method_control",
    "method_positive",
)
EXPECTED_GUARD = "Begin/Rescue transport is guard-only in this V5 wire profile"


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



def read_regular(path: Path, *, digest: str | None = None, label: str) -> bytes:
    require(path.is_absolute(), f"{label}: path is not absolute")
    require(not path.is_symlink() and path.is_file(), f"{label}: absent, aliased, or not a regular file")
    require(path.resolve(strict=True) == path, f"{label}: path is not canonical")
    raw = path.read_bytes()
    if digest is not None:
        require(sha256(raw) == digest, f"{label}: SHA-256 differs from its frozen binding")
    return raw


def strict_json(raw: bytes, label: str) -> Any:
    def unique_pairs(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
        result: dict[str, Any] = {}
        for key, value in pairs:
            if key in result:
                raise ValueError(f"duplicate {label} key {key!r}")
            result[key] = value
        return result

    return json.loads(raw.decode("utf-8", "strict"), object_pairs_hook=unique_pairs,
                      parse_constant=lambda value: (_ for _ in ()).throw(ValueError(value)))


def load_module(path: Path, name: str) -> Any:
    require(path.is_absolute(), f"{name}: implementation path is not absolute")
    before = read_regular(path, label=f"{name} implementation")
    spec = importlib.util.spec_from_file_location(name, path)
    require(spec is not None and spec.loader is not None, f"{name}: implementation cannot be loaded")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(name, None)
        raise
    after = read_regular(path, label=f"{name} implementation")
    require(before == after, f"{name}: implementation changed while loading")
    return module


def active_schema_and_digest(wire: Any) -> tuple[Any, Any, str]:
    loader = load_module(SCHEMA_LOADER_PATH, "_begin_rescue_successor_schema_loader")
    require(callable(getattr(loader, "load_verified_schema_binding", None)),
            "successor loader has no verified schema binding entry point")
    schema, digest = loader.load_verified_schema_binding(ROOT, ACTIVE_MAP_PATH)
    require(type(schema) is dict and schema.get("schema_id") == V5_ID and schema.get("version") == 5,
            "active loader did not return the explicit V5 successor map")
    require(type(digest) is str and digest == sha256(read_regular(ACTIVE_MAP_PATH, label="active schema map"))
            and digest == ACTIVE_SCHEMA_SHA256,
            "active loader digest is not the frozen current successor-map digest")
    domain = schema.get("enum_domains", {}).get("SyntaxNodeKind")
    require(type(domain) is list and len(domain) == 82
            and domain.count("RangeLiteral") == 1
            and domain[77:80] == ["BeginRescue", "RescueArm", "RescueTypeList"]
            and domain[80] == "RangeLiteral"
            and domain[81] == "TupleLiteral"
            and len(set(domain)) == 82,
            "active map does not bind the 82-kind TupleLiteral plus RangeLiteral and Begin/Rescue domain")
    canonical = sha256(wire.canonical_json(schema))
    require(canonical == ACTIVE_CANONICAL_SCHEMA_SHA256,
            "active map canonical digest differs from the frozen wire constant")
    return loader, schema, digest


def historical_schema_and_digest(wire: Any) -> tuple[dict[str, Any], str, bytes]:
    raw = read_regular(
        HISTORICAL_MAP_PATH,
        digest=HISTORICAL_SCHEMA_SHA256,
        label="closed historical c29d Begin/Rescue schema map",
    )
    schema = strict_json(raw, "historical c29d schema map")
    require(type(schema) is dict and schema.get("schema_id") == V5_ID and schema.get("version") == 5,
            "historical map is not the exact V5 schema identity")
    domain = schema.get("enum_domains", {}).get("SyntaxNodeKind")
    require(type(domain) is list and len(domain) == 80
            and "RangeLiteral" not in domain
            and domain[77:] == ["BeginRescue", "RescueArm", "RescueTypeList"],
            "historical c29d map is not the immutable 80-kind Begin/Rescue epoch")
    canonical = sha256(wire.canonical_json(schema))
    require(canonical == HISTORICAL_CANONICAL_SCHEMA_SHA256,
            "historical c29d canonical digest differs from the closed legacy tuple")
    return schema, sha256(raw), raw


def load_fixture_rows(
    wire: Any,
    historical_schema: dict[str, Any],
    historical_digest: str,
) -> dict[str, tuple[dict[str, Any], bytes, bytes]]:
    manifest_raw = read_regular(MANIFEST_PATH, digest=EXPECTED_MANIFEST_SHA256,
                                label="historical Begin/Rescue capture manifest")
    manifest = strict_json(manifest_raw, "capture manifest")
    require(type(manifest) is dict and set(manifest) == {
        "schema", "candidate_schema_id", "candidate_schema_version", "successor_schema_sha256", "capture_batch", "members",
    }, "capture manifest fields differ from the closed checker contract")
    batch = manifest["capture_batch"]
    require(batch == json.loads('{"artifact_count":12,"binding_bytes":136676839,"binding_count":5405,"candidate_schema":{"id":"adamas-v2-candidate-syntax-graph/v5","map":"tools/candidate/source_closure_candidate_schema_v5.json","map_canonical_sha256":"6563afcc75304dd810b90035c4a51eac36a4c45c0992af05ca331f67d734c61a","map_raw_sha256":"c29d791c5c57033801a3062f800b4f1a1e2f826c4e8ecd11358360851bf2067c","version":5},"capture_adapter_sha256":"c3c57de36f18452dc12bd4ce6dd9fb86a5daefa742a95a2150f027b1fe1b04ac","capture_driver_sha256":"971207a9e0e2bb475cbeaf405d71e4e8bd2542a1e1eb3308adc39e974d90d915","capture_finalizer_sha256":null,"capture_result_ref":"/private/tmp/adamas-v2-postsplit-v5-epoch-refresh-prep-20261012-03/execution-01/capture-result.json","capture_result_sha256":"78ae0272763b8ba70254b61bc714d7f162a9def5213523c8f7422b702670e90f","capture_result_status":"captured_only_no_mapping_claim","child_count":12,"fresh_pin_child_count":0,"head":"bd159c3d6086961080a052f24892fa4f36cec082","history_map":{"path":"tools/candidate/schema_history/source_closure_candidate_schema_v5.241b0f3b054c60126dd5746a1fc437908b1470589bd259b41f466e1e624a711f.json","sha256":"241b0f3b054c60126dd5746a1fc437908b1470589bd259b41f466e1e624a711f"},"identity_scope":"Twelve fresh public Parser/MemberSerializer outputs under the exact frozen successor raw map. The supplied head is recorded as an identity coordinate for the frozen working-tree bytes; no CaptureRunner/VerifiedView certification, fresh Pin production, Pin equality, or semantic parity is claimed.","input_snapshot_sha256":"e718ce084a105b09a5a0e8006b7004f346e6cbecbc97f3841c3f7ce52ef43d59","input_snapshot_unchanged":true,"map_source_count":62,"pin":{"checker":"tools/oracle/check_source_closure_full_ast_pin.py","checker_sha256":"3890bd62c482e7da91d385ff145d8f4fabf85a52a01a31f0eba70ce4a61c700e","commit":"73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef","schema_map":"tools/oracle/pin_full_ast_projection/schema-v1.json","schema_sha256":"feae9121410ddd2a414db15d1c5006f8868ee27ead9e2389fc9a2b6cb746e00d","tree":"730a7bb495489de56f9d9681e2f6fbcf86d64794","version":"1.21.1"},"pin_policy":"Prior immutable Pin artifacts are only byte-verified inputs; any future epoch copy must retain exact bytes and cite its prior path/hash.","prepared_binding_bytes":136676839,"prepared_binding_count":5405,"prepared_snapshot_sha256":"e718ce084a105b09a5a0e8006b7004f346e6cbecbc97f3841c3f7ce52ef43d59","prepared_state_sha256":"358bde32eabdea78c15983faabd7471016ade23419b879795592ba8e21950026","prepared_state_status":"prepared_not_captured","source_freeze_manifest_ref":"/private/tmp/adamas-v2-postsplit-v5-epoch-refresh-prep-20261012-03/root-source-freeze.json","source_freeze_manifest_sha256":"abeb1af5f53333d47e8ec4fb966df0587b646cb682fb1a0bc3bf8d1f002ed6c5","source_manifest_member_count":12,"source_manifest_ref":"/private/tmp/adamas-v2-postsplit-v5-epoch-refresh-prep-20261012-03/source-manifest.json","source_manifest_sha256":"6ae0fadff48b64029885ea303e51494b48b18c571cf4b4d58d64b7922eeefaa6","supervisor_sha256":"8dfecbe7f8792825d12c3f24366cef00f52d49919fa1486dd9b56e6b6f8865c2"}'), "capture batch differs from the exact frozen historical 12-output provenance")
    require(type(batch) is dict and batch.get("capture_result_sha256") == CAPTURE_RESULT_SHA256
            and batch.get("capture_result_status") == "captured_only_no_mapping_claim"
            and batch.get("candidate_schema", {}).get("map_raw_sha256") == historical_digest
            and batch.get("head") == "bd159c3d6086961080a052f24892fa4f36cec082"
            and batch.get("child_count") == 12 and batch.get("artifact_count") == 12
            and batch.get("fresh_pin_child_count") == 0 and batch.get("input_snapshot_unchanged") is True
            and batch.get("source_freeze_manifest_sha256") == "abeb1af5f53333d47e8ec4fb966df0587b646cb682fb1a0bc3bf8d1f002ed6c5",
            "capture batch does not bind the frozen 12-artifact historical run")
    require(manifest["schema"] == "adamas-v2-begin-rescue-expression-captures/v1"
            and manifest["candidate_schema_id"] == V5_ID
            and manifest["candidate_schema_version"] == 5
            and manifest["successor_schema_sha256"] == historical_digest,
            "capture manifest does not bind the immutable historical epoch")
    rows = manifest["members"]
    require(type(rows) is list and [row.get("case") for row in rows] == list(EXPECTED_CASES),
            "capture manifest does not contain the four exact frontier cases in order")
    result: dict[str, tuple[dict[str, Any], bytes, bytes]] = {}
    for row in rows:
        require(type(row) is dict and set(row) == {
            "case", "source", "source_bytes", "source_sha256", "candidate", "candidate_bytes", "candidate_sha256", "capture_receipt",
        }, f"{row.get('case')}: capture row fields differ from the closed checker contract")
        case = row["case"]
        require(type(case) is str and case not in result, "capture manifest contains a duplicate or invalid case")
        source_relative = f"spec/frontend/fixtures/begin_rescue_expression/current-v5-successor-c29d791c/{case}.cr"
        candidate_relative = f"spec/frontend/fixtures/begin_rescue_expression/current-v5-successor-c29d791c/{case}.candidate-v5.json"
        require(row["source"] == source_relative and row["candidate"] == candidate_relative,
                f"{case}: fixture paths differ from the pinned historical c29d layout")
        source_path = ROOT / source_relative
        candidate_path = ROOT / candidate_relative
        source = read_regular(source_path, digest=row["source_sha256"], label=f"{case} source")
        artifact_raw = read_regular(candidate_path, digest=row["candidate_sha256"], label=f"{case} artifact")
        require(type(row["source_bytes"]) is int and row["source_bytes"] == len(source)
                and type(row["candidate_bytes"]) is int and row["candidate_bytes"] == len(artifact_raw),
                f"{case}: source or artifact byte count differs from the frozen binding")
        receipt = row["capture_receipt"]
        require(type(receipt) is dict and receipt.get("capture_result_sha256") == CAPTURE_RESULT_SHA256
                and receipt.get("capture_id") == f"begin_rescue_{case}"
                and receipt.get("status") == "PASS" and receipt.get("exit_code") == 0
                and receipt.get("timed_out") is False and receipt.get("streams_complete") is True
                and receipt.get("process_group_absent_after_cleanup") is True
                and receipt.get("artifact") == {"bytes": len(artifact_raw), "sha256": sha256(artifact_raw)}
                and receipt.get("producer_receipt_sha256") == receipt.get("stdout", {}).get("sha256")
                and receipt.get("stderr") == {"bytes": 0, "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"}
                and receipt.get("tree_sha256") == receipt.get("prior_tree_sha256"),
                f"{case}: immutable historical capture receipt is incomplete or differs from its held tree")
        artifact = wire.parse_json(artifact_raw, cap=wire.MAX_ARTIFACT_BYTES_EACH, label=f"{case} artifact")
        require(type(artifact) is dict and artifact.get("schema") == V5_ID
                and artifact.get("parse") == {"status": "Complete", "issue": None}
                and artifact.get("projection") == {"status": "Complete", "issue": None}
                and type(artifact.get("tree")) is dict,
                f"{case}: fixture is not a complete V5 candidate tree")
        require(type(artifact.get("capture")) is dict
                and artifact["capture"].get("schema_sha256") == historical_digest
                and artifact["capture"].get("candidate_schema_id") == V5_ID
                and artifact["capture"].get("candidate_schema_version") == 5,
                f"{case}: producer identity does not bind the exact historical c29d digest")
        member = artifact.get("member")
        require(type(member) is dict and member.get("bytes") == len(source)
                and member.get("sha256") == sha256(source),
                f"{case}: candidate member does not bind the frozen source bytes")
        expected = {"order": member.get("order"), "path": member.get("path"),
                    "bytes": len(source), "sha256": sha256(source)}
        wire.validate_artifact_bytes(
            artifact_raw,
            expected_sha256=sha256(artifact_raw),
            expected_member=expected,
            capture=artifact["capture"],
            schema=historical_schema,
            source_bytes=source,
            candidate_schema_id=V5_ID,
            verified_schema_sha256=historical_digest,
        )
        require(receipt["tree_sha256"] == capture_receipt_tree_sha256(artifact["tree"]),
                f"{case}: recorded exact tree digest differs from the fresh candidate")
        family_count = sum(node.get("kind") in FAMILY_KINDS for node in artifact["tree"]["nodes"])
        if case.endswith("_positive"):
            require(family_count >= 3, f"{case}: producer capture omitted Begin/Rescue family nodes")
        else:
            require(family_count == 0, f"{case}: control unexpectedly contains Begin/Rescue family nodes")
        result[case] = (artifact, source, artifact_raw)
    return result


def validate_document(wire: Any, document: dict[str, Any], source: bytes,
                      schema: dict[str, Any], verified_digest: str | None) -> None:
    raw = wire.canonical_json(document)
    capture = copy.deepcopy(document["capture"])
    member = copy.deepcopy(document["member"])
    wire.validate_artifact_bytes(
        raw,
        expected_sha256=sha256(raw),
        expected_member=member,
        capture=capture,
        schema=schema,
        source_bytes=source,
        candidate_schema_id=V5_ID,
        verified_schema_sha256=verified_digest,
    )


def expect_refusal(wire: Any, label: str, document: dict[str, Any], source: bytes,
                   schema: dict[str, Any], digest: str | None, contains: str | None = None) -> str:
    try:
        validate_document(wire, document, source, schema, digest)
    except wire.CandidateWireError as exc:
        message = str(exc)
        if contains is not None:
            require(contains in message, f"{label}: refusal was imprecise: {message}")
        return message
    raise AssertionError(f"{label}: invalid Begin/Rescue input was accepted")


def slot(node: dict[str, Any], field: str) -> list[int]:
    return [ref["slot"] for ref in node[field]]


def begin_slots(document: dict[str, Any]) -> tuple[list[dict[str, Any]], list[list[int]]]:
    nodes = document["tree"]["nodes"]
    children = [slot(node, "children") for node in nodes]
    begins = [index for index, node in enumerate(nodes) if node.get("kind") == "BeginRescue"]
    return nodes, [children[index] for index in begins]


def _reachable_reindex(document: dict[str, Any]) -> None:
    tree = document["tree"]
    old_nodes = tree["nodes"]
    root = tree["root"]["slot"]
    reachable: set[int] = set()
    pending = [root]
    while pending:
        current = pending.pop()
        if current in reachable:
            continue
        reachable.add(current)
        pending.extend(ref["slot"] for ref in old_nodes[current]["children"])
    ordered = sorted(reachable)
    remap = {old: new for new, old in enumerate(ordered)}
    new_nodes = []
    for old in ordered:
        node = copy.deepcopy(old_nodes[old])
        node["ref"] = {"arena_ref": "a0", "slot": remap[old]}
        node["children"] = [
            {"arena_ref": "a0", "slot": remap[ref["slot"]]}
            for ref in node["children"] if ref["slot"] in remap
        ]
        new_nodes.append(node)
    tree["nodes"] = new_nodes
    tree["root"] = {"arena_ref": "a0", "slot": remap[root]}
    tree["allocated_node_count"] = len(new_nodes)


def _rescue_return(document: dict[str, Any]) -> tuple[dict[str, Any], dict[str, Any]]:
    nodes, begin_children_rows = begin_slots(document)
    begins = [node for node in nodes if node.get("kind") == "BeginRescue"]
    require(len(begins) == 1 and len(begin_children_rows) == 1, "positive fixture must have one BeginRescue")
    arms = begin_children_rows[0][1:]
    require(arms, "positive fixture must have at least one RescueArm")
    arm = nodes[arms[0]]
    arm_children = slot(arm, "children")
    require(len(arm_children) == 2, "captured RescueArm does not have its exact two-child shape")
    body = nodes[arm_children[1]]
    require(body.get("kind") == "Return", "captured RescueArm body is not Return")
    return body, nodes[arm_children[0]]


def _protected_unless_return(document: dict[str, Any]) -> dict[str, Any]:
    nodes, begin_children_rows = begin_slots(document)
    protected_slot = begin_children_rows[0][0]
    protected = nodes[protected_slot]
    require(protected.get("kind") == "Unless", "method-positive protected body is not the measured Unless")
    protected_children = slot(protected, "children")
    require(len(protected_children) == 3, "protected Unless lacks its measured condition/Return/Nop shape")
    return_node = nodes[protected_children[1]]
    require(return_node.get("kind") == "Return", "protected Unless does not contain its measured Return")
    return return_node


def _protected_unless_slot(document: dict[str, Any]) -> int:
    _nodes, begin_children_rows = begin_slots(document)
    require(len(begin_children_rows) == 1, "positive fixture must have one BeginRescue")
    return begin_children_rows[0][0]


def _multi_path_rescue(document: dict[str, Any]) -> tuple[list[dict[str, Any]], int, int]:
    nodes, begin_children_rows = begin_slots(document)
    require(len(begin_children_rows) == 1, "positive fixture must have one BeginRescue")
    for arm_slot in begin_children_rows[0][1:]:
        arm_children = slot(nodes[arm_slot], "children")
        if len(arm_children) == 2 and len(slot(nodes[arm_children[0]], "children")) >= 2:
            return nodes, arm_slot, arm_children[0]
    raise AssertionError("positive fixture has no measured multi-path RescueTypeList")


def check_source_inventory(wire: Any) -> int:
    helper = wire._begin_rescue_helper()
    cases = 0
    inert = (
        b"x = 1\n# begin\n",
        b'x = "begin"\n',
        b"x = :begin\n",
        b"def begin; 1; end\n",
        b'x = %q(begin)\n',
        b'x = %Q(ordinary begin text)\n',
        b'x = /begin/\n',
    )
    for source in inert:
        inventory = helper.inventory_begin_rescue_source(source)
        require(inventory["begin_spans"] == (), "comment/string/symbol/def/literal control inventoried a false Begin")
        cases += 1
    interpolation = b'x = "#{ begin\n  1\nend }"\n'
    inventory = helper.inventory_begin_rescue_source(interpolation)
    require(len(inventory["begin_spans"]) == 1
            and interpolation[slice(*inventory["begin_spans"][0])] == b"begin",
            "real quoted-string interpolation Begin was omitted from the source inventory")
    cases += 1
    nested_sources = (
        b'x = "#{ /}/; begin\n  1\nend }"\n',
        b'x = "#{ %Q[#{ /[#}]/; 0 }]; begin\n  1\nend }"\n',
        b'x = %Q{#{ %Q{#{ /}/; begin\n  1\nend }}}}\n',
        b'x = /[#{ begin\n  1\nend }]/\n',
    )
    for nested_source in nested_sources:
        inventory = helper.inventory_begin_rescue_source(nested_source)
        require(len(inventory["begin_spans"]) == 1
                and nested_source[slice(*inventory["begin_spans"][0])] == b"begin",
                "nested regex/percent literal hid a real interpolation Begin")
        try:
            helper.validate_begin_rescue_wire(
                [{"kind": "Nop"}], [[]], [(0, len(nested_source))],
                nested_source, inventory=inventory,
            )
        except ValueError as exc:
            require("Begin keyword inside interpolation code is outside the admitted owner route" in str(exc),
                    f"zero-tag interpolation Begin failed for an unexpected reason: {exc}")
        else:
            raise AssertionError("interpolation Begin was accepted with zero family tags")
        cases += 1
    return cases


def check_identity_guards(wire: Any, artifact: dict[str, Any], source: bytes,
                          schema: dict[str, Any], digest: str) -> int:
    refusal_count = 0
    for label, claimed_digest in (
        ("absent loader identity", None),
        ("predecessor loader identity", PREDECESSOR_SHA256),
        ("immediate predecessor loader identity", IMMEDIATE_PREDECESSOR_SHA256),
        ("unknown loader identity", "0" * 64),
    ):
        mutant = copy.deepcopy(artifact)
        expect_refusal(wire, label, mutant, source, schema, claimed_digest, EXPECTED_GUARD)
        refusal_count += 1
    wrong_object = copy.deepcopy(schema)
    wrong_object["enum_domains"]["SyntaxNodeKind"].append("WrongEpochProbe")
    expect_refusal(wire, "changed caller schema under correct raw SHA", copy.deepcopy(artifact),
                   source, wrong_object, digest, EXPECTED_GUARD)
    refusal_count += 1
    wrong_capture = copy.deepcopy(artifact)
    wrong_capture["capture"]["schema_sha256"] = "f" * 64
    expect_refusal(wire, "wrong producer capture identity", wrong_capture, source, schema,
                   digest, EXPECTED_GUARD)
    refusal_count += 1
    return refusal_count


def check_family_falsifiers(wire: Any, artifact: dict[str, Any], source: bytes,
                            schema: dict[str, Any], digest: str) -> int:
    refusal_count = 0

    # Exercise the public artifact validator with a fully generic-valid dense
    # tree. Source-first inventory must still detect the authored Begin when
    # every family tag and all of its former topology have disappeared.
    zero_tag = copy.deepcopy(artifact)
    zero_tag["tree"] = {
        "revision_ref": "r0",
        "arena_ref": "a0",
        "root": {"arena_ref": "a0", "slot": 0},
        "allocated_node_count": 1,
        "nodes": [{
            "ref": {"arena_ref": "a0", "slot": 0},
            "kind": "Nop",
            "span": {"revision_ref": "r0", "start_byte": 0, "end_byte": len(source)},
            "name": None,
            "value": None,
            "call_form": None,
            "name_span": None,
            "path_is_absolute": False,
            "is_struct": False,
            "is_abstract": False,
            "visibility": None,
            "end_span": None,
            "integer_literal": None,
            "header_span": None,
            "children": [],
            "block_parameters": [],
        }],
    }
    expect_refusal(
        wire, "generic-valid zero-family Nop tree under positive Begin source",
        zero_tag, source, schema, digest,
        "source Begin keyword inventory differs from candidate BeginRescue tags",
    )
    refusal_count += 1

    pruned = copy.deepcopy(artifact)
    for node in pruned["tree"]["nodes"]:
        if node.get("kind") in FAMILY_KINDS:
            node["kind"] = "Nop"
    expect_refusal(wire, "all family tags pruned while source still contains Begin",
                   pruned, source, schema, digest)
    refusal_count += 1

    dropped = copy.deepcopy(artifact)
    return_node, _type_list = _rescue_return(dropped)
    return_node["children"] = []
    _reachable_reindex(dropped)
    expect_refusal(wire, "dense-pruned rescue Return value", dropped, source, schema, digest,
                   "Return span extends beyond its exact return keyword")
    refusal_count += 1

    wrong_extent = copy.deepcopy(artifact)
    return_node, _type_list = _rescue_return(wrong_extent)
    return_node["span"]["end_byte"] -= 1
    expect_refusal(wire, "wrong rescue Return extent", wrong_extent, source, schema, digest)
    refusal_count += 1

    payload = copy.deepcopy(artifact)
    return_node, _type_list = _rescue_return(payload)
    return_node["value"] = "forged"
    expect_refusal(wire, "rescue Return neutral-payload mutation", payload, source, schema, digest,
                   "Return body arity or payload")
    refusal_count += 1

    wrong_name = copy.deepcopy(artifact)
    _nodes, begin_children_rows = begin_slots(wrong_name)
    arm_slot = begin_children_rows[0][1]
    arm = wrong_name["tree"]["nodes"][arm_slot]
    arm["name"] = "zz"
    expect_refusal(wire, "rescue binder mutation", wrong_name, source, schema, digest)
    refusal_count += 1

    reordered = copy.deepcopy(artifact)
    nodes, _arm_slot, type_slot = _multi_path_rescue(reordered)
    path_refs = nodes[type_slot]["children"]
    require(len(path_refs) >= 2, "positive fixture lacks the measured two-path rescue list")
    path_refs[0], path_refs[1] = path_refs[1], path_refs[0]
    expect_refusal(wire, "rescue Path ordering mutation", reordered, source, schema, digest,
                   "not in strict source order")
    refusal_count += 1

    bad_header = copy.deepcopy(artifact)
    nodes, begin_children_rows = begin_slots(bad_header)
    arm_slot = begin_children_rows[0][1]
    nodes[arm_slot]["header_span"]["start_byte"] += 1
    expect_refusal(wire, "rescue header source-span mutation", bad_header, source, schema, digest)
    refusal_count += 1

    shifted_source = b"\n" + source
    shifted = copy.deepcopy(artifact)
    shifted["member"]["bytes"] = len(shifted_source)
    shifted["member"]["sha256"] = sha256(shifted_source)
    expect_refusal(wire, "source shifted under an otherwise matching tree", shifted,
                   shifted_source, schema, digest)
    refusal_count += 1

    wrong_owner = copy.deepcopy(artifact)
    nodes, begin_children_rows = begin_slots(wrong_owner)
    begin_slot = next(index for index, node in enumerate(nodes) if node.get("kind") == "BeginRescue")
    parents = {child["slot"]: parent for parent, node in enumerate(nodes) for child in node["children"]}
    parent_slot = parents[begin_slot]
    if nodes[parent_slot].get("kind") == "Assign":
        children = nodes[parent_slot]["children"]
        require(len(children) == 2 and children[1]["slot"] == begin_slot,
                "assignment positive does not place Begin in Assign.value")
        children[0], children[1] = children[1], children[0]
    else:
        nodes[parent_slot]["kind"] = "Nop"
    expect_refusal(
        wire, "wrong Begin owner slot/kind", wrong_owner, source, schema, digest,
        "Begin owner is outside the direct MethodBody or exact assignment corridor",
    )
    refusal_count += 1

    return refusal_count


def check_return_child_corridors(wire: Any, artifact: dict[str, Any], source: bytes,
                                 schema: dict[str, Any], digest: str) -> int:
    """Keep Return values source-exact and require parser-authored horizontal gaps."""
    checks = 0
    return_node, _type_list = _rescue_return(artifact)
    return_children = slot(return_node, "children")
    require(len(return_children) == 1, "producer Return fixture must have one admitted value")
    return_keyword_end = return_node["span"]["start_byte"] + len(b"return")
    return_value_start = artifact["tree"]["nodes"][return_children[0]]["span"]["start_byte"]
    mutant, changed_source = _replace_source_byte(
        artifact, source, return_keyword_end, return_value_start,
    )
    expect_refusal(
        wire, "newline between rescue Return keyword and value", mutant,
        changed_source, schema, digest,
        "Return value is not one exact admitted expression after its keyword",
    )
    checks += 1

    protected_return = _protected_unless_return(artifact)
    protected_children = slot(
        artifact["tree"]["nodes"][_protected_unless_slot(artifact)], "children",
    )
    condition_span = artifact["tree"]["nodes"][protected_children[0]]["span"]
    return_end = protected_return["span"]["end_byte"]
    unless_start = source.find(b"unless", return_end, condition_span["start_byte"])
    require(unless_start >= 0, "protected Unless fixture lacks its exact postfix token")
    for label, start, end in (
        ("Return-to-unless", return_end, unless_start),
        ("unless-to-condition", unless_start + len(b"unless"), condition_span["start_byte"]),
    ):
        mutant, changed_source = _replace_source_byte(artifact, source, start, end)
        expected_refusal = (
            "attached-block source has an unmatched block opener"
            if label == "Return-to-unless"
            else "Begin protected Unless condition lacks its authored postfix keyword"
        )
        expect_refusal(
            wire, f"newline in protected {label} corridor", mutant,
            changed_source, schema, digest,
            expected_refusal,
        )
        checks += 1
    return checks


def check_protected_unless_return_falsifiers(wire: Any, artifact: dict[str, Any], source: bytes,
                                             schema: dict[str, Any], digest: str) -> int:
    refusal_count = 0

    dropped = copy.deepcopy(artifact)
    return_node = _protected_unless_return(dropped)
    require(len(return_node["children"]) == 1, "measured protected Return must retain its value child")
    return_node["children"] = []
    _reachable_reindex(dropped)
    expect_refusal(wire, "dense-pruned protected Unless Return value", dropped, source,
                   schema, digest, "Return span extends beyond its exact return keyword")
    refusal_count += 1

    payload = copy.deepcopy(artifact)
    return_node = _protected_unless_return(payload)
    return_node["value"] = "forged"
    expect_refusal(wire, "protected Unless Return neutral-payload mutation", payload,
                   source, schema, digest, "Return body arity or payload")
    refusal_count += 1

    wrong_start = copy.deepcopy(artifact)
    return_node = _protected_unless_return(wrong_start)
    return_node["span"]["start_byte"] += 1
    expect_refusal(wire, "protected Unless Return source-span mutation", wrong_start,
                   source, schema, digest,
                   "Begin protected Unless is not the measured postfix Unless(Return) shape")
    refusal_count += 1
    return refusal_count


def check_protected_root_profile_falsifiers(wire: Any, artifact: dict[str, Any], source: bytes,
                                            schema: dict[str, Any], digest: str) -> int:
    """Reject generic-valid root kinds that the parser/shape profile excludes."""
    nodes, begin_children_rows = begin_slots(artifact)
    require(len(begin_children_rows) == 1, "positive fixture must have one BeginRescue")
    protected_slot = begin_children_rows[0][0]
    excluded_roots = (
        "Assign", "OpAssign", "If", "While", "Require", "Case",
        "ProcLiteral", "Break", "Next",
    )
    for kind in excluded_roots:
        mutant = copy.deepcopy(artifact)
        mutant["tree"]["nodes"][protected_slot]["kind"] = kind
        expect_refusal(
            wire, f"generic-valid out-of-profile protected root {kind}",
            mutant, source, schema, digest,
            "Begin protected body root is outside the bounded expression profile",
        )
    return len(excluded_roots)


def _replace_source_byte(document: dict[str, Any], source: bytes, start: int, end: int) -> tuple[dict[str, Any], bytes]:
    require(start < end and all(byte in (0x20, 0x09) for byte in source[start:end]),
            "header separator mutation did not select horizontal trivia")
    position = next((index for index in range(start, end) if source[index] in (0x20, 0x09)), None)
    require(position is not None, "header separator corridor has no horizontal byte")
    changed_source = source[:position] + b"\n" + source[position + 1:]
    mutant = copy.deepcopy(document)
    mutant["member"]["bytes"] = len(changed_source)
    mutant["member"]["sha256"] = sha256(changed_source)
    return mutant, changed_source


def check_header_corridors(wire: Any, artifact: dict[str, Any], source: bytes,
                           schema: dict[str, Any], digest: str) -> int:
    nodes, arm_slot, type_slot = _multi_path_rescue(artifact)
    arm = nodes[arm_slot]
    paths = slot(nodes[type_slot], "children")
    require(len(paths) >= 2, "positive fixture lacks the measured two-path rescue list")
    first_path = nodes[paths[0]]["span"]
    second_path = nodes[paths[1]]["span"]
    name_span = arm["name_span"]
    header_span = arm["header_span"]
    rescue_start = header_span["start_byte"]
    rescue_end = rescue_start + len(b"rescue")
    corridor_specs: list[tuple[str, int, int]] = [
        ("rescue-to-binder", rescue_end, name_span["start_byte"]),
        ("binder-to-colon", name_span["end_byte"], first_path["start_byte"]),
        ("colon-to-type", name_span["end_byte"], first_path["start_byte"]),
    ]
    # The binder-to-colon corridor contains its colon; select only the first
    # horizontal byte before the colon, while colon-to-type selects after it.
    colon = source.find(b":", name_span["end_byte"], first_path["start_byte"])
    require(colon >= 0, "captured rescue header lacks its required colon")
    corridor_specs[1] = ("binder-to-colon", name_span["end_byte"], colon)
    corridor_specs[2] = ("colon-to-type", colon + 1, first_path["start_byte"])
    pipe = source.find(b"|", first_path["end_byte"], second_path["start_byte"])
    require(pipe >= 0, "captured rescue type paths lack their required pipe")
    corridor_specs.extend((
        ("path-to-pipe", first_path["end_byte"], pipe),
        ("pipe-to-path", pipe + 1, second_path["start_byte"]),
    ))
    for label, start, end in corridor_specs:
        mutant, changed_source = _replace_source_byte(artifact, source, start, end)
        expect_refusal(wire, f"newline in {label} corridor", mutant, changed_source, schema, digest)
    return len(corridor_specs)


def check() -> None:
    wire = load_module(WIRE_PATH, "_begin_rescue_expression_wire_checker")
    _loader, active_schema, active_digest = active_schema_and_digest(wire)
    historical_schema, historical_digest, historical_raw = historical_schema_and_digest(wire)
    require(type(wire.TUPLE_LITERAL_SUCCESSOR_RAW_SCHEMA_SHA256) is str
            and wire.TUPLE_LITERAL_SUCCESSOR_RAW_SCHEMA_SHA256 == active_digest,
            "wire raw TupleLiteral successor identity is not frozen to the loader-verified current map")
    canonical_digest = sha256(wire.canonical_json(active_schema))
    require(type(wire.TUPLE_LITERAL_SUCCESSOR_CANONICAL_SCHEMA_SHA256) is str
            and wire.TUPLE_LITERAL_SUCCESSOR_CANONICAL_SCHEMA_SHA256 == canonical_digest
            and canonical_digest == ACTIVE_CANONICAL_SCHEMA_SHA256,
            "wire canonical TupleLiteral successor identity is not frozen to the loaded schema content")
    require(wire.BEGIN_RESCUE_LEGACY_RAW_SCHEMA_SHA256 == historical_digest
            and wire.BEGIN_RESCUE_LEGACY_CANONICAL_SCHEMA_SHA256
            == sha256(wire.canonical_json(historical_schema)),
            "wire closed legacy tuple differs from the exact historical c29d map")
    require(wire.BEGIN_RESCUE_SUCCESSOR_RAW_SCHEMA_SHA256
            == wire.EXCLUSIVE_INDEX_RANGE_SUCCESSOR_RAW_SCHEMA_SHA256
            == "a8c5077e75af68fad3f20561711025d40e8b12b1c2e4092fa816ad7c01b02fdb"
            and wire.BEGIN_RESCUE_SUCCESSOR_CANONICAL_SCHEMA_SHA256
            == wire.EXCLUSIVE_INDEX_RANGE_SUCCESSOR_CANONICAL_SCHEMA_SHA256
            == "8970ea20543536788d57e89adc0198b7fe896130b8a4bb19cee98ae134148541",
            "wire changed the preserved Begin/Rescue and RangeLiteral predecessor epoch")
    predecessor = read_regular(PREDECESSOR_PATH, digest=PREDECESSOR_SHA256, label="immutable 77-kind predecessor")
    require(len(predecessor) == 24917, "immutable predecessor byte count changed")
    immediate_predecessor = read_regular(
        IMMEDIATE_PREDECESSOR_PATH,
        digest=IMMEDIATE_PREDECESSOR_SHA256,
        label="immutable immediate 80-kind predecessor",
    )
    require(len(immediate_predecessor) == 26261, "immediate predecessor byte count changed")

    fixtures = load_fixture_rows(wire, historical_schema, historical_digest)
    refusal_count = 0
    for case in ("assignment_positive", "method_positive"):
        artifact, source, _raw = fixtures[case]
        refusal_count += check_identity_guards(wire, artifact, source, historical_schema, historical_digest)
        refusal_count += check_family_falsifiers(wire, artifact, source, historical_schema, historical_digest)
        refusal_count += check_header_corridors(wire, artifact, source, historical_schema, historical_digest)
        refusal_count += check_protected_root_profile_falsifiers(
            wire, artifact, source, historical_schema, historical_digest,
        )
    method_artifact, method_source, _method_raw = fixtures["method_positive"]
    refusal_count += check_protected_unless_return_falsifiers(
        wire, method_artifact, method_source, historical_schema, historical_digest,
    )
    refusal_count += check_return_child_corridors(
        wire, method_artifact, method_source, historical_schema, historical_digest,
    )
    source_inventory_count = check_source_inventory(wire)

    # Current controls prove that adding the source-first inventory does not
    # turn inert spellings into Begin-family admissions.
    for case in ("assignment_control", "method_control"):
        artifact, source, _raw = fixtures[case]
        inventory = wire._begin_rescue_helper().inventory_begin_rescue_source(source)
        require(inventory["begin_spans"] == (), f"{case}: control has a real lexical Begin")
        require(not any(node.get("kind") in FAMILY_KINDS for node in artifact["tree"]["nodes"]),
                f"{case}: control contains a Begin/Rescue tag")

    print(
        "PASS Begin/Rescue active V5 epoch + immutable historical fixture audit "
        f"producer-captures=4 positives=2 controls=2 "
        f"synthetic-wire-refusals={refusal_count} source-inventory-controls={source_inventory_count} "
        f"historical-c29d-bytes={len(historical_raw)} historical-raw-sha256={historical_digest} "
        f"predecessor-bytes={len(predecessor)} predecessor-sha256={PREDECESSOR_SHA256} "
        f"active-map-sha256={active_digest} active-canonical-sha256={canonical_digest}"
    )


if __name__ == "__main__":
    check()
