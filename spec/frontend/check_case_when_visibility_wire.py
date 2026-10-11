#!/usr/bin/env python3
"""Check source ownership for the held Case-visibility fixture.

The checked-in candidate is an immutable Parser + MemberSerializer artifact
with a synthetic held-fixture identity. Its original private artifact path is
retained only as receipt text. It is not a CaptureRunner or VerifiedView
claim. Synthetic mutations exercise source ownership, not Pin parity.
"""
from __future__ import annotations

import copy
import hashlib
import importlib.util
import json
import sys
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[2]
FIXTURE_DIR = ROOT / "spec/frontend/fixtures/parser_source_span_case_when_visibility"
FIXTURE_REL = "spec/frontend/fixtures/parser_source_span_case_when_visibility/visibility_wrapped_receiver_free.cr"
FIXTURE_BYTES = 344
FIXTURE_SHA256 = "6d7589f063d475831371e4a8c589e06064f61ad00e46fe28da8d75c2714e4cb6"
ARTIFACT_PATH = FIXTURE_DIR / "visibility_candidate.json"
PRODUCER_PATH = FIXTURE_DIR / "producer_result.json"
HISTORICAL_SCHEMA_PATH = FIXTURE_DIR / "candidate-schema-v5-map-717e30.json"
EXPECTED_PRODUCER_ARTIFACT_PATH = Path("/private/tmp/adamas-v2-case-visibility-producer-gate-20261011-02/execution-01/artifacts/visibility_candidate.json")
EXPECTED_ARTIFACT_SHA256 = "264994e74fcb61fa32bcb62dca415120f5b43f5cedffadb2ce3522ef459c7440"
EXPECTED_PRODUCER_SHA256 = "06f2bad662297cb9a8be50454564f19c011998883fcf2e7de55c039f48740932"
EXPECTED_CAPTURE_HEAD = "3bf40eb672da661a3e56a4a962e43237c6ab51ee"
EXPECTED_MAP_SHA256 = "717e30be4005a7896417068b84155377207712639ef373b76107b6ad85304bc7"
EXPECTED_MANIFEST_SHA256 = "66842ea2bf8dcf8963be3f6c1bc579d808146a270fd53cfc45206d0f9cb911e2"
EXPECTED_CLOSURE_SHA256 = "c6f3ec938bd72fde2a7f7212be2fbd21960426557e4af2fbc17c229ff25208d2"
PIN = {
    "version": "1.21.1",
    "commit": "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef",
    "tree": "730a7bb495489de56f9d9681e2f6fbcf86d64794",
}
HELPER_PATH = ROOT / "tools/candidate/source_closure_candidate_tree/case_when_visibility_validation.py"
WIRE_PATH = ROOT / "tools/candidate/source_closure_candidate_tree/wire.py"
EXPECTED_PRODUCER_SCHEMA = "adamas-v2-held-case-visibility-fixture-producer/v1"
EXPECTED_PROVENANCE = (
    "fresh-parser-and-member-serializer; synthetic-held-fixture-identity; "
    "not-VerifiedView-or-CaptureRunner"
)


def fail(message: str) -> None:
    raise AssertionError(message)


def sha256(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def strict_json(raw: bytes, label: str) -> Any:
    def pairs(items: list[tuple[str, Any]]) -> dict[str, Any]:
        result: dict[str, Any] = {}
        for key, value in items:
            if key in result:
                raise ValueError(f"duplicate {label} key: {key}")
            result[key] = value
        return result

    return json.loads(raw, object_pairs_hook=pairs)


def require_exact_keys(value: Any, expected: set[str], label: str) -> dict[str, Any]:
    if type(value) is not dict or set(value) != expected:
        fail(f"{label} has unknown or missing fields")
    return value


def import_case_helper():
    spec = importlib.util.spec_from_file_location("_case_visibility_validation_reviewed05", HELPER_PATH)
    if spec is None or spec.loader is None:
        fail("private Case visibility helper cannot be loaded")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(spec.name, None)
        raise
    if not callable(getattr(module, "validate_case_visibility_wire", None)):
        fail("public Case visibility helper has no validator entry point")
    if not isinstance(getattr(module, "CaseVisibilityWireError", None), type):
        fail("public Case visibility helper has no typed refusal")
    return module


def import_integrated_wire():
    spec = importlib.util.spec_from_file_location("_case_visibility_integrated_wire", WIRE_PATH)
    if spec is None or spec.loader is None:
        fail("integrated candidate wire module cannot be loaded")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(spec.name, None)
        raise
    if not callable(getattr(module, "validate_artifact_bytes", None)):
        fail("integrated wire has no artifact validator")
    return module


def point_for_offset(
    value: int,
    insertions: list[tuple[int, int]],
    *,
    is_end: bool,
    include_at_end: bool = False,
    include_at_start: bool = False,
) -> int:
    shift = 0
    for position, width in insertions:
        if position < value or (
            position == value
            and (
                (is_end and include_at_end)
                or (not is_end and not include_at_start)
            )
        ):
            shift += width
    return value + shift


def remap_span_fields(
    value: Any,
    insertions: list[tuple[int, int]],
    *,
    slot: int,
    include_start_slots: set[int],
    include_end_slots: set[int],
) -> Any:
    if isinstance(value, dict):
        if (
            type(value.get("start_byte")) is int
            and type(value.get("end_byte")) is int
        ):
            updated = dict(value)
            updated["start_byte"] = point_for_offset(
                value["start_byte"], insertions, is_end=False,
                include_at_start=slot in include_start_slots,
            )
            updated["end_byte"] = point_for_offset(
                value["end_byte"], insertions, is_end=True,
                include_at_end=slot in include_end_slots,
            )
            return updated
        return {
            key: remap_span_fields(
                child, insertions, slot=slot,
                include_start_slots=include_start_slots,
                include_end_slots=include_end_slots,
            )
            for key, child in value.items()
        }
    if isinstance(value, list):
        return [
            remap_span_fields(
                child, insertions, slot=slot,
                include_start_slots=include_start_slots,
                include_end_slots=include_end_slots,
            )
            for child in value
        ]
    return value


def span_arrays(nodes: list[dict[str, Any]]) -> list[tuple[int, int]]:
    result = []
    for row in nodes:
        span = row.get("span")
        if type(span) is not dict or type(span.get("start_byte")) is not int or type(span.get("end_byte")) is not int:
            fail("candidate donor contains a malformed node span")
        result.append((span["start_byte"], span["end_byte"]))
    return result


def parent_tables(child_slots: list[list[int]]) -> tuple[list[int], list[int]]:
    parents = [-1] * len(child_slots)
    parent_slots = [-1] * len(child_slots)
    for parent, children in enumerate(child_slots):
        for position, child in enumerate(children):
            if type(child) is not int or not 0 <= child < len(child_slots):
                fail("synthetic control has an out-of-range child slot")
            if parents[child] != -1:
                fail("synthetic control introduced a shared child")
            parents[child] = parent
            parent_slots[child] = position
    return parents, parent_slots


def assert_postorder_tree(
    nodes: list[dict[str, Any]], child_slots: list[list[int]], spans: list[tuple[int, int]], root: int, source_size: int
) -> None:
    if not (len(nodes) == len(child_slots) == len(spans)) or not 0 <= root < len(nodes):
        fail("synthetic control has inconsistent arena tables")
    parents, _ = parent_tables(child_slots)
    if parents[root] != -1 or any(parents[index] == -1 for index in range(len(nodes)) if index != root):
        fail("synthetic control is not one reachable single-parent tree")
    arena = nodes[root].get("ref", {}).get("arena_ref")
    for index, row in enumerate(nodes):
        if row.get("ref") != {"arena_ref": arena, "slot": index}:
            fail("synthetic control lost postorder refs")
        if not (0 <= spans[index][0] <= spans[index][1] <= source_size):
            fail("synthetic control span escapes its source bytes")
        for child in child_slots[index]:
            if child >= index:
                fail("synthetic control is not postorder")
            if not (spans[index][0] <= spans[child][0] <= spans[child][1] <= spans[index][1]):
                fail("synthetic control child span escapes its parent")


def source_wrapper_wrap(
    source: bytes,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    root: int,
    target: int,
    prefix: bytes,
    suffix: bytes,
) -> tuple[bytes, list[dict[str, Any]], list[list[int]], list[tuple[int, int]], int]:
    start, end = span_arrays(nodes)[target]
    if source[start:start + 4] != b"case" or not start < end:
        fail("source-control falsifier did not select an exact Case opener/span")
    changed_source = source[:start] + prefix + source[start:end] + suffix + source[end:]
    parents, _ = parent_tables(child_slots)
    ancestors: set[int] = set()
    current = parents[target]
    while current >= 0:
        ancestors.add(current)
        current = parents[current]
    insertions = [(start, len(prefix)), (end, len(suffix))]
    changed_nodes = [
        remap_span_fields(
            row,
            insertions,
            slot=slot,
            include_start_slots=ancestors,
            include_end_slots=ancestors,
        )
        for slot, row in enumerate(copy.deepcopy(nodes))
    ]
    changed_spans = span_arrays(changed_nodes)
    assert_postorder_tree(changed_nodes, child_slots, changed_spans, root, len(changed_source))
    return changed_source, changed_nodes, copy.deepcopy(child_slots), changed_spans, root


def source_control_wrap(
    source: bytes, nodes: list[dict[str, Any]], child_slots: list[list[int]],
    root: int, target: int, keyword: bytes,
) -> tuple[bytes, list[dict[str, Any]], list[list[int]], list[tuple[int, int]], int]:
    return source_wrapper_wrap(
        source, nodes, child_slots, root, target, keyword + b" true\n", b"\nend"
    )


def source_insert(
    source: bytes,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    root: int,
    position: int,
    inserted: bytes,
    *,
    include_start_slots: set[int] | None = None,
    include_end_slots: set[int] | None = None,
) -> tuple[bytes, list[dict[str, Any]], list[list[int]], list[tuple[int, int]], int]:
    changed_source = source[:position] + inserted + source[position:]
    insertion = [(position, len(inserted))]
    changed_nodes = [
        remap_span_fields(
            row,
            insertion,
            slot=slot,
            include_start_slots=include_start_slots or set(),
            include_end_slots=include_end_slots or set(),
        )
        for slot, row in enumerate(copy.deepcopy(nodes))
    ]
    changed_spans = span_arrays(changed_nodes)
    assert_postorder_tree(changed_nodes, child_slots, changed_spans, root, len(changed_source))
    return changed_source, changed_nodes, copy.deepcopy(child_slots), changed_spans, root


def ancestor_slots(child_slots: list[list[int]], node: int) -> set[int]:
    parents, _ = parent_tables(child_slots)
    result: set[int] = set()
    current = parents[node]
    while current >= 0:
        result.add(current)
        current = parents[current]
    return result


def exact_number_row(template: dict[str, Any], arena: str, slot: int, start: int, value: str) -> dict[str, Any]:
    if not value.isdecimal() or not value.isascii():
        fail("synthetic arm sibling is not a bounded ASCII decimal literal")
    row = copy.deepcopy(template)
    row["ref"] = {"arena_ref": arena, "slot": slot}
    row["span"] = {"revision_ref": "r0", "start_byte": start, "end_byte": start + len(value)}
    row["value"] = value
    row["integer_literal"] = {
        "kind": "Decimal",
        "raw_spelling": value,
        "value": {"type": "Int64", "decimal": value},
    }
    row["children"] = []
    return row


def multi_statement_when_control(
    source: bytes, nodes: list[dict[str, Any]], child_slots: list[list[int]], root: int,
) -> tuple[bytes, list[dict[str, Any]], list[list[int]], list[tuple[int, int]], int]:
    parents, _ = parent_tables(child_slots)
    nested = next(
        slot for slot, row in enumerate(nodes)
        if row.get("kind") == "Case" and parents[slot] >= 0 and nodes[parents[slot]].get("kind") == "WhenBody"
    )
    body = parents[nested]
    start, _end = span_arrays(nodes)[nested]
    include = ancestor_slots(child_slots, nested)
    changed_source, changed_nodes, changed_children, _spans, changed_root = source_insert(
        source, nodes, child_slots, root, start, b"19\n      ", include_start_slots=include,
    )
    arena = nodes[root]["ref"]["arena_ref"]
    new_slot = len(changed_nodes)
    changed_nodes.append(exact_number_row(nodes[22], arena, new_slot, start, "19"))
    changed_children.append([])
    adjacency = {index: list(children) for index, children in enumerate(changed_children)}
    # The inserted NumberLiteral precedes the original nested Case in source.
    adjacency[body] = [new_slot, *adjacency[body]]
    rebuilt = rebuild_tree(changed_nodes, changed_children, changed_root, adjacency=adjacency)
    assert_postorder_tree(rebuilt[0], rebuilt[1], rebuilt[2], rebuilt[3], len(changed_source))
    return changed_source, *rebuilt


def shift_spans(value: Any, delta: int) -> Any:
    if isinstance(value, dict):
        if type(value.get("start_byte")) is int and type(value.get("end_byte")) is int:
            updated = dict(value)
            updated["start_byte"] += delta
            updated["end_byte"] += delta
            return updated
        return {key: shift_spans(child, delta) for key, child in value.items()}
    if isinstance(value, list):
        return [shift_spans(child, delta) for child in value]
    return value


def multi_statement_else_control(
    source: bytes, nodes: list[dict[str, Any]], child_slots: list[list[int]], root: int,
) -> tuple[bytes, list[dict[str, Any]], list[list[int]], list[tuple[int, int]], int]:
    parents, _ = parent_tables(child_slots)
    outer_case = next(
        slot for slot, row in enumerate(nodes)
        if row.get("kind") == "Case" and any(nodes[child].get("kind") == "ElseArm" for child in child_slots[slot])
        and parents[slot] >= 0 and nodes[parents[slot]].get("kind") == "Expressions"
    )
    else_arm = next(child for child in child_slots[outer_case] if nodes[child].get("kind") == "ElseArm")
    existing_literal = next(child for child in child_slots[else_arm] if nodes[child].get("kind") == "NumberLiteral")
    nested_case = next(
        slot for slot, row in enumerate(nodes)
        if row.get("kind") == "Case" and parents[slot] >= 0 and nodes[parents[slot]].get("kind") == "WhenBody"
    )
    insertion_at = span_arrays(nodes)[existing_literal][1]
    source_case_start, source_case_end = span_arrays(nodes)[nested_case]
    case_bytes = source[source_case_start:source_case_end]
    prefix = b"\n      "
    suffix = b"\n      23"
    include = ancestor_slots(child_slots, else_arm) | {else_arm}
    changed_source, changed_nodes, changed_children, _spans, changed_root = source_insert(
        source, nodes, child_slots, root, insertion_at, prefix + case_bytes + suffix,
        include_end_slots=include,
    )
    clone_start = insertion_at + len(prefix)
    delta = clone_start - source_case_start
    arena = nodes[root]["ref"]["arena_ref"]
    clone_map: dict[int, int] = {}
    cloned_rows: list[dict[str, Any]] = []
    cloned_children: list[list[int]] = []

    def clone(old_slot: int) -> int:
        child_map = [clone(child) for child in child_slots[old_slot]]
        row = shift_spans(copy.deepcopy(nodes[old_slot]), delta)
        new_slot = len(changed_nodes) + len(cloned_rows)
        row["ref"] = {"arena_ref": arena, "slot": new_slot}
        row["children"] = [{"arena_ref": arena, "slot": child} for child in child_map]
        cloned_rows.append(row)
        cloned_children.append(child_map)
        clone_map[old_slot] = new_slot
        return new_slot

    cloned_case = clone(nested_case)
    if clone_map.get(nested_case) != cloned_case:
        fail("synthetic nested Case clone lost its own reference")
    added_literal_slot = len(changed_nodes) + len(cloned_rows)
    new_case_end = clone_start + len(case_bytes)
    cloned_rows.append(exact_number_row(nodes[22], arena, added_literal_slot, new_case_end + len(suffix) - 2, "23"))
    cloned_children.append([])
    changed_nodes.extend(cloned_rows)
    changed_children.extend(cloned_children)
    adjacency = {index: list(children) for index, children in enumerate(changed_children)}
    adjacency[else_arm] = [*adjacency[else_arm], cloned_case, added_literal_slot]
    rebuilt = rebuild_tree(changed_nodes, changed_children, changed_root, adjacency=adjacency)
    assert_postorder_tree(rebuilt[0], rebuilt[1], rebuilt[2], rebuilt[3], len(changed_source))
    return changed_source, *rebuilt


def synthetic_wire_document(
    document: dict[str, Any], source: bytes, nodes: list[dict[str, Any]],
    root: int, label: str,
) -> tuple[bytes, dict[str, Any], dict[str, Any]]:
    source_sha = sha256(source)
    head = hashlib.sha1(b"case-visibility-synthetic-control\0" + label.encode() + b"\0" + source_sha.encode()).hexdigest()
    member = {"order": 0, "path": FIXTURE_REL, "bytes": len(source), "sha256": source_sha}
    manifest_material = (
        "adamas-v2-held-case-visibility-fixture-manifest/v1\n"
        + head + "\n" + EXPECTED_MAP_SHA256 + "\n"
        + PIN["version"] + "\n" + PIN["commit"] + "\n" + PIN["tree"] + "\n"
        + FIXTURE_REL + "\0" + str(len(source)) + "\0" + source_sha + "\n"
    ).encode("utf-8")
    manifest_sha = sha256(manifest_material)
    closure_material = (
        "adamas-v2-held-case-visibility-fixture-closure/v1\n"
        + manifest_sha + "\n" + FIXTURE_REL + "\0" + source_sha + "\n"
    ).encode("utf-8")
    closure_sha = sha256(closure_material)
    synthetic = copy.deepcopy(document)
    synthetic["member"] = member
    synthetic["capture"] = {
        "manifest_sha256": manifest_sha,
        "closure_sha256": closure_sha,
        "head": head,
        "pin": dict(PIN),
        "schema_sha256": EXPECTED_MAP_SHA256,
        "candidate_schema_id": "adamas-v2-candidate-syntax-graph/v5",
        "candidate_schema_version": 5,
    }
    synthetic["source_unit"] = {
        "workspace_id": "adamas-v2-source-closure",
        "uri": f"source-closure://{manifest_sha}/{FIXTURE_REL}",
        "resolution_root_id": f"closure:{closure_sha}",
    }
    synthetic["tree"]["nodes"] = copy.deepcopy(nodes)
    arena = nodes[root]["ref"]["arena_ref"]
    synthetic["tree"]["arena_ref"] = arena
    synthetic["tree"]["root"] = {"arena_ref": arena, "slot": root}
    synthetic["tree"]["allocated_node_count"] = len(nodes)
    synthetic["parse"] = {"status": "Complete", "issue": None}
    synthetic["projection"] = {"status": "Complete", "issue": None}
    return (
        json.dumps(synthetic, sort_keys=True, separators=(",", ":")).encode("utf-8"),
        member,
        synthetic["capture"],
    )


def validate_synthetic_wire(
    wire: Any, schema: dict[str, Any], document: dict[str, Any], source: bytes,
    nodes: list[dict[str, Any]], root: int, label: str,
) -> tuple[str, str | None]:
    raw, member, capture = synthetic_wire_document(document, source, nodes, root, label)
    try:
        checked = wire.validate_artifact_bytes(
            raw,
            expected_sha256=sha256(raw),
            expected_member=member,
            capture=capture,
            schema=schema,
            source_bytes=source,
            candidate_schema_id=wire.CANDIDATE_SCHEMA_ID_V5,
        )
    except wire.CandidateWireError as error:
        return "wire-refused", str(error)
    if checked["parse"] != {"status": "Complete", "issue": None}:
        fail(f"strict wire changed the synthetic Complete parse status for {label}")
    if checked["projection"] != {"status": "Complete", "issue": None} or checked["tree"] is None:
        fail(f"strict wire produced a partial tree for synthetic {label}")
    return "wire-accepted", None


def rebuild_tree(
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    root: int,
    *,
    adjacency: dict[int, list[int]] | None = None,
    kind_overrides: dict[int, str] | None = None,
) -> tuple[list[dict[str, Any]], list[list[int]], list[tuple[int, int]], int]:
    adjacency = adjacency or {index: list(children) for index, children in enumerate(child_slots)}
    kind_overrides = kind_overrides or {}
    new_nodes: list[dict[str, Any]] = []
    new_children: list[list[int]] = []
    new_spans: list[tuple[int, int]] = []
    remapped: dict[int, int] = {}
    active: set[int] = set()

    def visit(old_slot: int) -> int:
        if old_slot in active:
            fail("synthetic control introduced a cycle")
        if old_slot in remapped:
            fail("synthetic control would create a shared child")
        active.add(old_slot)
        child_map = [visit(child) for child in adjacency[old_slot]]
        active.remove(old_slot)
        new_slot = len(new_nodes)
        row = copy.deepcopy(nodes[old_slot])
        arena = row["ref"]["arena_ref"]
        row["ref"] = {"arena_ref": arena, "slot": new_slot}
        row["kind"] = kind_overrides.get(old_slot, row["kind"])
        row["children"] = [{"arena_ref": arena, "slot": child} for child in child_map]
        new_nodes.append(row)
        new_children.append(child_map)
        new_spans.append((row["span"]["start_byte"], row["span"]["end_byte"]))
        remapped[old_slot] = new_slot
        return new_slot

    new_root = visit(root)
    assert_postorder_tree(new_nodes, new_children, new_spans, new_root, max(span[1] for span in new_spans))
    return new_nodes, new_children, new_spans, new_root


def cross_arm_reparent(
    nodes: list[dict[str, Any]], child_slots: list[list[int]], root: int, source_size: int,
) -> tuple[list[dict[str, Any]], list[list[int]], list[tuple[int, int]], int]:
    """Move the nested Case into the owning outer Case's else arm without changing it.

    The destination arm is widened only enough to contain the moved nested Case; every
    node remains reachable, single-parent, postorder, and source-bounded. This
    is a candidate-owner falsifier, not a source-authored tree.
    """
    parents, _ = parent_tables(child_slots)
    private_wrapper = next(
        slot for slot, row in enumerate(nodes)
        if row.get("kind") == "VisibilityModifier" and row.get("visibility") == "Private"
    )
    method = child_slots[private_wrapper][0]
    nested_case = -1
    outer_case = -1
    for candidate, row in enumerate(nodes):
        if row.get("kind") != "Case":
            continue
        body = parents[candidate]
        if body < 0 or nodes[body].get("kind") != "WhenBody":
            continue
        arm = parents[body]
        if arm < 0 or nodes[arm].get("kind") != "WhenArm":
            continue
        owner_case = parents[arm]
        if owner_case < 0 or nodes[owner_case].get("kind") != "Case":
            continue
        owner_method = parents[parents[parents[owner_case]]]
        if owner_method == method:
            nested_case = candidate
            outer_case = owner_case
            break
    if nested_case < 0 or outer_case < 0:
        fail("cross-arm falsifier did not identify a nested Case under the visibility MethodDef")
    else_arm = next(
        child for child in child_slots[outer_case]
        if nodes[child].get("kind") == "ElseArm"
    )
    old_parent = parents[nested_case]
    if old_parent < 0 or nodes[old_parent].get("kind") != "WhenBody":
        fail("cross-arm falsifier did not find the nested Case's original WhenBody")
    adjacency = {index: list(items) for index, items in enumerate(child_slots)}
    adjacency[old_parent] = [child for child in adjacency[old_parent] if child != nested_case]
    adjacency[else_arm] = sorted(
        [*adjacency[else_arm], nested_case], key=lambda child: nodes[child]["span"]["start_byte"]
    )
    start = min(nodes[else_arm]["span"]["start_byte"], nodes[nested_case]["span"]["start_byte"])
    end = max(nodes[else_arm]["span"]["end_byte"], nodes[nested_case]["span"]["end_byte"])
    mutated = copy.deepcopy(nodes)
    mutated[else_arm]["span"]["start_byte"] = start
    mutated[else_arm]["span"]["end_byte"] = end
    rebuilt = rebuild_tree(mutated, child_slots, root, adjacency=adjacency)
    assert_postorder_tree(rebuilt[0], rebuilt[1], rebuilt[2], rebuilt[3], source_size)
    return rebuilt


def helper_inputs(document: dict[str, Any]) -> tuple[list[dict[str, Any]], list[list[int]], list[tuple[int, int]], int]:
    tree = document["tree"]
    nodes = copy.deepcopy(tree["nodes"])
    child_slots = [[child["slot"] for child in row["children"]] for row in nodes]
    root = tree["root"]["slot"]
    spans = span_arrays(nodes)
    assert_postorder_tree(nodes, child_slots, spans, root, max(span[1] for span in spans))
    return nodes, child_slots, spans, root


def invoke_helper(helper: Any, nodes: list[dict[str, Any]], children: list[list[int]], spans: list[tuple[int, int]], source: bytes) -> None:
    helper.validate_case_visibility_wire(nodes, children, spans, source)


def require_refusal(label: str, helper: Any, values: tuple[bytes, list[dict[str, Any]], list[list[int]], list[tuple[int, int]], int]) -> None:
    source, nodes, children, spans, _root = values
    try:
        invoke_helper(helper, nodes, children, spans, source)
    except helper.CaseVisibilityWireError:
        return
    fail(f"source-authorship falsifier was accepted: {label}")


def control_mode(helper: Any, values: tuple[bytes, list[dict[str, Any]], list[list[int]], list[tuple[int, int]], int], mode: str, label: str) -> bool:
    source, nodes, children, spans, _root = values
    try:
        invoke_helper(helper, nodes, children, spans, source)
    except helper.CaseVisibilityWireError:
        if mode == "expect-red":
            return False
        return False
    if mode == "expect-green":
        fail(f"flattened source {label} control was accepted")
    return True


def check_controls(
    helper: Any, wire: Any, schema: dict[str, Any], document: dict[str, Any],
    nodes: list[dict[str, Any]], children: list[list[int]], spans: list[tuple[int, int]],
    root: int, source: bytes, mode: str,
) -> int:
    parents, _parent_slots = parent_tables(children)
    cases = [slot for slot, row in enumerate(nodes) if row.get("kind") == "Case"]
    direct_protected = []
    for slot in cases:
        body = parents[slot]
        if body < 0 or nodes[body].get("kind") != "MethodBody":
            continue
        method = parents[body]
        if method < 0 or nodes[method].get("kind") != "MethodDef":
            continue
        wrapper = parents[method]
        if (
            wrapper >= 0
            and nodes[wrapper].get("kind") == "VisibilityModifier"
            and nodes[wrapper].get("visibility") == "Protected"
            and children[wrapper] == [method]
        ):
            direct_protected.append(slot)
    nested_private = [slot for slot in cases if parents[slot] >= 0 and nodes[parents[slot]].get("kind") == "WhenBody"]
    if len(cases) != 3 or len(direct_protected) != 1 or len(nested_private) != 1:
        fail("held fixture no longer has the reviewed direct and nested Case witness shape")

    # Both controls are source-complete, same-method Case constructs.  The
    # candidate keeps a valid postorder tree but omits the source If/Unless
    # wrapper and flattens the Case into its previous parent.
    direct_if = source_control_wrap(source, nodes, children, root, direct_protected[0], b"if")
    nested_unless = source_control_wrap(source, nodes, children, root, nested_private[0], b"unless")
    flattened = {
        "direct-if-under-method-body": control_mode(helper, direct_if, mode, "direct-if-under-method-body"),
        "nested-unless-under-case-arm": control_mode(helper, nested_unless, mode, "nested-unless-under-case-arm"),
    }
    extra_wrappers = {
        "while-wrapper": source_wrapper_wrap(source, nodes, children, root, direct_protected[0], b"while true\n", b"\nend"),
        "do-block-wrapper": source_wrapper_wrap(source, nodes, children, root, direct_protected[0], b"worker do\n", b"\nend"),
        "brace-block-wrapper": source_wrapper_wrap(source, nodes, children, root, direct_protected[0], b"worker {\n", b"\n}"),
    }
    for name, wrapped in extra_wrappers.items():
        flattened[name] = control_mode(helper, wrapped, mode, name)
    accepted = [name for name, result in flattened.items() if result]
    if mode == "expect-red":
        if not accepted:
            fail("RED mode did not reproduce a flattened source-control acceptance")
        print("RED OBSERVED: source-authored If/Unless ancestry was flattened by the candidate: " + ",".join(accepted))
        return 0

    # A Complete wire also binds the nominal owner's exact PathSegment
    # spelling and geometry to source bytes. Keep this on the Case visibility
    # route; generic Path validation is deliberately out of scope here.
    owner_slots = [slot for slot, row in enumerate(nodes) if row.get("kind") == "ClassDef"]
    if len(owner_slots) != 1:
        fail(f"held owner-identity control ClassDef count is {len(owner_slots)}")
    owner_slot = owner_slots[0]
    owner_paths = [child for child in children[owner_slot] if nodes[child].get("kind") == "Path"]
    if len(owner_paths) != 1:
        fail(f"held owner-identity control Path count is {len(owner_paths)}")
    owner_path = owner_paths[0]
    owner_segments = children[owner_path]
    if len(owner_segments) != 1 or nodes[owner_segments[0]].get("kind") != "PathSegment":
        fail("held owner-identity control no longer has one ClassDef PathSegment")
    owner_segment = owner_segments[0]
    original_owner_name = nodes[owner_segment].get("name")
    forged_owner_name = "ForgedOwnerIdentity"
    if type(original_owner_name) is not str or len(original_owner_name.encode("utf-8")) != len(forged_owner_name):
        fail("held owner-identity same-width name mutation is not available")
    forged_name_nodes = copy.deepcopy(nodes)
    forged_name_nodes[owner_segment]["name"] = forged_owner_name
    forged_name_status, forged_name_reason = validate_synthetic_wire(
        wire, schema, document, source, forged_name_nodes, root,
        "same-source-owner-name-mutation",
    )
    if forged_name_status != "wire-refused":
        fail(f"strict wire accepted same-source forged owner name: {forged_name_reason}")
    try:
        invoke_helper(helper, forged_name_nodes, children, span_arrays(forged_name_nodes), source)
    except helper.CaseVisibilityWireError:
        pass
    else:
        fail("Case owner helper accepted same-source forged owner name")

    forged_geometry_nodes = copy.deepcopy(nodes)
    forged_geometry_nodes[owner_segment]["span"]["start_byte"] += 1
    forged_geometry_status, forged_geometry_reason = validate_synthetic_wire(
        wire, schema, document, source, forged_geometry_nodes, root,
        "same-source-owner-path-geometry-mutation",
    )
    if forged_geometry_status != "wire-refused":
        fail(f"strict wire accepted forged owner PathSegment geometry: {forged_geometry_reason}")
    try:
        invoke_helper(helper, forged_geometry_nodes, children, span_arrays(forged_geometry_nodes), source)
    except helper.CaseVisibilityWireError:
        pass
    else:
        fail("Case owner helper accepted forged owner PathSegment geometry")

    # Strict wire and the Case-specific owner guard are separate layers. The
    # original donor has already passed strict wire above. Each modified source
    # receives a fresh test-only held-fixture identity; if wire accepts it, the
    # private owner helper must still reject the flattened Case route.
    wire_outcomes: list[str] = []
    for label, values in (
        ("direct-if-under-method-body", direct_if),
        ("nested-unless-under-case-arm", nested_unless),
    ):
        changed_source, changed_nodes, changed_children, changed_spans, changed_root = values
        status, reason = validate_synthetic_wire(
            wire, schema, document, changed_source, changed_nodes, changed_root,
            "flattened-control-" + label,
        )
        if status == "wire-refused":
            wire_outcomes.append(f"{label}:strict-wire-refused:{reason}")
            continue
        try:
            invoke_helper(helper, changed_nodes, changed_children, changed_spans, changed_source)
        except helper.CaseVisibilityWireError as error:
            wire_outcomes.append(f"{label}:wire-accepted/helper-refused:{error}")
        else:
            fail(f"Case owner helper accepted a strict-wire Complete flattened control: {label}")

    # Source-authorship omissions and reparenting retain valid arena topology;
    # each failure is attributable to ownership rather than a malformed ref.
    adjacency = {index: list(children[index]) for index in range(len(nodes))}
    private_wrapper = next(
        slot for slot, row in enumerate(nodes)
        if row.get("kind") == "VisibilityModifier" and row.get("visibility") == "Private"
    )
    private_method = children[private_wrapper][0]
    nominal_body = parents[private_wrapper]
    flattened_adjacency = {index: list(items) for index, items in adjacency.items()}
    flattened_adjacency[nominal_body] = [
        private_method if child == private_wrapper else child
        for child in flattened_adjacency[nominal_body]
    ]
    no_wrapper_tree = rebuild_tree(nodes, children, root, adjacency=flattened_adjacency)
    require_refusal("visibility wrapper omitted", helper, (source, *no_wrapper_tree[:3], no_wrapper_tree[3]))

    # A preceding source member absent from the candidate must not be erased
    # by the wrapper omission.  The byte insertion is after the class header;
    # candidate spans are shifted while the omitted member remains absent.
    header = b"class VisibilityCaseProbe\n"
    header_at = source.find(header)
    if header_at < 0:
        fail("held fixture class header changed")
    with_prior_source = source_insert(
        source, nodes, children, root, header_at + len(header), b"  VALUE = 7\n"
    )
    prior_source, prior_nodes, prior_children, _prior_spans, prior_root = with_prior_source
    prior_parents, _ = parent_tables(prior_children)
    prior_adjacency = {index: list(items) for index, items in enumerate(prior_children)}
    prior_private_wrapper = next(
        slot for slot, row in enumerate(prior_nodes)
        if row.get("kind") == "VisibilityModifier" and row.get("visibility") == "Private"
    )
    prior_private_method = prior_children[prior_private_wrapper][0]
    prior_nominal_body = prior_parents[prior_private_wrapper]
    prior_adjacency[prior_nominal_body] = [
        prior_private_method if child == prior_private_wrapper else child
        for child in prior_adjacency[prior_nominal_body]
    ]
    prior_omitted_tree = rebuild_tree(
        prior_nodes, prior_children, prior_root, adjacency=prior_adjacency
    )
    require_refusal(
        "wrapper and preceding source member omitted",
        helper,
        (prior_source, *prior_omitted_tree[:3], prior_omitted_tree[3]),
    )

    # Reverse source coverage rejects omission of the source Case subtree while
    # leaving the sibling literal and its MethodBody/Expressions topology intact.
    private_outer_case = next(
        slot for slot in cases
        if nodes[parents[slot]].get("kind") == "Expressions"
        and parents[parents[slot]] >= 0
        and nodes[parents[parents[slot]]].get("kind") == "MethodBody"
        and parents[parents[parents[slot]]] == private_method
    )
    omission_adjacency = {index: list(items) for index, items in adjacency.items()}
    omission_adjacency[parents[private_outer_case]] = [
        child for child in omission_adjacency[parents[private_outer_case]] if child != private_outer_case
    ]
    omitted_case_tree = rebuild_tree(nodes, children, root, adjacency=omission_adjacency)
    require_refusal("authored Case subtree omitted", helper, (source, *omitted_case_tree[:3], omitted_case_tree[3]))

    # Reparent the nested Case from its authored `when` body into the sibling
    # `else` arm, retaining its source span and valid single-parent postorder
    # topology. This asserts only helper-level cross-arm refusal, not a specific
    # source-arm diagnostic; the original WhenBody becomes empty.
    cross_arm_tree = cross_arm_reparent(nodes, children, root, len(source))
    require_refusal("helper-level nested Case cross-arm boundary refusal", helper,
                    (source, *cross_arm_tree[:3], cross_arm_tree[3]))

    # Source nested nominal ancestry is deliberately richer than the candidate
    # ClassDef chain.  Only byte geometry changes; the candidate remains a
    # reachable postorder one-root tree.
    outer_source = b"module SyntheticOuter\n" + source + b"\nend\n"
    outer_nodes = copy.deepcopy(nodes)
    prefix_len = len(b"module SyntheticOuter\n")
    for row in outer_nodes:
        row_copy = remap_span_fields(
            row,
            [(0, prefix_len)],
            slot=0,
            include_start_slots=set(),
            include_end_slots=set(),
        )
        row.clear()
        row.update(row_copy)
    outer_spans = span_arrays(outer_nodes)
    assert_postorder_tree(outer_nodes, children, outer_spans, root, len(outer_source))
    require_refusal("source adds an enclosing nominal frame absent from the candidate", helper,
                    (outer_source, outer_nodes, copy.deepcopy(children), outer_spans, root))

    # A source visibility self method with Case is forbidden even when the
    # candidate omits that entire method subtree (and thus its receiver/Case).
    def_text = b"private def private_choose"
    def_at = source.find(def_text)
    if def_at < 0:
        fail("private fixture method anchor changed")
    insertion_at = def_at + len(b"private def ")
    self_source = source_insert(source, nodes, children, root, insertion_at, b"self.")
    self_adjacency = {index: list(items) for index, items in enumerate(children)}
    self_adjacency[nominal_body] = [
        child for child in self_adjacency[nominal_body] if child != private_wrapper
    ]
    # Rebuild from the source-shifted rows so every retained candidate span
    # still identifies the exact original construct after inserting `self.`.
    no_self_candidate = rebuild_tree(
        self_source[1], self_source[2], root, adjacency=self_adjacency
    )
    assert_postorder_tree(no_self_candidate[0], no_self_candidate[1], no_self_candidate[2], no_self_candidate[3], len(self_source[0]))
    require_refusal("source private def self Case with candidate method/receiver/wrapper omitted", helper,
                    (self_source[0], no_self_candidate[0], no_self_candidate[1], no_self_candidate[2], no_self_candidate[3]))

    # An incomplete source is not evidence for an empty owner index.
    final_end = source.rfind(b"end")
    if final_end < 0:
        fail("held fixture has no final nominal end token")
    truncated = source[:final_end + 1]  # retain only the first byte of the final `end`
    require_refusal(
        "source truncated inside final nominal end (candidate spans may now extend past EOF)",
        helper,
        (truncated, nodes, copy.deepcopy(children), spans, root),
    )

    # Source/parser evidence admits multiple direct statements in a Case arm.
    # These two controls are synthetic full-wire graphs, not Parser output.
    # Their purpose is to keep the owner helper aligned with CaseParser's
    # child-list shape and its exact source spans/order.
    for label, values in (
        ("when-arm-case-after-preceding-sibling", multi_statement_when_control(source, nodes, children, root)),
        ("else-arm-case-between-siblings", multi_statement_else_control(source, nodes, children, root)),
    ):
        positive_source, positive_nodes, positive_children, positive_spans, positive_root = values
        status, reason = validate_synthetic_wire(
            wire, schema, document, positive_source, positive_nodes, positive_root,
            "multi-statement-" + label,
        )
        if status != "wire-accepted":
            fail(f"strict wire rejected the bounded synthetic multi-statement {label}: {reason}")
        try:
            invoke_helper(helper, positive_nodes, positive_children, positive_spans, positive_source)
        except helper.CaseVisibilityWireError as error:
            fail(f"Case owner helper rejected the multi-statement {label}: {error}")
    print("STRICT-WIRE CONTROL OUTCOMES: " + "; ".join(wire_outcomes))
    return 0


def load_positive(helper: Any):
    source_path = ROOT / FIXTURE_REL
    source_bytes = source_path.read_bytes()
    if len(source_bytes) != FIXTURE_BYTES or sha256(source_bytes) != FIXTURE_SHA256:
        fail("held Case visibility fixture bytes changed")
    producer_bytes = PRODUCER_PATH.read_bytes()
    if sha256(producer_bytes) != EXPECTED_PRODUCER_SHA256:
        fail("held-fixture producer receipt changed")
    producer = strict_json(producer_bytes, "producer receipt")
    require_exact_keys(
        producer,
        {
            "schema", "provenance", "head", "candidate_schema_id",
            "candidate_schema_version", "candidate_schema_sha256",
            "manifest_sha256", "closure_sha256", "member",
        },
        "held-fixture producer receipt",
    )
    if (
        producer["schema"] != EXPECTED_PRODUCER_SCHEMA
        or producer["provenance"] != EXPECTED_PROVENANCE
        or producer["head"] != EXPECTED_CAPTURE_HEAD
        or producer["candidate_schema_id"] != "adamas-v2-candidate-syntax-graph/v5"
        or producer["candidate_schema_version"] != 5
        or producer["candidate_schema_sha256"] != EXPECTED_MAP_SHA256
        or producer["manifest_sha256"] != EXPECTED_MANIFEST_SHA256
        or producer["closure_sha256"] != EXPECTED_CLOSURE_SHA256
    ):
        fail("held-fixture producer receipt identity differs from reviewed bindings")
    producer_member = require_exact_keys(
        producer["member"],
        {"order", "path", "source_bytes", "source_sha256", "parse_status", "projection_status", "artifact", "artifact_sha256"},
        "held-fixture producer member",
    )
    if (
        producer_member["order"] != 0
        or producer_member["path"] != FIXTURE_REL
        or producer_member["source_bytes"] != FIXTURE_BYTES
        or producer_member["source_sha256"] != FIXTURE_SHA256
        or producer_member["parse_status"] != "Complete"
        or producer_member["projection_status"] != "Complete"
        or producer_member["artifact"] != str(EXPECTED_PRODUCER_ARTIFACT_PATH)
        or producer_member["artifact_sha256"] != EXPECTED_ARTIFACT_SHA256
    ):
        fail("held-fixture producer member binding changed")

    artifact_bytes = ARTIFACT_PATH.read_bytes()
    artifact_sha256 = sha256(artifact_bytes)
    if artifact_sha256 != EXPECTED_ARTIFACT_SHA256:
        fail("held-fixture Parser/MemberSerializer artifact changed")

    # This raw map is the held artifact's historical V5 authority. It is not
    # the live current map, which has an independent loader/source-anchor gate.
    schema_bytes = HISTORICAL_SCHEMA_PATH.read_bytes()
    map_sha256 = sha256(schema_bytes)
    if map_sha256 != EXPECTED_MAP_SHA256:
        fail("historical V5 map fixture differs from the held producer epoch")
    schema = strict_json(schema_bytes, "historical V5 schema map")
    if (
        type(schema) is not dict
        or schema.get("schema_id") != "adamas-v2-candidate-syntax-graph/v5"
        or type(schema.get("version")) is not int
        or schema.get("version") != 5
    ):
        fail("historical V5 map identity differs")
    wire = import_integrated_wire()

    manifest_material = (
        "adamas-v2-held-case-visibility-fixture-manifest/v1\n"
        + EXPECTED_CAPTURE_HEAD + "\n" + map_sha256 + "\n"
        + PIN["version"] + "\n" + PIN["commit"] + "\n" + PIN["tree"] + "\n"
        + FIXTURE_REL + "\0" + str(FIXTURE_BYTES) + "\0" + FIXTURE_SHA256 + "\n"
    ).encode("utf-8")
    manifest_sha256 = sha256(manifest_material)
    closure_material = (
        "adamas-v2-held-case-visibility-fixture-closure/v1\n"
        + manifest_sha256 + "\n" + FIXTURE_REL + "\0" + FIXTURE_SHA256 + "\n"
    ).encode("utf-8")
    closure_sha256 = sha256(closure_material)
    if manifest_sha256 != EXPECTED_MANIFEST_SHA256 or closure_sha256 != EXPECTED_CLOSURE_SHA256:
        fail("held-fixture identity differs from the producer's reviewed capture binding")

    capture = {
        "manifest_sha256": manifest_sha256,
        "closure_sha256": closure_sha256,
        "head": EXPECTED_CAPTURE_HEAD,
        "pin": dict(PIN),
        "schema_sha256": map_sha256,
        "candidate_schema_id": wire.CANDIDATE_SCHEMA_ID_V5,
        "candidate_schema_version": 5,
    }
    expected_member = {
        "order": 0, "path": FIXTURE_REL, "bytes": FIXTURE_BYTES, "sha256": FIXTURE_SHA256,
    }
    document = wire.validate_artifact_bytes(
        artifact_bytes,
        expected_sha256=artifact_sha256,
        expected_member=expected_member,
        capture=capture,
        schema=schema,
        source_bytes=source_bytes,
        candidate_schema_id=wire.CANDIDATE_SCHEMA_ID_V5,
    )
    if document["parse"]["status"] != "Complete" or document["projection"]["status"] != "Complete":
        fail("strict wire validation did not preserve Complete candidate statuses")
    nodes, children, spans, root = helper_inputs(document)
    invoke_helper(helper, nodes, children, spans, source_bytes)
    if document["candidate"] != "AdamasV2":
        fail("held-fixture candidate discriminator changed")
    return source_bytes, nodes, children, spans, root, document, artifact_sha256, map_sha256, schema, wire


def main() -> int:
    try:
        helper = import_case_helper()
        source, nodes, children, spans, root, document, artifact_sha, map_sha, schema, wire = load_positive(helper)
        check_controls(helper, wire, schema, document, nodes, children, spans, root, source, "expect-green")
        print(
            "PASS: Case visibility source-owner falsifiers "
            f"(held artifact={artifact_sha}, map={map_sha}; synthetic mutations only)"
        )
        return 0
    except (OSError, ValueError, KeyError, TypeError, json.JSONDecodeError, AssertionError) as error:
        print(f"FAIL: {type(error).__name__}: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
