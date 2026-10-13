#!/usr/bin/env python3
"""Check immutable historical c29d ownership for ordinary infix ``<<``.

The positive row is a held Parser/MemberSerializer source-replay artifact with
a synthetic single-member capture identity. It is not CaptureRunner
provenance, Pin parity, or runtime-semantic evidence.
"""
from __future__ import annotations

import copy
import hashlib
import json
from pathlib import Path
import sys
from typing import Any, Callable


ROOT = Path(__file__).resolve().parents[2]
FIXTURE_DIR = ROOT / "spec/frontend/fixtures/left_shift_source_replay"
EPOCH_DIR = FIXTURE_DIR / "v5-map-epoch-c29d791c"
SOURCE_PATH = EPOCH_DIR / "witness.cr"
ARTIFACT_PATH = EPOCH_DIR / "wire_v5_candidate.json"
CAPTURE_MANIFEST_PATH = EPOCH_DIR / "capture-manifest.json"
LOGICAL_PATH = "spec/frontend/fixtures/left_shift_source_replay/witness.cr"
EXPECTED_SOURCE_BYTES = 129
EXPECTED_SOURCE_SHA256 = "a5849686e70593e3f8570304daeb2acbf06026354df2789079712a715edb0a1e"
EXPECTED_ARTIFACT_BYTES = 7628
EXPECTED_ARTIFACT_SHA256 = "be5c7c72afb6ddceeb6703b3dbfbd936bb1f6144d93ed38276885ab8c14f974b"
EXPECTED_CAPTURE_MANIFEST_SHA256: str | None = "d6674ce424b0ce56a6427f8744c9a8fe87c5affbbd55819e45373cd61b33b601"
HISTORICAL_MAP_SHA256 = "c29d791c5c57033801a3062f800b4f1a1e2f826c4e8ecd11358360851bf2067c"
HISTORICAL_MAP_CANONICAL_SHA256 = "6563afcc75304dd810b90035c4a51eac36a4c45c0992af05ca331f67d734c61a"
HISTORICAL_MAP_PATH = ROOT / "tools/candidate/schema_history/source_closure_candidate_schema_v5.c29d791c5c57033801a3062f800b4f1a1e2f826c4e8ecd11358360851bf2067c.json"
V5_ID = "adamas-v2-candidate-syntax-graph/v5"
EXPECTED_CAPTURE = {'manifest_sha256': 'a1e18c1067e5217510932eb53bc1d7f26a2d8896c497fe6da457694c0870fb58',
 'closure_sha256': 'c90a3cef7cfee4aceb9e2f4aedb074f80a4d04e2332dd5513027d657355dbcb7',
 'head': 'bd159c3d6086961080a052f24892fa4f36cec082',
 'pin': {'version': '1.21.1',
         'commit': '73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef',
         'tree': '730a7bb495489de56f9d9681e2f6fbcf86d64794'},
 'schema_sha256': 'c29d791c5c57033801a3062f800b4f1a1e2f826c4e8ecd11358360851bf2067c',
 'candidate_schema_id': 'adamas-v2-candidate-syntax-graph/v5',
 'candidate_schema_version': 5}
EXPECTED_MEMBER = {'order': 0,
 'path': 'spec/frontend/fixtures/left_shift_source_replay/witness.cr',
 'bytes': 129,
 'sha256': 'a5849686e70593e3f8570304daeb2acbf06026354df2789079712a715edb0a1e'}

if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from tools.candidate.source_closure_candidate_tree import left_shift_wire_validation as shift_wire  # noqa: E402
from tools.candidate.source_closure_candidate_tree import wire  # noqa: E402


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def sha256(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def validate_capture_manifest() -> None:
    require(type(EXPECTED_CAPTURE_MANIFEST_SHA256) is str and
            len(EXPECTED_CAPTURE_MANIFEST_SHA256) == 64 and
            all(character in "0123456789abcdef" for character in EXPECTED_CAPTURE_MANIFEST_SHA256),
            "immutable historical c29d capture manifest digest is not finalized")
    require(not CAPTURE_MANIFEST_PATH.is_symlink() and CAPTURE_MANIFEST_PATH.is_file(),
            "capture manifest is absent, aliased, or not a regular file")
    require(CAPTURE_MANIFEST_PATH.resolve(strict=True) == CAPTURE_MANIFEST_PATH,
            "capture manifest path is not canonical")
    manifest_raw = CAPTURE_MANIFEST_PATH.read_bytes()
    require(len(manifest_raw) <= 64 * 1024 and sha256(manifest_raw) == EXPECTED_CAPTURE_MANIFEST_SHA256,
            "immutable historical c29d capture manifest changed")
    manifest = wire.parse_json(manifest_raw, cap=64 * 1024, label="left-shift capture manifest")
    require(type(manifest) is dict and set(manifest) == {
        "schema", "capture_batch", "source", "artifact", "capture", "producer", "input_snapshot", "claim_scope",
    } and manifest.get("schema") == "adamas-v2-left-shift-current-map-capture/v1",
        "capture manifest has an unsupported closed shape")
    batch = manifest["capture_batch"]
    require(type(batch) is dict and batch == json.loads('{"artifact_count":12,"binding_bytes":136676839,"binding_count":5405,"candidate_schema":{"id":"adamas-v2-candidate-syntax-graph/v5","map":"tools/candidate/source_closure_candidate_schema_v5.json","map_canonical_sha256":"6563afcc75304dd810b90035c4a51eac36a4c45c0992af05ca331f67d734c61a","map_raw_sha256":"c29d791c5c57033801a3062f800b4f1a1e2f826c4e8ecd11358360851bf2067c","version":5},"capture_adapter_sha256":"c3c57de36f18452dc12bd4ce6dd9fb86a5daefa742a95a2150f027b1fe1b04ac","capture_driver_sha256":"971207a9e0e2bb475cbeaf405d71e4e8bd2542a1e1eb3308adc39e974d90d915","capture_finalizer_sha256":null,"capture_result_ref":"/private/tmp/adamas-v2-postsplit-v5-epoch-refresh-prep-20261012-03/execution-01/capture-result.json","capture_result_sha256":"78ae0272763b8ba70254b61bc714d7f162a9def5213523c8f7422b702670e90f","capture_result_status":"captured_only_no_mapping_claim","child_count":12,"fresh_pin_child_count":0,"head":"bd159c3d6086961080a052f24892fa4f36cec082","history_map":{"path":"tools/candidate/schema_history/source_closure_candidate_schema_v5.241b0f3b054c60126dd5746a1fc437908b1470589bd259b41f466e1e624a711f.json","sha256":"241b0f3b054c60126dd5746a1fc437908b1470589bd259b41f466e1e624a711f"},"identity_scope":"Twelve fresh public Parser/MemberSerializer outputs under the exact frozen successor raw map. The supplied head is recorded as an identity coordinate for the frozen working-tree bytes; no CaptureRunner/VerifiedView certification, fresh Pin production, Pin equality, or semantic parity is claimed.","input_snapshot_sha256":"e718ce084a105b09a5a0e8006b7004f346e6cbecbc97f3841c3f7ce52ef43d59","input_snapshot_unchanged":true,"map_source_count":62,"pin":{"checker":"tools/oracle/check_source_closure_full_ast_pin.py","checker_sha256":"3890bd62c482e7da91d385ff145d8f4fabf85a52a01a31f0eba70ce4a61c700e","commit":"73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef","schema_map":"tools/oracle/pin_full_ast_projection/schema-v1.json","schema_sha256":"feae9121410ddd2a414db15d1c5006f8868ee27ead9e2389fc9a2b6cb746e00d","tree":"730a7bb495489de56f9d9681e2f6fbcf86d64794","version":"1.21.1"},"pin_policy":"Prior immutable Pin artifacts are only byte-verified inputs; any future epoch copy must retain exact bytes and cite its prior path/hash.","prepared_binding_bytes":136676839,"prepared_binding_count":5405,"prepared_snapshot_sha256":"e718ce084a105b09a5a0e8006b7004f346e6cbecbc97f3841c3f7ce52ef43d59","prepared_state_sha256":"358bde32eabdea78c15983faabd7471016ade23419b879795592ba8e21950026","prepared_state_status":"prepared_not_captured","source_freeze_manifest_ref":"/private/tmp/adamas-v2-postsplit-v5-epoch-refresh-prep-20261012-03/root-source-freeze.json","source_freeze_manifest_sha256":"abeb1af5f53333d47e8ec4fb966df0587b646cb682fb1a0bc3bf8d1f002ed6c5","source_manifest_member_count":12,"source_manifest_ref":"/private/tmp/adamas-v2-postsplit-v5-epoch-refresh-prep-20261012-03/source-manifest.json","source_manifest_sha256":"6ae0fadff48b64029885ea303e51494b48b18c571cf4b4d58d64b7922eeefaa6","supervisor_sha256":"8dfecbe7f8792825d12c3f24366cef00f52d49919fa1486dd9b56e6b6f8865c2"}'),
            "capture batch differs from the exact frozen 12-output provenance")
    expected_source = {
        "path": LOGICAL_PATH,
        "fixture_path": str(SOURCE_PATH.relative_to(ROOT)),
        "bytes": EXPECTED_SOURCE_BYTES,
        "sha256": EXPECTED_SOURCE_SHA256,
    }
    require(manifest.get("source") == expected_source,
            "capture manifest source identity differs from the frozen witness")
    expected_artifact = {
        "path": str(ARTIFACT_PATH.relative_to(ROOT)),
        "bytes": EXPECTED_ARTIFACT_BYTES,
        "sha256": EXPECTED_ARTIFACT_SHA256,
    }
    require(manifest.get("artifact") == expected_artifact,
            "capture manifest artifact identity differs from the frozen candidate")
    require(manifest.get("capture") == EXPECTED_CAPTURE,
            "capture manifest source-state, Pin, V5 map, or closure identity changed")
    producer = manifest.get("producer")
    require(type(producer) is dict and set(producer) == {
        "adapter_origin", "adapter_sha256", "driver_sha256", "private_step_receipt_sha256",
        "supervisor_sha256", "status", "exit_code", "timed_out", "streams_complete",
        "process_group_absent_after_cleanup", "stdout", "stderr", "capture_id",
        "capture_result_sha256", "tree_sha256", "prior_tree_sha256", "producer_receipt_sha256",
    }, "capture producer receipt has an unsupported shape")
    require(producer.get("adapter_origin") ==
            "Private adapter called the public AdamasV2::Parser and CandidateSourceClosureTree::MemberSerializer." and
            producer.get("adapter_sha256") == "c3c57de36f18452dc12bd4ce6dd9fb86a5daefa742a95a2150f027b1fe1b04ac" and
            producer.get("driver_sha256") == "971207a9e0e2bb475cbeaf405d71e4e8bd2542a1e1eb3308adc39e974d90d915" and
            producer.get("private_step_receipt_sha256") == "325d6450207528a386c9e7bc54655a0bdc79626f9f8ad78aa31c3a51b4d87e77" and
            producer.get("supervisor_sha256") == "8dfecbe7f8792825d12c3f24366cef00f52d49919fa1486dd9b56e6b6f8865c2" and
            producer.get("status") == "PASS" and producer.get("exit_code") == 0 and
            producer.get("timed_out") is False and producer.get("streams_complete") is True and
            producer.get("process_group_absent_after_cleanup") is True and
            producer.get("capture_id") == "left_shift_witness" and
            producer.get("capture_result_sha256") == "78ae0272763b8ba70254b61bc714d7f162a9def5213523c8f7422b702670e90f" and
            producer.get("tree_sha256") == "6b696c3e12e1afa41082fec3a92e0c2ae86e85e592f79370f55e6f131d432922" and
            producer.get("prior_tree_sha256") == producer.get("tree_sha256") and
            producer.get("producer_receipt_sha256") == "7ba4a0a910159d4e0079add243108ac295f197ac3d9da1a3bccc37131ba832c3",
            "bounded Parser/MemberSerializer producer receipt changed")
    require(producer.get("stdout") == {
        "bytes": 1109,
        "sha256": "7ba4a0a910159d4e0079add243108ac295f197ac3d9da1a3bccc37131ba832c3",
    } and producer.get("stderr") == {
        "bytes": 0,
        "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
    }, "bounded producer stream receipts changed")
    require(manifest.get("input_snapshot") == {
        "sha256": "e718ce084a105b09a5a0e8006b7004f346e6cbecbc97f3841c3f7ce52ef43d59",
        "unchanged": True,
    }, "producer input snapshot is not the audited unchanged source snapshot")
    require(manifest.get("claim_scope") == (
        "One current-source Parser plus MemberSerializer V5 source replay; synthetic fixture identity only. "
        "No CaptureRunner/VerifiedView provenance, Pin AST production or comparison, runtime-semantic claim, "
        "or bootstrap claim."
    ), "capture manifest claim scope changed")


def load_fixture() -> tuple[dict[str, Any], bytes, dict[str, Any], dict[str, Any]]:
    validate_capture_manifest()
    source = SOURCE_PATH.read_bytes()
    require(len(source) == EXPECTED_SOURCE_BYTES, "source fixture byte count changed")
    require(sha256(source) == EXPECTED_SOURCE_SHA256, "source fixture bytes changed")
    artifact_raw = ARTIFACT_PATH.read_bytes()
    require(sha256(artifact_raw) == EXPECTED_ARTIFACT_SHA256, "held Parser/MemberSerializer artifact changed")
    artifact = wire.parse_json(artifact_raw, cap=wire.MAX_ARTIFACT_BYTES_EACH, label="left-shift candidate fixture")
    require(type(artifact) is dict, "held candidate artifact is not an object")
    require(artifact.get("capture") == EXPECTED_CAPTURE, "held artifact capture identity changed")
    require(artifact.get("member") == EXPECTED_MEMBER, "held artifact source-member identity changed")

    require(not HISTORICAL_MAP_PATH.is_symlink() and HISTORICAL_MAP_PATH.is_file() and
            HISTORICAL_MAP_PATH.resolve(strict=True) == HISTORICAL_MAP_PATH,
            "immutable historical c29d map is absent, aliased, or not a regular file")
    map_raw = HISTORICAL_MAP_PATH.read_bytes()
    require(len(map_raw) == 26448 and sha256(map_raw) == HISTORICAL_MAP_SHA256,
            "immutable historical c29d map bytes changed")
    schema = wire.parse_json(map_raw, cap=64 * 1024, label="immutable historical c29d V5 map")
    require(type(schema) is dict and schema.get("schema_id") == V5_ID and schema.get("version") == 5,
            "immutable historical map has an unsupported V5 identity")
    domains = schema.get("enum_domains")
    kinds = domains.get("SyntaxNodeKind") if type(domains) is dict else None
    require(type(kinds) is list and len(kinds) == 80 and len(set(kinds)) == 80 and
            kinds[77:80] == ["BeginRescue", "RescueArm", "RescueTypeList"] and
            "RangeLiteral" not in kinds,
            "immutable historical c29d map is not the closed 80-kind predecessor")
    require(sha256(wire.canonical_json(schema)) == HISTORICAL_MAP_CANONICAL_SHA256,
            "immutable historical c29d map canonical digest changed")
    require(sha256(wire.canonical_json(artifact["tree"])) ==
            "6b696c3e12e1afa41082fec3a92e0c2ae86e85e592f79370f55e6f131d432922",
            "fresh captured tree differs from its supervised receipt")
    return artifact, source, schema, artifact_raw


def validate(raw: bytes, source: bytes, schema: dict[str, Any]) -> dict[str, Any]:
    return wire.validate_artifact_bytes(
        raw,
        expected_sha256=sha256(raw),
        expected_member=EXPECTED_MEMBER,
        capture=EXPECTED_CAPTURE,
        schema=schema,
        source_bytes=source,
        candidate_schema_id=V5_ID,
    )


def shift_slot(document: dict[str, Any]) -> int:
    nodes = document["tree"]["nodes"]
    matches = [
        index for index, node in enumerate(nodes)
        if node.get("kind") == "Call" and node.get("call_form") == "Operator" and node.get("name") == "<<"
    ]
    require(len(matches) == 1, "positive artifact must contain exactly one Call/Operator << node")
    return matches[0]


def reject_family(label: str, document: dict[str, Any], source: bytes, schema: dict[str, Any]) -> None:
    raw = wire.canonical_json(document)
    try:
        validate(raw, source, schema)
    except wire.CandidateWireError as error:
        require(str(error).startswith("left-shift transport is invalid:"),
                f"{label} was rejected before the left-shift source guard: {error}")
        return
    raise AssertionError(f"{label} was accepted by immutable historical c29d V5 wire")


def reject_envelope(label: str, document: dict[str, Any], source: bytes, schema: dict[str, Any]) -> None:
    raw = wire.canonical_json(document)
    try:
        validate(raw, source, schema)
    except wire.CandidateWireError:
        return
    raise AssertionError(f"{label} escaped the caller-bound V5 envelope")


def child_slot(reference: Any, arena: str, count: int, label: str) -> int:
    require(type(reference) is dict and set(reference) == {"arena_ref", "slot"}, f"{label} ref is malformed")
    require(reference.get("arena_ref") == arena, f"{label} ref changed arenas")
    slot = reference.get("slot")
    require(type(slot) is int and 0 <= slot < count, f"{label} ref is out of range")
    return slot


def prune_shift_subtree(document: dict[str, Any]) -> dict[str, Any]:
    """Remove the shift Call while preserving dense generic tree topology."""
    mutated = copy.deepcopy(document)
    tree = mutated["tree"]
    nodes = tree["nodes"]
    arena = tree["arena_ref"]
    count = len(nodes)
    removed = shift_slot(mutated)
    old_children = [
        [child_slot(ref, arena, count, f"node {index} child") for ref in node["children"]]
        for index, node in enumerate(nodes)
    ]
    shift_children = old_children[removed]
    require(len(shift_children) == 2, "positive shift Call no longer has exactly two operands")
    old_root = child_slot(tree["root"], arena, count, "tree root")
    require(old_root == count - 1, "source artifact root is not the final allocation")

    def replace_shift(slot: int) -> int:
        seen: set[int] = set()
        while slot == removed:
            require(slot not in seen, "shift removal encountered a cycle")
            seen.add(slot)
            slot = shift_children[0]
        return slot

    rewritten: dict[int, list[int]] = {
        index: [replace_shift(child) for child in children]
        for index, children in enumerate(old_children)
        if index != removed
    }
    root = replace_shift(old_root)
    pending = [root]
    reachable: set[int] = set()
    parents: dict[int, int] = {}
    while pending:
        parent = pending.pop()
        require(parent not in reachable, "pruned graph contains a cycle or repeated path")
        reachable.add(parent)
        for child in rewritten[parent]:
            parents[child] = parents.get(child, 0) + 1
            require(parents[child] == 1, "pruned graph has a multiply-parented child")
            pending.append(child)
    require(len(reachable) == count - 2, "pruning did not remove the operator and its now-unowned RHS")
    require(all(parents.get(slot, 0) == 1 for slot in reachable if slot != root), "pruned graph has an orphan")
    require(parents.get(root, 0) == 0, "pruned graph root has an incoming edge")

    ordered = [slot for slot in range(count) if slot in reachable and slot != root]
    ordered.append(root)
    new_index = {old: new for new, old in enumerate(ordered)}
    new_nodes: list[dict[str, Any]] = []
    for old in ordered:
        row = copy.deepcopy(nodes[old])
        row["ref"]["slot"] = new_index[old]
        row["children"] = [
            {"arena_ref": arena, "slot": new_index[child]}
            for child in rewritten[old]
        ]
        new_nodes.append(row)
    tree["nodes"] = new_nodes
    tree["allocated_node_count"] = len(new_nodes)
    tree["root"] = {"arena_ref": arena, "slot": new_index[root]}
    require(tree["root"]["slot"] == len(new_nodes) - 1, "pruned root is not the last allocation")
    assert_generic_topology(tree)
    return mutated


def assert_generic_topology(tree: dict[str, Any]) -> None:
    """Check the generic dense/reachable/single-parent/root-last laws directly."""
    nodes = tree["nodes"]
    count = len(nodes)
    arena = tree["arena_ref"]
    root = child_slot(tree["root"], arena, count, "pruned root")
    require(root == count - 1 and tree["allocated_node_count"] == count,
            "pruned artifact is not dense with a root-last allocation")
    parents = [0] * count
    spans: list[tuple[int, int]] = []
    children: list[list[int]] = []
    for index, node in enumerate(nodes):
        require(node["ref"] == {"arena_ref": arena, "slot": index}, "pruned refs are not dense")
        span = node["span"]
        require(span.get("revision_ref") == tree["revision_ref"], "pruned span revision changed")
        spans.append((span["start_byte"], span["end_byte"]))
        slots = [child_slot(ref, arena, count, f"node {index} child") for ref in node["children"]]
        require(all(slot < index for slot in slots), "pruned child does not precede its parent")
        children.append(slots)
        for slot in slots:
            parents[slot] += 1
            require(parents[slot] == 1, "pruned graph violates one-parent topology")
            require(spans[slot][0] >= span["start_byte"] and spans[slot][1] <= span["end_byte"],
                    "pruned child span escapes its parent")
    require(parents[root] == 0 and all(parents[index] == 1 for index in range(count) if index != root),
            "pruned graph has missing or extra parent edges")
    reachable: set[int] = set()
    pending = [root]
    while pending:
        current = pending.pop()
        require(current not in reachable, "pruned graph contains a cycle or repeated route")
        reachable.add(current)
        pending.extend(children[current])
    require(len(reachable) == count, "pruned graph has unreachable allocations")


def scanner_controls() -> int:
    cases = (
        ("comment marker", b"# <<\n", 0),
        ("string marker", b'text = "<<"\n', 0),
        ("escaped Char marker", rb"char = '\0'", 0),
        ("escaped apostrophe Char", rb"char = '\''", 0),
        ("marker-only source contexts", b'# <<\ntext = "<<"\nchar = \'\\0\'\n', 0),
        ("active interpolation", b'text = "#{left << right}"\n', 1),
        ("floor division before shift", b"quotient = left // middle << right\n", 1),
        ("ordinary shift before unary RHS", b"left << -2\n", 1),
    )
    checked = 0
    for label, source, expected_count in cases:
        tokens = shift_wire.scan_left_shift_tokens(source)
        require(len(tokens) == expected_count, f"scanner control {label} found {len(tokens)} tokens")
        if expected_count:
            require(all(source[token.start:token.end] == b"<<" for token in tokens),
                    f"scanner control {label} did not retain exact token bytes")
        checked += 1

    # A marker inside inert comment/string/Char text must not fabricate a
    # candidate owner. This exercises the exact helper entry used by wire.py.
    shift_wire.validate_left_shift_wire([], [], [], b'# <<\ntext = "<<"\nchar = \'\\0\'\n')
    checked += 1
    for label, source in (
        ("compound assignment", b"left <<= right"),
        ("triple less-than", b"left <<< right"),
        ("heredoc introducer", b"left <<-HELP\nbody\nHELP\n"),
        ("selector operator", b"left.<< right"),
        ("operator definition", b"def <<(right)\nend"),
    ):
        try:
            shift_wire.scan_left_shift_tokens(source)
        except shift_wire.LeftShiftWireError:
            checked += 1
        else:
            raise AssertionError(f"scanner guard {label} was admitted")
    return checked


def main() -> int:
    document, source, schema, artifact_raw = load_fixture()
    baseline = validate(artifact_raw, source, schema)
    require(baseline["parse"] == {"status": "Complete", "issue": None}, "baseline parser result is not Complete")
    require(baseline["projection"] == {"status": "Complete", "issue": None}, "baseline projection is not Complete")
    require(baseline["tree"]["allocated_node_count"] == 16, "baseline node count changed")
    shift = shift_slot(baseline)
    shift_row = baseline["tree"]["nodes"][shift]
    require(shift_row["name_span"]["start_byte"] == 105 and shift_row["name_span"]["end_byte"] == 107,
            "baseline left-shift name span is not the exact witness token")

    def changed(mutator: Callable[[dict[str, Any], int], None]) -> dict[str, Any]:
        result = copy.deepcopy(baseline)
        mutator(result, shift)
        return result

    reject_family("erased name and name span", changed(lambda doc, slot: (
        doc["tree"]["nodes"][slot].update({"name": None, "name_span": None})
    )), source, schema)
    reject_family("erased node name", changed(lambda doc, slot: doc["tree"]["nodes"][slot].update({"name": None})), source, schema)
    reject_family("wrong Call form", changed(lambda doc, slot: doc["tree"]["nodes"][slot].update({"call_form": "Receiver"})), source, schema)
    reject_family("wrong node kind", changed(lambda doc, slot: doc["tree"]["nodes"][slot].update({"kind": "Var", "call_form": None})), source, schema)
    reject_family("wrong source spelling claim", changed(lambda doc, slot: doc["tree"]["nodes"][slot].update({"name": "+"})), source, schema)
    reject_family("shifted name span", changed(lambda doc, slot: doc["tree"]["nodes"][slot]["name_span"].update({
        "start_byte": doc["tree"]["nodes"][slot]["name_span"]["start_byte"] + 1,
        "end_byte": doc["tree"]["nodes"][slot]["name_span"]["end_byte"] + 1,
    })), source, schema)
    reject_family("unrelated Call payload", changed(lambda doc, slot: doc["tree"]["nodes"][slot].update({"value": "payload"})), source, schema)
    reject_family("reversed operands", changed(lambda doc, slot: doc["tree"]["nodes"][slot]["children"].reverse()), source, schema)

    def erase_arity(doc: dict[str, Any], slot: int) -> None:
        nodes = doc["tree"]["nodes"]
        call = nodes[slot]
        former_children = call["children"]
        parent = next(index for index, node in enumerate(nodes) if any(ref["slot"] == slot for ref in node["children"]))
        parent_children: list[dict[str, Any]] = []
        for ref in nodes[parent]["children"]:
            if ref["slot"] == slot:
                parent_children.extend(copy.deepcopy(former_children))
                parent_children.append(ref)
            else:
                parent_children.append(ref)
        nodes[parent]["children"] = parent_children
        call["children"] = []

    reject_family("zero-arity Call with generic topology preserved", changed(erase_arity), source, schema)
    reject_family("entire shift subtree pruned with generic topology preserved", prune_shift_subtree(baseline), source, schema)

    changed_capture = copy.deepcopy(baseline)
    changed_capture["capture"]["head"] = "0" * 40
    reject_envelope("caller-bound capture mutation", changed_capture, source, schema)

    scanner_count = scanner_controls()
    print(
        "PASS left-shift V5 source ownership: baseline=1 prune-refused=1 mutations=10 envelope=1 scanner-controls="
        f"{scanner_count} historical-c29d-schema={HISTORICAL_MAP_SHA256} artifact={EXPECTED_ARTIFACT_SHA256}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
