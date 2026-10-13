#!/usr/bin/env python3
"""Check immutable historical c29d attached-block named calls and refusals.

The five source-bound Parser/MemberSerializer captures and byte-preserved Pin
artifacts belong to the closed c29d V5 epoch. This checker reads that explicit
historical map; it does not promote it to the active source-binding loader.
Both wire decoders validate the artifacts, but this checker does not claim
full-root Pin equality or CaptureRunner/VerifiedView certification. The
mutation controls below are separate forged-wire tests.
"""
from __future__ import annotations

import copy
import hashlib
import json
from pathlib import Path
import re
import sys
from typing import Any, Callable

ROOT = Path(__file__).resolve().parents[2]
if not ((ROOT / "shard.yml").is_file() and
        (ROOT / "tools/candidate/source_closure_candidate_schema_v5.py").is_file()):
    raise RuntimeError("checker must be copied to spec/frontend in the repository")
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

V5_ID = "adamas-v2-candidate-syntax-graph/v5"
PIN_IDENTITY = {
    "version": "1.21.1",
    "commit": "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef",
    "tree": "730a7bb495489de56f9d9681e2f6fbcf86d64794",
}
PIN_SCHEMA_SHA256 = "feae9121410ddd2a414db15d1c5006f8868ee27ead9e2389fc9a2b6cb746e00d"
PIN_CHECKER_SHA256 = "3890bd62c482e7da91d385ff145d8f4fabf85a52a01a31f0eba70ce4a61c700e"
HISTORICAL_MAP_SHA256 = "c29d791c5c57033801a3062f800b4f1a1e2f826c4e8ecd11358360851bf2067c"
HISTORICAL_MAP_CANONICAL_SHA256 = "6563afcc75304dd810b90035c4a51eac36a4c45c0992af05ca331f67d734c61a"
HISTORICAL_MAP_REL = "tools/candidate/schema_history/source_closure_candidate_schema_v5.c29d791c5c57033801a3062f800b4f1a1e2f826c4e8ecd11358360851bf2067c.json"
CAPTURE_HEAD = "bd159c3d6086961080a052f24892fa4f36cec082"
SOURCE_MANIFEST_SHA256 = "6ae0fadff48b64029885ea303e51494b48b18c571cf4b4d58d64b7922eeefaa6"
CAPTURE_RESULT_SHA256 = "78ae0272763b8ba70254b61bc714d7f162a9def5213523c8f7422b702670e90f"
CAPTURE_RESULT_REF = "/private/tmp/adamas-v2-postsplit-v5-epoch-refresh-prep-20261012-03/execution-01/capture-result.json"
CAPTURE_PREPARED_SHA256 = "358bde32eabdea78c15983faabd7471016ade23419b879795592ba8e21950026"
CAPTURE_DRIVER_SHA256 = "971207a9e0e2bb475cbeaf405d71e4e8bd2542a1e1eb3308adc39e974d90d915"
CAPTURE_ADAPTER_SHA256 = "c3c57de36f18452dc12bd4ce6dd9fb86a5daefa742a95a2150f027b1fe1b04ac"
CAPTURE_FINALIZER_SHA256 = None
CAPTURE_PRIOR_MANIFEST_SHA256 = "2c9e819062a9e4921d89653fd8d0f49f374fa8fd6e9a17d0a24d13ddfbe487e5"
MANIFEST_PATH = ROOT / "spec/frontend/fixtures/named_call_arguments_attached_block/current-map-v5-epoch-c29d791c/capture-manifest.json"
EXPECTED_MANIFEST_SHA256: str | None = "97cd0c65e0c81bc762ca0200890485c68b112f86921476cb6a6125c763b88a2e"  # Bound to the fresh c29d791c epoch manifest.
PIN_CHECKER_PATH = ROOT / "tools/oracle/check_source_closure_full_ast_pin.py"
PIN_SCHEMA_PATH = ROOT / "tools/oracle/pin_full_ast_projection/schema-v1.json"
MAX_LOCAL_JSON_BYTES = 16 * 1024 * 1024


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



def _reject_duplicate_pairs(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key {key!r}")
        result[key] = value
    return result


def _reject_number(value: str) -> Any:
    raise ValueError(f"non-integer JSON number {value!r}")


def strict_json(raw: bytes, label: str) -> Any:
    require(type(raw) is bytes and len(raw) <= MAX_LOCAL_JSON_BYTES,
            f"{label}: outside the local JSON byte bound")
    return json.loads(raw.decode("utf-8", "strict"),
                      object_pairs_hook=_reject_duplicate_pairs,
                      parse_float=_reject_number,
                      parse_constant=_reject_number)


def read_regular(relative: str, *, expected_sha256: str, expected_bytes: int | None = None) -> bytes:
    require(type(relative) is str and relative and "\\" not in relative,
            "repository-relative artifact path is malformed")
    rel = Path(relative)
    require(not rel.is_absolute() and ".." not in rel.parts and "." not in rel.parts,
            f"repository-relative artifact path escapes its root: {relative}")
    path = ROOT.joinpath(*rel.parts)
    try:
        resolved = path.resolve(strict=True)
        resolved.relative_to(ROOT)
    except (OSError, ValueError) as error:
        raise AssertionError(f"artifact path is absent or escapes the repository: {relative}") from error
    require(resolved == path and not path.is_symlink() and path.is_file(),
            f"artifact path is aliased or not a regular file: {relative}")
    raw = path.read_bytes()
    require(sha256(raw) == expected_sha256, f"artifact digest changed: {relative}")
    if expected_bytes is not None:
        require(len(raw) == expected_bytes, f"artifact byte count changed: {relative}")
    return raw


def load_bindings() -> dict[str, Any]:
    require(type(EXPECTED_MANIFEST_SHA256) is str and
            re.fullmatch(r"[0-9a-f]{64}", EXPECTED_MANIFEST_SHA256) is not None,
            "historical c29d capture manifest digest is not finalized")
    manifest_raw = read_regular(
        MANIFEST_PATH.relative_to(ROOT).as_posix(),
        expected_sha256=EXPECTED_MANIFEST_SHA256,
        expected_bytes=None,
    )
    manifest = strict_json(manifest_raw, "attached-block capture manifest")
    require(type(manifest) is dict and set(manifest) == {"schema", "capture_batch", "fixtures"} and
            manifest.get("schema") == "adamas-v2-named-call-attached-block-captures/v1",
            "attached-block manifest has an unsupported closed shape")
    batch = manifest["capture_batch"]
    require(type(batch) is dict and batch == json.loads('{"artifact_count":12,"binding_bytes":136676839,"binding_count":5405,"candidate_schema":{"id":"adamas-v2-candidate-syntax-graph/v5","map":"tools/candidate/source_closure_candidate_schema_v5.json","map_canonical_sha256":"6563afcc75304dd810b90035c4a51eac36a4c45c0992af05ca331f67d734c61a","map_raw_sha256":"c29d791c5c57033801a3062f800b4f1a1e2f826c4e8ecd11358360851bf2067c","version":5},"capture_adapter_sha256":"c3c57de36f18452dc12bd4ce6dd9fb86a5daefa742a95a2150f027b1fe1b04ac","capture_driver_sha256":"971207a9e0e2bb475cbeaf405d71e4e8bd2542a1e1eb3308adc39e974d90d915","capture_finalizer_sha256":null,"capture_result_ref":"/private/tmp/adamas-v2-postsplit-v5-epoch-refresh-prep-20261012-03/execution-01/capture-result.json","capture_result_sha256":"78ae0272763b8ba70254b61bc714d7f162a9def5213523c8f7422b702670e90f","capture_result_status":"captured_only_no_mapping_claim","child_count":12,"fresh_pin_child_count":0,"head":"bd159c3d6086961080a052f24892fa4f36cec082","history_map":{"path":"tools/candidate/schema_history/source_closure_candidate_schema_v5.241b0f3b054c60126dd5746a1fc437908b1470589bd259b41f466e1e624a711f.json","sha256":"241b0f3b054c60126dd5746a1fc437908b1470589bd259b41f466e1e624a711f"},"identity_scope":"Twelve fresh public Parser/MemberSerializer outputs under the exact frozen successor raw map. The supplied head is recorded as an identity coordinate for the frozen working-tree bytes; no CaptureRunner/VerifiedView certification, fresh Pin production, Pin equality, or semantic parity is claimed.","input_snapshot_sha256":"e718ce084a105b09a5a0e8006b7004f346e6cbecbc97f3841c3f7ce52ef43d59","input_snapshot_unchanged":true,"map_source_count":62,"pin":{"checker":"tools/oracle/check_source_closure_full_ast_pin.py","checker_sha256":"3890bd62c482e7da91d385ff145d8f4fabf85a52a01a31f0eba70ce4a61c700e","commit":"73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef","schema_map":"tools/oracle/pin_full_ast_projection/schema-v1.json","schema_sha256":"feae9121410ddd2a414db15d1c5006f8868ee27ead9e2389fc9a2b6cb746e00d","tree":"730a7bb495489de56f9d9681e2f6fbcf86d64794","version":"1.21.1"},"pin_policy":"Prior immutable Pin artifacts are only byte-verified inputs; any future epoch copy must retain exact bytes and cite its prior path/hash.","pin_preservation":{"fresh_pin_capture_count":0,"preserved_pin_count":5,"prior_epoch":"spec/frontend/fixtures/named_call_arguments_attached_block/current-map-v5-epoch-241b0f3b","prior_manifest_path":"spec/frontend/fixtures/named_call_arguments_attached_block/current-map-v5-epoch-241b0f3b/capture-manifest.json","prior_manifest_sha256":"2c9e819062a9e4921d89653fd8d0f49f374fa8fd6e9a17d0a24d13ddfbe487e5"},"prepared_binding_bytes":136676839,"prepared_binding_count":5405,"prepared_snapshot_sha256":"e718ce084a105b09a5a0e8006b7004f346e6cbecbc97f3841c3f7ce52ef43d59","prepared_state_sha256":"358bde32eabdea78c15983faabd7471016ade23419b879795592ba8e21950026","prepared_state_status":"prepared_not_captured","source_freeze_manifest_ref":"/private/tmp/adamas-v2-postsplit-v5-epoch-refresh-prep-20261012-03/root-source-freeze.json","source_freeze_manifest_sha256":"abeb1af5f53333d47e8ec4fb966df0587b646cb682fb1a0bc3bf8d1f002ed6c5","source_manifest_member_count":12,"source_manifest_ref":"/private/tmp/adamas-v2-postsplit-v5-epoch-refresh-prep-20261012-03/source-manifest.json","source_manifest_sha256":"6ae0fadff48b64029885ea303e51494b48b18c571cf4b4d58d64b7922eeefaa6","supervisor_sha256":"8dfecbe7f8792825d12c3f24366cef00f52d49919fa1486dd9b56e6b6f8865c2"}'),
            "capture batch differs from the exact frozen 12-output and Pin-preservation provenance")
    fixtures = manifest["fixtures"]
    expected_stems = (
        "direct-and-assigned-file-receivers",
        "receiver-variants",
        "module-multiple-callbacks",
        "protected-implicit-callback",
        "12-combined-profiles",
    )
    require(type(fixtures) is list and all(type(item) is dict for item in fixtures) and
            tuple(item.get("stem") for item in fixtures) == expected_stems,
            "captured fixture roster/order changed")
    for fixture in fixtures:
        require(type(fixture) is dict and set(fixture) == {"stem", "source", "candidate", "pin", "capture_receipt"},
                "captured fixture manifest row has unexpected fields")
        for kind in ("source", "candidate"):
            row = fixture[kind]
            require(type(row) is dict and set(row) >= {"path", "bytes", "sha256"},
                    f"{fixture['stem']} {kind} binding is malformed")
        pin = fixture["pin"]
        require(type(pin) is dict and set(pin) == {"path", "bytes", "sha256", "preserved_from", "prior_manifest_sha256"} and
                pin.get("path") == "spec/frontend/fixtures/named_call_arguments_attached_block/current-map-v5-epoch-c29d791c/" + fixture["stem"] + ".pin-full-ast.json" and
                pin.get("preserved_from") == "spec/frontend/fixtures/named_call_arguments_attached_block/current-map-v5-epoch-241b0f3b/" + fixture["stem"] + ".pin-full-ast.json" and
                pin.get("prior_manifest_sha256") == CAPTURE_PRIOR_MANIFEST_SHA256,
                f"{fixture['stem']} Pin preservation lineage is malformed")
        capture = fixture["candidate"].get("capture")
        candidate_keys = {"path", "bytes", "sha256", "capture", "capture_result_sha256"}
        receipt = fixture["capture_receipt"]
        require(type(receipt) is dict and receipt.get("capture_result_sha256") == CAPTURE_RESULT_SHA256
                and receipt.get("capture_id") == "named_call_" + fixture["stem"]
                and receipt.get("status") == "PASS" and receipt.get("exit_code") == 0
                and receipt.get("timed_out") is False and receipt.get("streams_complete") is True
                and receipt.get("process_group_absent_after_cleanup") is True
                and receipt.get("stderr") == {"bytes": 0, "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"}
                and receipt.get("producer_receipt_sha256") == receipt.get("stdout", {}).get("sha256")
                and receipt.get("tree_sha256") == receipt.get("prior_tree_sha256"),
                f"{fixture['stem']}: capture receipt is not an exact fresh-child pass")
        require(set(fixture["candidate"]) == candidate_keys and type(capture) is dict and set(capture) == {
            "manifest_sha256", "closure_sha256", "head", "pin", "schema_sha256",
            "candidate_schema_id", "candidate_schema_version",
        } and capture.get("head") == CAPTURE_HEAD and capture.get("pin") == PIN_IDENTITY and
            capture.get("schema_sha256") == HISTORICAL_MAP_SHA256 and
            capture.get("candidate_schema_id") == V5_ID and
            capture.get("candidate_schema_version") == 5 and
            fixture["candidate"].get("capture_result_sha256") == CAPTURE_RESULT_SHA256,
            f"{fixture['stem']} local capture identity changed")
        require(set(fixture["candidate"]) == candidate_keys,
                f"{fixture['stem']} candidate binding has unexpected fields")
    return manifest


def load_module(path: Path, name: str) -> Any:
    import importlib.util

    require(path.is_absolute() and path.is_file() and not path.is_symlink(),
            f"module path is absent or aliased: {path}")
    spec = importlib.util.spec_from_file_location(name, path)
    require(spec is not None and spec.loader is not None, f"cannot load module {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(name, None)
        raise
    return module


def load_public_contracts() -> tuple[Any, dict[str, Any], Any, dict[str, Any], Any]:
    from tools.candidate.source_closure_candidate_tree import wire

    map_raw = read_regular(
        HISTORICAL_MAP_REL,
        expected_sha256=HISTORICAL_MAP_SHA256,
        expected_bytes=26448,
    )
    candidate_schema = strict_json(map_raw, "immutable historical c29d V5 map")
    require(type(candidate_schema) is dict and
            candidate_schema.get("schema_id") == V5_ID and
            candidate_schema.get("version") == 5,
            "immutable historical map has an unsupported V5 identity")
    domains = candidate_schema.get("enum_domains")
    kinds = domains.get("SyntaxNodeKind") if type(domains) is dict else None
    require(type(kinds) is list and len(kinds) == 80 and len(set(kinds)) == 80 and
            kinds[77:80] == ["BeginRescue", "RescueArm", "RescueTypeList"] and
            "RangeLiteral" not in kinds,
            "immutable historical c29d map is not the closed 80-kind predecessor")
    require(sha256(wire.canonical_json(candidate_schema)) == HISTORICAL_MAP_CANONICAL_SHA256,
            "immutable historical c29d map canonical digest changed")
    read_regular(
        "tools/oracle/check_source_closure_full_ast_pin.py",
        expected_sha256=PIN_CHECKER_SHA256,
    )
    pin_checker = load_module(PIN_CHECKER_PATH, "named_call_pin_full_ast_checker")
    pin_schema_raw_path = read_regular(
        "tools/oracle/pin_full_ast_projection/schema-v1.json",
        expected_sha256=PIN_SCHEMA_SHA256,
    )
    pin_schema, pin_schema_raw = pin_checker.read_schema()
    require(pin_schema_raw == pin_schema_raw_path,
            "Pin checker schema bytes differ from the authenticated regular file")
    pin_checker.SCHEMA = pin_schema
    pin_effective = pin_checker.effective_fields(pin_schema)
    return wire, candidate_schema, pin_checker, pin_schema, pin_effective


def ref(slot: int) -> dict[str, Any]:
    return {"arena_ref": "a0", "slot": slot}


def slot_of(node_ref: dict[str, Any]) -> int:
    require(type(node_ref) is dict and node_ref.get("arena_ref") == "a0" and
            type(node_ref.get("slot")) is int, "candidate node reference is malformed")
    return node_ref["slot"]


def node_slot(node: dict[str, Any]) -> int:
    return slot_of(node["ref"])


def children_of(node: dict[str, Any]) -> list[int]:
    return [slot_of(child) for child in node["children"]]


def tree_arrays(document: dict[str, Any]) -> tuple[list[dict[str, Any]], int]:
    tree = document.get("tree")
    require(type(tree) is dict and type(tree.get("nodes")) is list,
            "candidate has no ordered V5 node table")
    return tree["nodes"], slot_of(tree["root"])


def parent_map(nodes: list[dict[str, Any]]) -> dict[int, tuple[int, int]]:
    parents: dict[int, tuple[int, int]] = {}
    for parent in nodes:
        parent_slot = node_slot(parent)
        for index, child_slot in enumerate(children_of(parent)):
            require(child_slot not in parents, "captured tree has multiple parents")
            parents[child_slot] = (parent_slot, index)
    return parents


def walk_slots(nodes: list[dict[str, Any]], root_slot: int) -> list[int]:
    result: list[int] = []
    pending = [root_slot]
    while pending:
        slot = pending.pop()
        result.append(slot)
        pending.extend(reversed(children_of(nodes[slot])))
    return result


def compact_tree(document: dict[str, Any]) -> dict[str, Any]:
    """Drop unreachable rows and rebase a valid mutation into postorder slots."""
    mutated = copy.deepcopy(document)
    tree = mutated["tree"]
    nodes = tree["nodes"]
    root_slot = slot_of(tree["root"])
    visiting: set[int] = set()
    visited: set[int] = set()
    postorder: list[int] = []

    def visit(slot: int) -> None:
        require(slot not in visiting, "mutation created a cycle")
        require(slot not in visited, "mutation created a shared child")
        visiting.add(slot)
        for child_slot in children_of(nodes[slot]):
            visit(child_slot)
        visiting.remove(slot)
        visited.add(slot)
        postorder.append(slot)

    visit(root_slot)
    mapping = {old: new for new, old in enumerate(postorder)}
    rebased: list[dict[str, Any]] = []
    for old_slot in postorder:
        row = copy.deepcopy(nodes[old_slot])
        new_slot = mapping[old_slot]
        row["ref"] = ref(new_slot)
        row["children"] = [ref(mapping[child]) for child in children_of(nodes[old_slot])]
        rebased.append(row)
    tree["nodes"] = rebased
    tree["root"] = ref(mapping[root_slot])
    tree["allocated_node_count"] = len(rebased)
    return mutated


def insert_node_before(document: dict[str, Any], old_parent_slot: int,
                       new_child: dict[str, Any]) -> int:
    """Insert a new child immediately before its parent and rebase all refs."""
    tree = document["tree"]
    old_nodes = tree["nodes"]
    require(0 <= old_parent_slot < len(old_nodes), "insert parent slot is out of range")

    def shifted(old_slot: int) -> int:
        return old_slot if old_slot < old_parent_slot else old_slot + 1

    output: list[dict[str, Any]] = []
    for old_slot, old_row in enumerate(old_nodes):
        if old_slot == old_parent_slot:
            inserted = copy.deepcopy(new_child)
            inserted["ref"] = ref(old_parent_slot)
            inserted["children"] = [ref(shifted(slot_of(child))) for child in inserted["children"]]
            output.append(inserted)
        row = copy.deepcopy(old_row)
        row["ref"] = ref(shifted(old_slot))
        row["children"] = [ref(shifted(slot_of(child))) for child in row["children"]]
        output.append(row)
    tree["nodes"] = output
    tree["root"] = ref(shifted(slot_of(tree["root"])))
    tree["allocated_node_count"] = len(output)
    return old_parent_slot


def fixture_source(fixture: dict[str, Any]) -> bytes:
    row = fixture["source"]
    return read_regular(row["path"], expected_sha256=row["sha256"], expected_bytes=row["bytes"])


def row_text(nodes: list[dict[str, Any]], slot: int) -> str:
    node = nodes[slot]
    if node["kind"] == "Path":
        return "::".join(nodes[child]["name"] for child in children_of(node))
    return node.get("name") or ""


def descendant_slots(nodes: list[dict[str, Any]], root: int) -> set[int]:
    return set(walk_slots(nodes, root))


def named_target_calls(nodes: list[dict[str, Any]]) -> list[int]:
    result = []
    for node in nodes:
        if node["kind"] != "Call" or node.get("name") not in {"info?", "decode"}:
            continue
        if any(nodes[child]["kind"] == "NamedArgument" for child in children_of(node)):
            result.append(node_slot(node))
    return result


def direct_path_target(document: dict[str, Any]) -> tuple[int, int, int]:
    nodes, _ = tree_arrays(document)
    parents = parent_map(nodes)
    for call_slot in named_target_calls(nodes):
        call = nodes[call_slot]
        path_children = [child for child in children_of(call) if nodes[child]["kind"] == "Path"]
        if len(path_children) != 1 or row_text(nodes, path_children[0]) != "File":
            continue
        path_slot = path_children[0]
        parent_slot, _ = parents[path_slot]
        if parent_slot == call_slot:
            return call_slot, path_slot, parent_slot
    raise AssertionError("capture has no direct source-bound File Path target")


def mutate_call_with_path(document: dict[str, Any], kind: str) -> dict[str, Any]:
    mutated = copy.deepcopy(document)
    nodes, _ = tree_arrays(mutated)
    _, path_slot, _ = direct_path_target(mutated)
    path = nodes[path_slot]
    start = path["span"]["start_byte"]
    end = path["span"]["end_byte"]
    if kind == "Var":
        path["kind"], path["name"], path["children"] = "Var", "File", []
    elif kind == "BoolLiteral":
        path["kind"], path["value"], path["children"] = "BoolLiteral", "false", []
    elif kind == "ImplicitCall":
        path["kind"], path["name"], path["call_form"] = "Call", "File", "Implicit"
        path["name_span"] = {"revision_ref": "r0", "start_byte": start, "end_byte": end}
        path["children"] = []
    else:
        raise AssertionError(f"unknown path retag {kind}")
    return compact_tree(mutated)


def mutate_path_segment_name(document: dict[str, Any]) -> dict[str, Any]:
    mutated = copy.deepcopy(document)
    nodes, _ = tree_arrays(mutated)
    _, path_slot, _ = direct_path_target(mutated)
    segment = nodes[children_of(nodes[path_slot])[0]]
    segment["name"] = "Xile"
    return compact_tree(mutated)


def mutate_path_absolute(document: dict[str, Any]) -> dict[str, Any]:
    mutated = copy.deepcopy(document)
    nodes, _ = tree_arrays(mutated)
    _, path_slot, _ = direct_path_target(mutated)
    nodes[path_slot]["path_is_absolute"] = True
    return compact_tree(mutated)


def mutate_path_segments_out_of_order(document: dict[str, Any]) -> dict[str, Any]:
    mutated = copy.deepcopy(document)
    nodes, _ = tree_arrays(mutated)
    _, path_slot, _ = direct_path_target(mutated)
    path = nodes[path_slot]
    children = children_of(path)
    require(len(children) == 1, "File capture no longer has one genuine PathSegment")
    first = nodes[children[0]]
    start, end = first["span"]["start_byte"], first["span"]["end_byte"]
    require(end - start == 4, "File Path source spelling changed")
    first["name"] = "Fi"
    first["span"]["end_byte"] = start + 2
    second = copy.deepcopy(first)
    second["name"] = "le"
    second["span"] = {"revision_ref": "r0", "start_byte": start + 2, "end_byte": end}
    second["children"] = []
    insert_node_before(mutated, path_slot, second)
    # This combines a source segmentation change with reversed child order; it
    # is not an isolated sibling-order control. Keep the mutation generic-tree
    # valid while falsifying the source-owned Path identity as a whole.
    nodes, _ = tree_arrays(mutated)
    path = nodes[path_slot + 1]
    old_segment_slot = children[0]
    new_segment_slot = path_slot
    path["children"] = [ref(new_segment_slot), ref(old_segment_slot)]
    return compact_tree(mutated)


def mutate_remove_named_wrapper(document: dict[str, Any]) -> dict[str, Any]:
    mutated = copy.deepcopy(document)
    nodes, _ = tree_arrays(mutated)
    call_slot, _, _ = direct_path_target(mutated)
    call = nodes[call_slot]
    named_slots = [slot_of(child) for child in call["children"]
                   if nodes[slot_of(child)]["kind"] == "NamedArgument"]
    require(len(named_slots) == 1, "direct File target no longer has one named wrapper")
    wrapper_slot = named_slots[0]
    wrapper = nodes[wrapper_slot]
    value_children = children_of(wrapper)
    require(len(value_children) == 1, "named wrapper has an unexpected value shape")
    promoted = value_children[0]
    call["children"] = [ref(promoted if slot_of(child) == wrapper_slot else slot_of(child))
                        for child in call["children"]]
    wrapper["children"] = []
    return compact_tree(mutated)


def find_cwt_with_target(nodes: list[dict[str, Any]], target_call_slot: int) -> tuple[int, int]:
    parents = parent_map(nodes)
    parent_slot, _ = parents[target_call_slot]
    require(nodes[parent_slot]["kind"] == "Block",
            "selected direct target is not a direct Block child")
    cwt_slot, _ = parents[parent_slot]
    require(nodes[cwt_slot]["kind"] == "CallWithBlock",
            "selected Block has no direct CallWithBlock owner")
    return cwt_slot, parent_slot


def mutate_prune_block_wrapper(document: dict[str, Any]) -> dict[str, Any]:
    mutated = copy.deepcopy(document)
    nodes, _ = tree_arrays(mutated)
    target_slot, _, _ = direct_path_target(mutated)
    cwt_slot, block_slot = find_cwt_with_target(nodes, target_slot)
    parents = parent_map(nodes)
    outer_parent, _ = parents[cwt_slot]
    outer = nodes[outer_parent]
    outer["children"] = [ref(target_slot if slot_of(child) == cwt_slot else slot_of(child))
                         for child in outer["children"]]
    # Remove the old second route to the retained named subtree before compacting.
    nodes[cwt_slot]["children"] = []
    nodes[block_slot]["children"] = []
    return compact_tree(mutated)


def mutate_hide_visibility(document: dict[str, Any]) -> dict[str, Any]:
    mutated = copy.deepcopy(document)
    nodes, _ = tree_arrays(mutated)
    wrappers = [node_slot(node) for node in nodes if node["kind"] == "VisibilityModifier"]
    require(len(wrappers) == 1, "visibility fixture no longer has one wrapper")
    wrapper_slot = wrappers[0]
    wrapper = nodes[wrapper_slot]
    wrapped = children_of(wrapper)
    require(len(wrapped) == 1, "visibility wrapper no longer owns one definition")
    parents = parent_map(nodes)
    parent_slot, _ = parents[wrapper_slot]
    parent = nodes[parent_slot]
    parent["children"] = [ref(wrapped[0] if slot_of(child) == wrapper_slot else slot_of(child))
                          for child in parent["children"]]
    wrapper["children"] = []
    return compact_tree(mutated)


def mutate_nominal_kind(document: dict[str, Any]) -> dict[str, Any]:
    mutated = copy.deepcopy(document)
    nodes, root_slot = tree_arrays(mutated)
    require(nodes[root_slot]["kind"] == "ClassDef", "class-owner fixture changed")
    nodes[root_slot]["kind"] = "ModuleDef"
    return compact_tree(mutated)


def class_slot_by_name(nodes: list[dict[str, Any]], class_name: str) -> int:
    matches = [node_slot(node) for node in nodes if node["kind"] == "ClassDef" and
               children_of(node) and nodes[children_of(node)[0]]["kind"] == "Path" and
               row_text(nodes, children_of(node)[0]) == class_name]
    require(len(matches) == 1, f"combined profile lost unique ClassDef {class_name}")
    return matches[0]


def method_slot_in_class(nodes: list[dict[str, Any]], class_name: str, method_name: str) -> int:
    owner_slot = class_slot_by_name(nodes, class_name)
    bodies = [slot for slot in children_of(nodes[owner_slot]) if nodes[slot]["kind"] == "NominalBody"]
    require(len(bodies) == 1, f"{class_name}: expected one direct NominalBody")
    methods = [slot for slot in walk_slots(nodes, bodies[0])
               if nodes[slot]["kind"] == "MethodDef" and nodes[slot].get("name") == method_name]
    require(len(methods) == 1, f"{class_name}: expected one {method_name} MethodDef")
    return methods[0]


def mutate_class_flag(document: dict[str, Any], class_name: str, field: str, value: bool) -> dict[str, Any]:
    mutated = copy.deepcopy(document)
    nodes, _ = tree_arrays(mutated)
    owner = nodes[class_slot_by_name(nodes, class_name)]
    require(field in {"is_struct", "is_abstract"} and type(owner.get(field)) is bool,
            f"{class_name}: class flag {field} changed shape")
    owner[field] = value
    return compact_tree(mutated)


def mutate_remove_class_child(document: dict[str, Any], class_name: str, child_kind: str,
                              child_index: int = 0) -> dict[str, Any]:
    mutated = copy.deepcopy(document)
    nodes, _ = tree_arrays(mutated)
    owner = nodes[class_slot_by_name(nodes, class_name)]
    matches = [slot for slot in children_of(owner) if nodes[slot]["kind"] == child_kind]
    require(type(child_index) is int and 0 <= child_index < len(matches),
            f"{class_name}: expected {child_kind} child at index {child_index}")
    removed = matches[child_index]
    owner["children"] = [ref(slot) for slot in children_of(owner) if slot != removed]
    return compact_tree(mutated)


def mutate_reverse_inherited_paths(document: dict[str, Any]) -> dict[str, Any]:
    mutated = copy.deepcopy(document)
    nodes, _ = tree_arrays(mutated)
    owner = nodes[class_slot_by_name(nodes, "InheritedProfile")]
    path_positions = [index for index, child in enumerate(owner["children"])
                      if nodes[slot_of(child)]["kind"] == "Path"]
    require(len(path_positions) == 2 and path_positions == [0, 1],
            "inherited owner no longer begins with its name and superclass Paths")
    owner["children"][0], owner["children"][1] = owner["children"][1], owner["children"][0]
    return compact_tree(mutated)


def mutate_remove_signature_result(document: dict[str, Any], class_name: str, method_name: str) -> dict[str, Any]:
    mutated = copy.deepcopy(document)
    nodes, _ = tree_arrays(mutated)
    method = nodes[method_slot_in_class(nodes, class_name, method_name)]
    signatures = [slot for slot in children_of(method) if nodes[slot]["kind"] == "MethodSignature"]
    require(len(signatures) == 1, f"{class_name}.{method_name}: expected one MethodSignature")
    signature = nodes[signatures[0]]
    direct_paths = [slot for slot in children_of(signature) if nodes[slot]["kind"] == "Path"]
    require(len(direct_paths) == 1, f"{class_name}.{method_name}: expected one direct result Path")
    result_slot = direct_paths[0]
    signature["children"] = [ref(slot) for slot in children_of(signature) if slot != result_slot]
    return compact_tree(mutated)


def mutate_reverse_signature_children(document: dict[str, Any], class_name: str, method_name: str) -> dict[str, Any]:
    mutated = copy.deepcopy(document)
    nodes, _ = tree_arrays(mutated)
    method = nodes[method_slot_in_class(nodes, class_name, method_name)]
    signatures = [slot for slot in children_of(method) if nodes[slot]["kind"] == "MethodSignature"]
    require(len(signatures) == 1, f"{class_name}.{method_name}: expected one MethodSignature")
    signature = nodes[signatures[0]]
    require(len(signature["children"]) == 2, "typed method signature child count changed")
    signature["children"].reverse()
    return compact_tree(mutated)


def mutate_omit_block_statement(document: dict[str, Any]) -> dict[str, Any]:
    mutated = copy.deepcopy(document)
    nodes, _ = tree_arrays(mutated)
    call_slot, _, _ = direct_path_target(mutated)
    _, block_slot = find_cwt_with_target(nodes, call_slot)
    block = nodes[block_slot]
    assign_children = [slot_of(child) for child in block["children"]
                       if nodes[slot_of(child)]["kind"] == "Assign"]
    require(len(assign_children) == 1, "direct fixture no longer has one source assignment")
    block["children"] = [ref(slot_of(child)) for child in block["children"]
                         if slot_of(child) != assign_children[0]]
    return compact_tree(mutated)


def mutate_move_assignment_outside_block(document: dict[str, Any]) -> dict[str, Any]:
    mutated = copy.deepcopy(document)
    nodes, _ = tree_arrays(mutated)
    call_slot, _, _ = direct_path_target(mutated)
    cwt_slot, block_slot = find_cwt_with_target(nodes, call_slot)
    parents = parent_map(nodes)
    body_parent_slot, body_index = parents[cwt_slot]
    block = nodes[block_slot]
    assign_slots = [slot_of(child) for child in block["children"]
                    if nodes[slot_of(child)]["kind"] == "Assign"]
    require(len(assign_slots) == 1, "direct fixture no longer has one assignment target")
    assignment = assign_slots[0]
    block["children"] = [ref(slot_of(child)) for child in block["children"]
                         if slot_of(child) != assignment]
    body = nodes[body_parent_slot]
    body["children"].insert(body_index + 1, ref(assignment))
    return compact_tree(mutated)


def mutate_swap_assignment_slots(document: dict[str, Any]) -> dict[str, Any]:
    mutated = copy.deepcopy(document)
    nodes, _ = tree_arrays(mutated)
    assigns = [node for node in nodes if node["kind"] == "Assign" and
               any(nodes[slot]["kind"] == "Call" and nodes[slot].get("name") == "info?"
                   for slot in children_of(node))]
    require(len(assigns) == 1, "direct fixture has no unique named-call assignment")
    assignment = assigns[0]
    require(len(assignment["children"]) == 2, "assignment child slots changed")
    assignment["children"].reverse()
    return compact_tree(mutated)


def mutate_callback_name(document: dict[str, Any]) -> dict[str, Any]:
    mutated = copy.deepcopy(document)
    nodes, _ = tree_arrays(mutated)
    cwts = [node for node in nodes if node["kind"] == "CallWithBlock"]
    require(cwts, "capture has no CallWithBlock")
    outer_call = nodes[children_of(cwts[0])[0]]
    require(outer_call["kind"] == "Call" and outer_call.get("name"),
            "CallWithBlock has no outer Call identity")
    outer_call["name"] = "forged_callback_name"
    return compact_tree(mutated)


def mutate_block_parameter(document: dict[str, Any]) -> dict[str, Any]:
    mutated = copy.deepcopy(document)
    nodes, _ = tree_arrays(mutated)
    blocks = [node for node in nodes if node["kind"] == "Block" and node["block_parameters"]]
    require(blocks, "capture has no parameterized attached Block")
    blocks[0]["block_parameters"][0]["name"] = "forged_parameter"
    return compact_tree(mutated)


def select_argument_slot(document: dict[str, Any], source: bytes) -> int:
    nodes, _ = tree_arrays(document)
    for node in nodes:
        if node["kind"] != "Call" or node.get("name") != "select":
            continue
        for child_slot in children_of(node):
            child = nodes[child_slot]
            if child["kind"] == "Var" and source[child["span"]["start_byte"]:child["span"]["end_byte"]] == b"component_path":
                return child_slot
    raise AssertionError("receiver-variant capture lacks the source-bound select argument")


def mutate_select_argument(document: dict[str, Any], source: bytes, kind: str) -> dict[str, Any]:
    mutated = copy.deepcopy(document)
    nodes, _ = tree_arrays(mutated)
    var_slot = select_argument_slot(mutated, source)
    var = nodes[var_slot]
    start, end = var["span"]["start_byte"], var["span"]["end_byte"]
    if kind == "BoolLiteral":
        var["kind"], var["name"], var["value"], var["children"] = "BoolLiteral", None, "false", []
    elif kind == "StringLiteral":
        var["kind"], var["name"], var["value"], var["children"] = "StringLiteral", None, "component_path", []
    elif kind == "Path":
        segment = {
            "ref": ref(var_slot), "kind": "PathSegment",
            "span": {"revision_ref": "r0", "start_byte": start, "end_byte": end},
            "name": "component_path", "value": None, "call_form": None, "name_span": None,
            "path_is_absolute": False, "is_struct": False, "is_abstract": False,
            "visibility": None, "end_span": None, "integer_literal": None,
            "header_span": None, "children": [], "block_parameters": [],
        }
        insert_node_before(mutated, var_slot, segment)
        nodes, _ = tree_arrays(mutated)
        path = nodes[var_slot + 1]
        path["kind"], path["name"], path["value"] = "Path", None, None
        path["call_form"], path["name_span"] = None, None
        path["children"] = [ref(var_slot)]
    else:
        raise AssertionError(f"unknown callback argument retag {kind}")
    return compact_tree(mutated)


def assert_generic_tree_accepts(wire: Any, document: dict[str, Any], source: bytes,
                                schema: dict[str, Any], label: str) -> None:
    original = wire._validate_named_call_arguments_family
    try:
        wire._validate_named_call_arguments_family = lambda *_args, **_kwargs: None
        wire._validate_tree(document["tree"], source_bytes=source, schema=schema)
    except Exception as error:
        raise AssertionError(f"{label}: mutation is not valid under generic V5 tree rules: {error}") from error
    finally:
        wire._validate_named_call_arguments_family = original


def assert_source_family_refuses(wire: Any, source: bytes, candidate_document: dict[str, Any],
                                 fixture: dict[str, Any], schema: dict[str, Any],
                                 mutant: dict[str, Any], label: str) -> None:
    assert_generic_tree_accepts(wire, mutant, source, schema, label)
    raw = wire.canonical_json(mutant)
    member = {"order": 0, **fixture["source"]}
    try:
        wire.validate_artifact_bytes(
            raw, expected_sha256=sha256(raw), expected_member=member,
            capture=fixture["candidate"]["capture"], schema=schema,
            source_bytes=source, candidate_schema_id=V5_ID,
        )
    except wire.CandidateWireError as error:
        require(str(error).startswith("Named call argument transport is invalid:"),
                f"{label}: refusal came from an unrelated envelope/family: {error}")
    except Exception as error:
        raise AssertionError(f"{label}: unexpected refusal type {type(error).__name__}: {error}") from error
    else:
        raise AssertionError(f"{label}: source-authenticated named-call wire accepted a generic-valid forgery")
    require(type(candidate_document) is dict and "_original_raw" not in candidate_document,
            f"{label}: original capture document acquired non-envelope metadata")
    read_regular(
        fixture["candidate"]["path"],
        expected_sha256=fixture["candidate"]["sha256"],
        expected_bytes=fixture["candidate"]["bytes"],
    )


def check_positive_profile(stem: str, source: bytes, document: dict[str, Any]) -> None:
    nodes, root_slot = tree_arrays(document)
    root = nodes[root_slot]
    cwts = [node for node in nodes if node["kind"] == "CallWithBlock"]
    target_calls = named_target_calls(nodes)
    require(cwts and target_calls, f"{stem}: no attached named-call structure was captured")
    for call_slot in target_calls:
        call = nodes[call_slot]
        name_span = call["name_span"]
        require(type(name_span) is dict and
                source[name_span["start_byte"]:name_span["end_byte"]] == call["name"].encode("utf-8"),
                f"{stem}: named target call name is not source-bound")
        for child_slot in children_of(call):
            argument = nodes[child_slot]
            if argument["kind"] != "NamedArgument":
                continue
            key_span = argument["name_span"]
            start, end = key_span["start_byte"], key_span["end_byte"]
            require(source[start:end] == argument["name"].encode("utf-8") and source[end:end + 1] == b":",
                    f"{stem}: named key/colon bytes differ from the exact source")
    if stem == "direct-and-assigned-file-receivers":
        require(root["kind"] == "ClassDef" and len(cwts) == 1 and len(target_calls) == 2,
                "direct/assignment capture changed its ClassDef and two target calls")
        require(any(node["kind"] == "VisibilityModifier" and node["visibility"] == "Private" for node in nodes),
                "direct/assignment capture lost its private owner wrapper")
        receivers = []
        for slot in target_calls:
            call = nodes[slot]
            call_children = children_of(call)
            require(call.get("call_form") == "ReceiverParenthesized" and call_children,
                    "direct/assignment target lost its parenthesized receiver")
            receivers.append(nodes[call_children[0]])
        require(sorted(node["kind"] for node in receivers) == ["Path", "Var"],
                "direct/assignment target receiver profiles changed")
        blocks = [nodes[children_of(node)[1]] for node in cwts]
        require(len(blocks[0]["children"]) == 2 and
                {nodes[slot_of(child)]["kind"] for child in blocks[0]["children"]} == {"Call", "Assign"},
                "direct/assignment capture lost its direct Block statements")
    elif stem == "receiver-variants":
        require(root["kind"] == "ClassDef" and len(cwts) == 2 and len(target_calls) == 2,
                "receiver-variant capture changed its two attached calls")
        receivers = []
        for slot in target_calls:
            call = nodes[slot]
            call_children = children_of(call)
            require(call.get("call_form") == "ReceiverParenthesized" and call_children,
                    "receiver-variant target lost its parenthesized receiver")
            receivers.append(nodes[call_children[0]])
        require(sorted(node["kind"] for node in receivers) == ["Call", "InstanceVariable"] and
                any(node["kind"] == "Call" and node["call_form"] == "Implicit" and not node["children"]
                    for node in receivers),
                "receiver variants lost implicit-call and instance-variable profiles")
        require(any(node["kind"] == "Call" and node.get("name") == "select" and
                    any(nodes[child]["kind"] == "Var" and nodes[child].get("name") == "component_path"
                        for child in children_of(node)) for node in nodes),
                "receiver-variant nested receiver argument changed")
    elif stem == "module-multiple-callbacks":
        require(root["kind"] == "ModuleDef" and len(cwts) == 2,
                "module capture no longer has two independently owned callbacks")
    elif stem == "protected-implicit-callback":
        require(root["kind"] == "ClassDef" and len(cwts) == 1 and len(target_calls) == 1 and
                any(node["kind"] == "VisibilityModifier" and node["visibility"] == "Protected" for node in nodes),
                "protected capture changed its visibility/owner/callback profile")
        outer = nodes[children_of(cwts[0])[0]]
        require(outer["kind"] == "Call" and outer["call_form"] == "Implicit" and
                not outer["children"], "protected capture lost its childless implicit callback")
    elif stem == "12-combined-profiles":
        require(root["kind"] == "Expressions" and len(cwts) == 7 and len(target_calls) == 7,
                "combined profile capture changed its seven source-bound methods/callbacks")
        expected_class_headers = (
            b"class UnicodeProfile", b"class InheritedProfile < Base",
            b"abstract class AbstractProfile", b"class GenericProfile(T)",
            b"struct StructProfile", b"class ComparisonProfile",
            b"class NoParameterReturnProfile",
        )
        class_starts = {node["span"]["start_byte"] for node in nodes if node["kind"] == "ClassDef"}
        require(class_starts == {source.index(header) for header in expected_class_headers},
                "combined profile capture changed its exact nominal header roster")
        method_headers = (
            b"def \xe5\x90\x8d", b"def inspect(items) : Bool", b"def inspect(items)",
            b"def inspect(items)", b"def inspect(items)", b"def ==(items)", b"def inspect : Bool",
        )
        method_starts = sorted(node["span"]["start_byte"] for node in nodes if node["kind"] == "MethodDef")
        expected_method_starts = []
        cursor = 0
        for header in method_headers:
            start = source.find(header, cursor)
            require(start >= 0, "combined profile source lost a method header")
            expected_method_starts.append(start)
            cursor = start + len(header)
        require(method_starts == expected_method_starts,
                "combined profile capture changed its exact method header roster")
        require(any(node["kind"] == "MethodSignature" for node in nodes),
                "combined profile capture lost source-owned method signatures")
    else:
        raise AssertionError(f"unexpected frozen fixture {stem}")


def load_captured_fixture(fixture: dict[str, Any], wire: Any, schema: dict[str, Any],
                          pin_checker: Any, pin_schema: dict[str, Any],
                          pin_effective: Any) -> tuple[bytes, dict[str, Any], dict[str, Any]]:
    source_row = fixture["source"]
    source = read_regular(source_row["path"], expected_sha256=source_row["sha256"],
                          expected_bytes=source_row["bytes"])
    candidate_row = fixture["candidate"]
    candidate_raw = read_regular(candidate_row["path"], expected_sha256=candidate_row["sha256"],
                                 expected_bytes=candidate_row["bytes"])
    candidate = strict_json(candidate_raw, f"{fixture['stem']} candidate")
    require(type(candidate) is dict and candidate.get("candidate") == "AdamasV2" and
            candidate.get("schema") == V5_ID and
            candidate.get("member") == {"order": 0, **source_row} and
            candidate.get("capture") == candidate_row["capture"] and
            candidate.get("parse") == {"status": "Complete", "issue": None} and
            candidate.get("projection") == {"status": "Complete", "issue": None},
            f"{fixture['stem']}: candidate source/capture/parse identity changed")
    validated = wire.validate_artifact_bytes(
        candidate_raw, expected_sha256=candidate_row["sha256"],
        expected_member={"order": 0, **source_row}, capture=candidate_row["capture"],
        schema=schema, source_bytes=source, candidate_schema_id=V5_ID,
    )
    receipt = fixture["capture_receipt"]
    require(receipt["artifact"] == {"bytes": len(candidate_raw), "sha256": sha256(candidate_raw)} and
            receipt["tree_sha256"] == capture_receipt_tree_sha256(validated["tree"]),
            f"{fixture['stem']}: fresh tree/member receipt differs from candidate bytes")
    require(validated["parse"] == {"status": "Complete", "issue": None} and
            validated["projection"] == {"status": "Complete", "issue": None},
            f"{fixture['stem']}: active V5 wire did not retain Complete status")

    pin_row = fixture["pin"]
    pin_raw = read_regular(pin_row["path"], expected_sha256=pin_row["sha256"],
                           expected_bytes=pin_row["bytes"])
    prior_manifest_raw = read_regular("spec/frontend/fixtures/named_call_arguments_attached_block/current-map-v5-epoch-241b0f3b/capture-manifest.json", expected_sha256=CAPTURE_PRIOR_MANIFEST_SHA256)
    prior_manifest = strict_json(prior_manifest_raw, "immutable prior named-call manifest")
    prior_fixture = next((row for row in prior_manifest["fixtures"] if row.get("stem") == fixture["stem"]), None)
    require(type(prior_fixture) is dict and prior_fixture["pin"].get("path") == pin_row["preserved_from"] and
            prior_fixture["pin"].get("sha256") == pin_row["sha256"] and
            prior_fixture["pin"].get("bytes") == pin_row["bytes"],
            f"{fixture['stem']}: prior Pin manifest lineage changed")
    prior_pin_raw = read_regular(pin_row["preserved_from"], expected_sha256=pin_row["sha256"],
                                 expected_bytes=pin_row["bytes"])
    require(pin_raw == prior_pin_raw, f"{fixture['stem']}: Pin bytes differ from immutable prior epoch")
    pin_document = strict_json(pin_raw, f"{fixture['stem']} Pin")
    require(type(pin_document) is dict and pin_document.get("schema") == "adamas-pin-full-ast-result-v1" and
            pin_document.get("pin") == PIN_IDENTITY and pin_document.get("schema_map_sha256") == PIN_SCHEMA_SHA256 and
            pin_document.get("source") == source_row and pin_document.get("parse_status") == "accepted" and
            pin_document.get("projection_status") == "projected" and pin_document.get("diagnostic") is None,
            f"{fixture['stem']}: Pin capture source or parser identity changed")
    pin_checker.validate_wire(pin_document["tree"], pin_schema, pin_effective)
    check_positive_profile(fixture["stem"], source, validated)
    return source, candidate, pin_document


def run_source_mutations(fixtures: list[dict[str, Any]], loaded: dict[str, tuple[bytes, dict[str, Any], dict[str, Any]]],
                         wire: Any, schema: dict[str, Any]) -> int:
    direct = next(row for row in fixtures if row["stem"] == "direct-and-assigned-file-receivers")
    source, original, _ = loaded[direct["stem"]]
    receiver_fixture = next(row for row in fixtures if row["stem"] == "receiver-variants")
    receiver_source, receiver_original, _ = loaded[receiver_fixture["stem"]]
    controls: list[tuple[str, dict[str, Any], bytes, dict[str, Any], Callable[[dict[str, Any]], dict[str, Any]]]] = [
        ("target-Path-to-Var", direct, source, original, lambda doc: mutate_call_with_path(doc, "Var")),
        ("target-Path-to-BoolLiteral", direct, source, original, lambda doc: mutate_call_with_path(doc, "BoolLiteral")),
        ("target-Path-to-ImplicitCall", direct, source, original, lambda doc: mutate_call_with_path(doc, "ImplicitCall")),
        ("target-PathSegment-source-name", direct, source, original, mutate_path_segment_name),
        ("target-Path-absolute-flag", direct, source, original, mutate_path_absolute),
        ("target-Path-segment-order", direct, source, original, mutate_path_segments_out_of_order),
        ("named-key-wrapper-prune", direct, source, original, mutate_remove_named_wrapper),
        ("CallWithBlock-wrapper-prune", direct, source, original, mutate_prune_block_wrapper),
        ("visibility-wrapper-prune", direct, source, original, mutate_hide_visibility),
        ("nearest-nominal-kind-retag", direct, source, original, mutate_nominal_kind),
        ("Block-direct-statement-omission", direct, source, original, mutate_omit_block_statement),
        ("non-Path-Assign-moved-out-of-Block", direct, source, original, mutate_move_assignment_outside_block),
        ("simple-Assign-RHS-slot-swap", direct, source, original, mutate_swap_assignment_slots),
        ("outer-callback-name-forgery", direct, source, original, mutate_callback_name),
        ("Block-parameter-source-name", direct, source, original, mutate_block_parameter),
        ("nested-receiver-Var-to-BoolLiteral", receiver_fixture, receiver_source, receiver_original,
         lambda doc: mutate_select_argument(doc, receiver_source, "BoolLiteral")),
        ("nested-receiver-Var-to-StringLiteral", receiver_fixture, receiver_source, receiver_original,
         lambda doc: mutate_select_argument(doc, receiver_source, "StringLiteral")),
        ("nested-receiver-Var-to-Path", receiver_fixture, receiver_source, receiver_original,
         lambda doc: mutate_select_argument(doc, receiver_source, "Path")),
    ]
    for label, fixture, fixture_source_bytes, candidate, mutation in controls:
        mutant = mutation(candidate)
        assert_source_family_refuses(wire, fixture_source_bytes, candidate, fixture, schema, mutant, label)
    return len(controls)


def run_owner_corridor_mutations(fixtures: list[dict[str, Any]],
                                 loaded: dict[str, tuple[bytes, dict[str, Any], dict[str, Any]]],
                                 wire: Any, schema: dict[str, Any]) -> int:
    fixture = next(row for row in fixtures if row["stem"] == "12-combined-profiles")
    source, candidate, _ = loaded[fixture["stem"]]
    controls: list[tuple[str, Callable[[dict[str, Any]], dict[str, Any]]]] = [
        ("plain-class-forged-struct-flag",
         lambda doc: mutate_class_flag(doc, "UnicodeProfile", "is_struct", True)),
        ("plain-class-forged-abstract-flag",
         lambda doc: mutate_class_flag(doc, "UnicodeProfile", "is_abstract", True)),
        ("abstract-class-flag-omitted",
         lambda doc: mutate_class_flag(doc, "AbstractProfile", "is_abstract", False)),
        ("struct-class-flag-omitted",
         lambda doc: mutate_class_flag(doc, "StructProfile", "is_struct", False)),
        ("typed-result-path-omitted",
         lambda doc: mutate_remove_signature_result(doc, "UnicodeProfile", "名")),
        ("no-parameter-result-path-omitted",
         lambda doc: mutate_remove_signature_result(doc, "NoParameterReturnProfile", "inspect")),
        ("typed-result-child-order-reversed",
         lambda doc: mutate_reverse_signature_children(doc, "UnicodeProfile", "名")),
        ("inherited-superclass-path-omitted",
         lambda doc: mutate_remove_class_child(doc, "InheritedProfile", "Path", child_index=1)),
        ("inherited-name-superclass-order-reversed", mutate_reverse_inherited_paths),
        ("generic-owner-type-parameters-omitted",
         lambda doc: mutate_remove_class_child(doc, "GenericProfile", "TypeParameterList")),
    ]
    for label, mutation in controls:
        mutant = mutation(candidate)
        assert_source_family_refuses(wire, source, candidate, fixture, schema, mutant, label)
    return len(controls)


def main() -> int:
    manifest = load_bindings()
    wire, schema, pin_checker, pin_schema, pin_effective = load_public_contracts()
    loaded: dict[str, tuple[bytes, dict[str, Any], dict[str, Any]]] = {}
    for fixture in manifest["fixtures"]:
        loaded[fixture["stem"]] = load_captured_fixture(
            fixture, wire, schema, pin_checker, pin_schema, pin_effective,
        )
    source_mutation_count = run_source_mutations(manifest["fixtures"], loaded, wire, schema)
    owner_mutation_count = run_owner_corridor_mutations(manifest["fixtures"], loaded, wire, schema)
    mutation_count = source_mutation_count + owner_mutation_count
    print(
        "PASS named-call attached-block immutable historical c29d V5 wire "
        f"captured-pairs={len(loaded)} Pin-wire={len(loaded)} "
        f"generic-valid source-family refusals={mutation_count} "
        f"(source={source_mutation_count}, owner={owner_mutation_count}) "
        f"map-sha256={HISTORICAL_MAP_SHA256}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
