#!/usr/bin/env python3
"""Check assignment-RHS If projection and source-authenticated strict wire guards.

Pin parity is reported only for the two retained nominal fixtures. Strict-wire
mutants and the legacy/postfix controls use synthetic caller-bound envelopes;
they are guard evidence, not Pin provenance or parser parity.
"""
from __future__ import annotations

import argparse
import copy
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import sys
import tempfile
import time
import traceback
from typing import Any, Callable

REPOSITORY = Path(__file__).resolve().parents[2]
FIXTURE_ROOT = REPOSITORY / "spec/frontend/fixtures/parser_source_span_assignment_rhs_if"
PIN_ROOT_DEFAULT = REPOSITORY / "spec/frontend/fixtures/parser_source_span_full_file"
SCHEMA_PATH = REPOSITORY / "tools/candidate/source_closure_candidate_schema_v4.json"
MIXED_SOURCE = FIXTURE_ROOT / "mixed_with_elsif.cr"
EXPECTED_MIXED_SHA256 = "9f227fe40f3b5c8915554cbba61e6a180826c438d8e7a8528a940950fa9980f1"
PIN_CASES = {
    "nested_class": {
        "source": FIXTURE_ROOT / "nested_class.cr",
        "capture_name": "assignment_rhs_if_nested_class.json",
        "source_sha256": "bc38b73578e947f424b06861ede925fa230c15dd46ff73555b85185a866d8d43",
        "capture_sha256": "1077124176ad6c62d4bd9972dd9a1f9a34ab228e7fd5f50a41a21173e1f865d4",
        "root_kind": "Crystal::ClassDef",
        "pin_nodes": 20,
    },
    "module_single": {
        "source": FIXTURE_ROOT / "module_single.cr",
        "capture_name": "assignment_rhs_if_module_single.json",
        "source_sha256": "c23405bc6d66c1f79494579bcbef88c1a52275dda6c7a433f48c9d7291709a62",
        "capture_sha256": "62dfe744ee0c72e05c380a1c13f557e5ad1d1ff8887de369eb5ad6478dcbe810",
        "root_kind": "Crystal::ModuleDef",
        "pin_nodes": 13,
    },
}
POSTFIX_SOURCE = FIXTURE_ROOT / "postfix_compatibility.cr"
LEGACY_SOURCE = FIXTURE_ROOT / "legacy_root_compatibility.cr"
EXPECTED_POSTFIX_SHA256 = "b27e8b462d329e77244ad5c6fbee38acdb754f20cc8187108cc6385421978f8c"
EXPECTED_LEGACY_SHA256 = "1233b352126597773247be06d372d82e6d520950d61069f1d1bf7ed36cb9f849"
SELECTOR = "assignment-rhs-if-v1"
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"
MAX_INPUT_BYTES = 64 * 1024 * 1024


class CheckError(RuntimeError):
    pass


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def read_regular(path: Path, limit: int = MAX_INPUT_BYTES) -> bytes:
    if path.is_symlink() or not path.is_file():
        raise CheckError(f"required input is not a regular non-symlink file: {path}")
    size = path.stat().st_size
    if size < 0 or size > limit:
        raise CheckError(f"input exceeds byte cap: {path}")
    raw = path.read_bytes()
    if len(raw) != size:
        raise CheckError(f"input changed while reading: {path}")
    return raw


def load_module(name: str, path: Path) -> Any:
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise CheckError(f"cannot load repository module: {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


def json_bytes(value: Any) -> bytes:
    return (json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False) + "\n").encode("utf-8")


def write_once(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL
    fd = os.open(path, flags, 0o600)
    with os.fdopen(fd, "wb") as stream:
        stream.write(data)
        stream.flush()
        os.fsync(stream.fileno())


def input_roster(candidate_root: Path, pin_root: Path, extras: list[Path], checker: Path) -> dict[str, str]:
    paths: set[Path] = {checker, SCHEMA_PATH}
    for base in (REPOSITORY / "src", REPOSITORY / "tools/candidate"):
        for path in base.rglob("*"):
            if path.is_file() and not path.is_symlink() and path.suffix in {".cr", ".py", ".json"}:
                paths.add(path)
    for item in PIN_CASES.values():
        paths.add(item["source"])
        paths.add(pin_root / item["capture_name"])
    paths.add(MIXED_SOURCE)
    for path in (POSTFIX_SOURCE, LEGACY_SOURCE):
        if path.exists():
            paths.add(path)
    paths.update(extras)
    for name in (*PIN_CASES, "postfix_compatibility", "legacy_root_compatibility", "mixed_with_elsif"):
        paths.add(candidate_root / name / "candidate-wire.json")
    roster: dict[str, str] = {}
    for path in sorted(paths, key=lambda p: str(p)):
        raw = read_regular(path)
        roster[str(path.relative_to(REPOSITORY)) if path.is_relative_to(REPOSITORY) else str(path)] = sha256(raw)
    return roster


def span_dict(raw: Any) -> dict[str, Any] | None:
    if raw is None:
        return None
    if isinstance(raw, dict):
        return raw
    if isinstance(raw, (list, tuple)) and len(raw) == 2:
        return {"revision_ref": "r0", "start_byte": raw[0], "end_byte": raw[1]}
    raise CheckError(f"unsupported source span encoding: {raw!r}")


def wire_tree(raw_root: dict[str, Any], source_bytes: bytes, wire: Any) -> dict[str, Any]:
    """Convert the serializer's recursive AST to the closed v4 postorder arena."""
    rows: list[dict[str, Any]] = []
    object_slots: dict[int, int] = {}

    def emit(node: dict[str, Any]) -> int:
        children = node.get("children", [])
        if not isinstance(children, list):
            raise CheckError("candidate node children must be an array")
        child_slots = [emit(child) for child in children]
        if id(node) in object_slots:
            raise CheckError("candidate recursive tree unexpectedly shares node objects")
        slot = len(rows)
        object_slots[id(node)] = slot
        raw_span = span_dict(node.get("span"))
        if raw_span is None:
            raise CheckError(f"candidate node lacks a span: {node.get('kind')}")
        rows.append({
            "ref": {"arena_ref": "a0", "slot": slot},
            "kind": node.get("kind"),
            "span": raw_span,
            "children": [{"arena_ref": "a0", "slot": child} for child in child_slots],
            "name": node.get("name"),
            "value": node.get("value"),
            "call_form": node.get("call_form"),
            "name_span": span_dict(node.get("name_span")),
            "path_is_absolute": node.get("path_is_absolute", False),
            "is_struct": node.get("is_struct", False),
            "is_abstract": node.get("is_abstract", False),
            "visibility": node.get("visibility"),
            "end_span": span_dict(node.get("end_span")),
            "integer_literal": wire_literal(node.get("integer_literal")),
            "block_parameters": [
                {"name": param.get("name"), "name_span": span_dict(param.get("name_span"))}
                for param in node.get("block_parameters", [])
            ],
            "header_span": span_dict(node.get("header_span")),
        })
        return slot

    root_slot = emit(raw_root)
    return {
        "revision_ref": "r0",
        "arena_ref": "a0",
        "root": {"arena_ref": "a0", "slot": root_slot},
        "allocated_node_count": len(rows),
        "nodes": rows,
    }


def wire_literal(value: Any) -> Any:
    if value is None:
        return None
    if not isinstance(value, dict):
        raise CheckError("candidate integer_literal must be an object")
    kind = value.get("kind")
    raw_value = value.get("value")
    numeric_type = "UInt64" if kind == "DecimalUInt64" else "Int64"
    return {
        "kind": kind,
        "raw_spelling": value.get("raw_spelling"),
        "value": {"type": numeric_type, "decimal": str(raw_value)},
    }


def get_candidate(candidate_root: Path, fixture: str) -> tuple[Path, dict[str, Any], bytes]:
    path = candidate_root / fixture / "candidate-wire.json"
    raw = read_regular(path)
    try:
        doc = json.loads(raw)
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise CheckError(f"invalid candidate serializer JSON for {fixture}: {exc}") from exc
    if doc.get("schema") != 1 or doc.get("candidate") != "AdamasV2":
        raise CheckError(f"unexpected candidate serializer envelope for {fixture}")
    cases = doc.get("cases")
    if not isinstance(cases, list) or len(cases) != 1:
        raise CheckError(f"candidate serializer must return one case for {fixture}")
    case = cases[0]
    if case.get("name") != "source-span" or case.get("status") != "Complete":
        raise CheckError(f"candidate serializer did not complete source-span for {fixture}")
    tree = case.get("tree")
    if not isinstance(tree, dict) or not isinstance(tree.get("root"), dict):
        raise CheckError(f"candidate serializer lacks recursive tree for {fixture}")
    return path, doc, raw


def artifact_document(
    wire: Any, *, schema_sha: str, source_path: Path, source_bytes: bytes, tree: dict[str, Any],
) -> tuple[dict[str, Any], dict[str, Any]]:
    manifest = "a" * 64
    closure = "b" * 64
    capture = {
        "manifest_sha256": manifest,
        "closure_sha256": closure,
        "head": "c" * 40,
        "pin": {"version": "1.21.1", "commit": "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef", "tree": "730a7bb495489de56f9d9681e2f6fbcf86d64794"},
        "schema_sha256": schema_sha,
    }
    member = {
        "order": 0,
        "path": str(source_path.relative_to(REPOSITORY)) if source_path.is_relative_to(REPOSITORY) else source_path.name,
        "bytes": len(source_bytes),
        "sha256": sha256(source_bytes),
    }
    document = {
        "schema": wire.WIRE_SCHEMA,
        "candidate": "AdamasV2",
        "capture": capture,
        "member": member,
        "source_unit": {
            "workspace_id": "adamas-v2-source-closure",
            "uri": f"source-closure://{manifest}/{member['path']}",
            "resolution_root_id": f"closure:{closure}",
        },
        "parse": {"status": "Complete", "issue": None},
        "projection": {"status": "Complete", "issue": None},
        "tree": tree,
    }
    return document, {"capture": capture, "member": member}


def validate_public(wire: Any, schema: Any, doc: dict[str, Any], bound: dict[str, Any], source: bytes, expected_fragment: str | None = None) -> tuple[bool, str]:
    encoded = wire.canonical_json(doc)
    try:
        wire.validate_artifact_bytes(
            encoded,
            expected_sha256=sha256(encoded),
            expected_member=bound["member"],
            capture=bound["capture"],
            schema=schema,
            source_bytes=source,
        )
    except TypeError as exc:
        raise CheckError(f"strict wire validation raised TypeError instead of reaching a guard: {exc}") from exc
    except Exception as exc:
        text = f"{type(exc).__name__}: {exc}"
        if expected_fragment is None:
            return False, text
        if expected_fragment not in text:
            raise CheckError(f"mutation hit an unexpected guard: expected {expected_fragment!r}, got {text!r}") from exc
        return True, text
    if expected_fragment is not None:
        raise CheckError(f"mutation unexpectedly passed; expected refusal containing {expected_fragment!r}")
    return True, "accepted"


def find_row(tree: dict[str, Any], kind: str, predicate: Callable[[dict[str, Any]], bool] | None = None) -> dict[str, Any]:
    matches = [row for row in tree["nodes"] if row["kind"] == kind and (predicate is None or predicate(row))]
    if len(matches) != 1:
        raise CheckError(f"expected exactly one {kind} row, found {len(matches)}")
    return matches[0]


def child(tree: dict[str, Any], row: dict[str, Any], index: int) -> dict[str, Any]:
    edge = row["children"][index]
    return tree["nodes"][edge["slot"]]


def prune_reachable(tree: dict[str, Any]) -> dict[str, Any]:
    root = tree["root"]["slot"]
    rows = tree["nodes"]
    reachable: set[int] = set()
    pending = [root]
    while pending:
        slot = pending.pop()
        if slot in reachable:
            continue
        if not 0 <= slot < len(rows):
            raise CheckError("mutation created invalid child slot")
        reachable.add(slot)
        pending.extend(edge["slot"] for edge in rows[slot]["children"])
    ordered = sorted(reachable)
    remap = {old: new for new, old in enumerate(ordered)}
    new_rows = []
    for old in ordered:
        row = copy.deepcopy(rows[old])
        row["ref"] = {"arena_ref": "a0", "slot": remap[old]}
        row["children"] = [{"arena_ref": "a0", "slot": remap[e["slot"]]} for e in row["children"]]
        new_rows.append(row)
    return {
        "revision_ref": tree["revision_ref"],
        "arena_ref": tree["arena_ref"],
        "root": {"arena_ref": tree["arena_ref"], "slot": remap[root]},
        "allocated_node_count": len(new_rows),
        "nodes": new_rows,
    }


def mutation_doc(base: dict[str, Any], mutate: Callable[[dict[str, Any]], None]) -> dict[str, Any]:
    changed = copy.deepcopy(base)
    mutate(changed["tree"])
    return changed


TARGET_GUARD_FRAGMENTS = {
    "nominal": "assignment-RHS If target Var does not match its authored local name/span",
    "postfix_compatibility": "candidate Assign-to-If edge has no authored assignment-RHS If source",
    "legacy_root_compatibility": "legacy assignment-RHS If target or equals span differs from authored source",
}


def _arena_assignment(tree: dict[str, Any], lane: str) -> dict[str, Any]:
    assignments = [row for row in tree["nodes"] if row.get("kind") == "Assign"]
    if lane == "postfix_compatibility":
        assignments = [row for row in assignments if child(tree, row, 1).get("kind") == "If"]
    if len(assignments) != 1:
        raise CheckError(f"{lane} target control expected one relevant Assign, found {len(assignments)}")
    return assignments[0]


def _raw_assignment(root: dict[str, Any], lane: str) -> dict[str, Any]:
    assignments: list[dict[str, Any]] = []
    pending = [root]
    while pending:
        node = pending.pop()
        if not isinstance(node, dict):
            raise CheckError(f"{lane} raw candidate tree contains a non-object node")
        children = node.get("children", [])
        if not isinstance(children, list):
            raise CheckError(f"{lane} raw candidate node children are not an array")
        if node.get("kind") == "Assign":
            if len(children) < 2:
                raise CheckError(f"{lane} raw candidate Assign lacks a value child")
            if lane != "postfix_compatibility" or children[1].get("kind") == "If":
                assignments.append(node)
        pending.extend(reversed(children))
    if len(assignments) != 1:
        raise CheckError(f"{lane} raw target control expected one relevant Assign, found {len(assignments)}")
    return assignments[0]


def assert_canonical_target_var(raw_root: dict[str, Any], tree: dict[str, Any], lane: str) -> dict[str, Any]:
    raw_assignment = _raw_assignment(raw_root, lane)
    raw_target = raw_assignment["children"][0]
    if not isinstance(raw_target, dict) or raw_target.get("kind") != "Var":
        raise CheckError(f"{lane} canonical candidate Assign target is not a Var")
    if raw_target.get("name_span") is not None:
        raise CheckError(f"{lane} canonical serializer Var name_span must be absent or null")
    target = child(tree, _arena_assignment(tree, lane), 0)
    if target.get("kind") != "Var" or target.get("name_span") is not None:
        raise CheckError(f"{lane} closed-v4 Var name_span must be null for canonical absent/null input")
    return {
        "serializer_name_span": "null" if "name_span" in raw_target else "absent",
        "closed_v4_name_span": "null",
        "strict_v4_accepted": True,
    }


def target_var_mutations(
    wire: Any, schema: Any, baseline: dict[str, Any], bound: dict[str, Any], source: bytes,
    output_dir: Path, lane: str, *, include_name: bool,
) -> list[dict[str, Any]]:
    expected_fragment = TARGET_GUARD_FRAGMENTS.get(lane)
    if expected_fragment is None:
        raise CheckError(f"unknown target mutation lane: {lane}")

    def target_for(tree: dict[str, Any]) -> dict[str, Any]:
        return child(tree, _arena_assignment(tree, lane), 0)

    def target_name(tree: dict[str, Any]) -> None:
        target = target_for(tree)
        target["name"] = str(target.get("name") or "value") + "_forged"

    def target_span(tree: dict[str, Any]) -> None:
        target = target_for(tree)
        target["span"]["start_byte"] += 1

    def matching_name_span(tree: dict[str, Any]) -> None:
        target = target_for(tree)
        target["name_span"] = copy.deepcopy(target["span"])

    def unrelated_name_span(tree: dict[str, Any]) -> None:
        target = target_for(tree)
        target_start = target["span"]["start_byte"]
        target_end = target["span"]["end_byte"]
        unrelated: tuple[int, int] | None = None
        for token in (b"flag", b"true"):
            start = source.find(token)
            end = start + len(token)
            if start >= 0 and source[start:end] == token and (end <= target_start or start >= target_end):
                unrelated = (start, end)
                break
        if unrelated is None:
            raise CheckError(f"{lane} source has no in-bounds unrelated name_span control token")
        target["name_span"] = {
            "revision_ref": target["span"]["revision_ref"],
            "start_byte": unrelated[0],
            "end_byte": unrelated[1],
        }

    cases: list[tuple[str, Callable[[dict[str, Any]], None]]] = []
    if include_name:
        cases.append(("target-name-forged-preserved-span", target_name))
    cases.extend([
        ("target-span-forged-preserved-name", target_span),
        ("target-name-span-supplied-matching", matching_name_span),
        ("target-name-span-supplied-unrelated", unrelated_name_span),
    ])
    results: list[dict[str, Any]] = []
    for label, mutate in cases:
        doc = mutation_doc(baseline, mutate)
        encoded = wire.canonical_json(doc)
        write_once(output_dir / f"mutant-{lane}-{label}.json", encoded)
        rejected, detail = validate_public(wire, schema, doc, bound, source, expected_fragment)
        if not rejected:
            raise CheckError(f"{lane} {label} was not refused")
        results.append({
            "case": label,
            "lane": lane,
            "accepted": False,
            "guard": detail,
            "expected_fragment": expected_fragment,
        })
    return results


def run_mutations(wire: Any, schema: Any, baseline: dict[str, Any], bound: dict[str, Any], source: bytes, output_dir: Path) -> list[dict[str, Any]]:
    tree = baseline["tree"]
    cases: list[tuple[str, Callable[[dict[str, Any]], None], str]] = []

    def target_name(tree: dict[str, Any]) -> None:
        assignment = find_row(tree, "Assign")
        target = child(tree, assignment, 0)
        target["name"] = str(target.get("name") or "value") + "_forged"

    def slot_swap(tree: dict[str, Any]) -> None:
        assignment = find_row(tree, "Assign")
        assignment["children"][0], assignment["children"][1] = assignment["children"][1], assignment["children"][0]

    def retag(tree: dict[str, Any]) -> None:
        assignment = find_row(tree, "Assign")
        control = child(tree, assignment, 1)
        control["kind"] = "Unless"

    def borrow_end(tree: dict[str, Any]) -> None:
        assignment = find_row(tree, "Assign")
        outer = child(tree, assignment, 1)
        nested = child(tree, outer, 1)
        if nested["kind"] != "If":
            raise CheckError("nested fixture no longer has whole-arm nested If")
        outer["end_span"] = copy.deepcopy(nested["end_span"])

    def invalidate_nested_arm(tree: dict[str, Any]) -> None:
        assignment = find_row(tree, "Assign")
        outer = child(tree, assignment, 1)
        nested = child(tree, outer, 1)
        if nested["kind"] != "If":
            raise CheckError("nested fixture no longer has a value-If in the parent arm")
        nested["kind"] = "BoolLiteral"

    def erase_family(tree: dict[str, Any]) -> None:
        assignment = find_row(tree, "Assign")
        outer = child(tree, assignment, 1)
        assignment["children"][1] = copy.deepcopy(outer["children"][0])
        replacement = prune_reachable(tree)
        tree.clear()
        tree.update(replacement)

    cases.extend([
        ("target-name-preserved-span", target_name, "target Var does not match its authored local name/span"),
        ("assign-child-slots-swapped", slot_swap, "target Var does not match its authored local name/span"),
        ("source-if-retagged-unless", retag, "assignment-RHS If must occupy Assign child slot one"),
        ("whole-family-pruned-and-densely-relinked", erase_family, "assignment-RHS If must occupy Assign child slot one"),
    ])
    outer = child(tree, find_row(tree, "Assign"), 1)
    if child(tree, outer, 1)["kind"] == "If":
        cases.extend([
            ("outer-end-borrowed-from-nested", borrow_end, "source-owned keyword, end, and three child slots"),
            ("nested-value-if-retagged-in-parent-arm", invalidate_nested_arm, "nested value-If must be the complete authored parent arm expression"),
        ])
    results: list[dict[str, Any]] = []
    for label, mutate, fragment in cases:
        doc = mutation_doc(baseline, mutate)
        encoded = wire.canonical_json(doc)
        write_once(output_dir / f"mutant-{label}.json", encoded)
        rejected, detail = validate_public(wire, schema, doc, bound, source, fragment)
        if not rejected:
            raise CheckError(f"{label} was not refused")
        results.append({"case": label, "accepted": False, "guard": detail, "expected_fragment": fragment})
    results.extend(target_var_mutations(
        wire, schema, baseline, bound, source, output_dir, "nominal", include_name=False,
    ))
    return results


def rebase_subtree(tree: dict[str, Any], root_slot: int) -> dict[str, Any]:
    rows = tree["nodes"]
    keep: set[int] = set()
    pending = [root_slot]
    while pending:
        slot = pending.pop()
        if slot in keep:
            continue
        keep.add(slot)
        pending.extend(edge["slot"] for edge in rows[slot]["children"])
    ordered = sorted(keep)
    remap = {old: new for new, old in enumerate(ordered)}
    output = []
    for old in ordered:
        row = copy.deepcopy(rows[old])
        row["ref"] = {"arena_ref": "a0", "slot": remap[old]}
        row["children"] = [{"arena_ref": "a0", "slot": remap[e["slot"]]} for e in row["children"]]
        output.append(row)
    return {
        "revision_ref": tree["revision_ref"],
        "arena_ref": tree["arena_ref"],
        "root": {"arena_ref": tree["arena_ref"], "slot": remap[root_slot]},
        "allocated_node_count": len(output),
        "nodes": output,
    }


def detached_owner_mutant(wire: Any, schema: Any, baseline: dict[str, Any], source: bytes) -> dict[str, Any]:
    doc = copy.deepcopy(baseline)
    tree = doc["tree"]
    assignment = find_row(tree, "Assign")
    assignment_slot = assignment["ref"]["slot"]
    parents = {
        edge["slot"]: row["ref"]["slot"]
        for row in tree["nodes"]
        for edge in row["children"]
    }
    method_slot = assignment_slot
    while method_slot in parents and tree["nodes"][method_slot]["kind"] != "MethodDef":
        method_slot = parents[method_slot]
    if tree["nodes"][method_slot]["kind"] != "MethodDef":
        raise CheckError("cannot locate the authentic MethodDef owning the assignment-RHS If")
    detached = rebase_subtree(tree, method_slot)
    doc["tree"] = detached
    return doc


def fun_frame_owner_counterfeit(
    wire: Any, schema: Any, schema_sha: str, baseline_tree: dict[str, Any], source: bytes,
    output_dir: Path,
) -> dict[str, Any]:
    """Re-root one authentic Assign under a source-only unsupported fun frame."""
    assignment = find_row(baseline_tree, "Assign")
    assignment_slot = assignment["ref"]["slot"]
    original_span = assignment["span"]
    original_start = original_span["start_byte"]
    original_end = original_span["end_byte"]
    assignment_bytes = source[original_start:original_end]
    if not assignment_bytes:
        raise CheckError("authentic Assign source slice is empty")

    prefix = b"fun callback\n"
    counterfeit_source = prefix + assignment_bytes + b"\nend\n"
    delta = len(prefix) - original_start
    tree = rebase_subtree(baseline_tree, assignment_slot)
    for row in tree["nodes"]:
        for field in ("span", "name_span", "end_span", "header_span"):
            span = row[field]
            if span is not None:
                span["start_byte"] += delta
                span["end_byte"] += delta
        for parameter in row["block_parameters"]:
            span = parameter["name_span"]
            if span is not None:
                span["start_byte"] += delta
                span["end_byte"] += delta
    root = tree["nodes"][tree["root"]["slot"]]
    if counterfeit_source[root["span"]["start_byte"]:root["span"]["end_byte"]] != assignment_bytes:
        raise CheckError("rebased authentic Assign span no longer matches its source bytes")

    doc, bound = artifact_document(
        wire, schema_sha=schema_sha, source_path=Path("fun-frame-owner-counterfeit.cr"),
        source_bytes=counterfeit_source, tree=tree,
    )
    label = "fun-frame-source-owner-counterfeit"
    write_once(output_dir / f"{label}.json", wire.canonical_json(doc))
    expected = "source-authored assignment RHS If has no admitted nominal or legacy owner route"
    rejected, detail = validate_public(
        wire, schema, doc, bound, counterfeit_source, expected,
    )
    if not rejected:
        raise CheckError("fun-frame counterfeit was not refused by the source-owner guard")
    return {
        "case": label,
        "accepted": False,
        "guard": detail,
        "expected_fragment": expected,
        "scope": "caller-created guard evidence; authentic Assign subtree, no capture or Pin parity claim",
        "source_sha256": sha256(counterfeit_source),
    }


def expect_projection_refusal(
    normalizer: Any, label: str, expected_fragment: str, invoke: Callable[[], Any],
) -> str:
    try:
        invoke()
    except normalizer.ProjectionError as exc:
        detail = f"{type(exc).__name__}: {exc}"
        if expected_fragment not in detail:
            raise CheckError(
                f"{label} reached an unexpected projection guard: expected "
                f"{expected_fragment!r}, got {detail!r}"
            ) from exc
        return detail
    except TypeError as exc:
        raise CheckError(f"{label} raised TypeError instead of reaching its public guard: {exc}") from exc
    raise CheckError(f"{label} unexpectedly passed; expected {expected_fragment!r}")


def check_public_selector_guards(
    normalizer: Any, candidate_path: Path, capture_path: Path, source: bytes,
) -> list[dict[str, str]]:
    """Exercise the closed selector tuple through public projection entry points."""
    def compare(**changes: Any) -> Any:
        options: dict[str, Any] = {
            "profile": "source-span",
            "def_field_schema": DEF_SCHEMA,
            "ast_field_schema": AST_SCHEMA,
            "assignment_rhs_if_schema": SELECTOR,
        }
        options.update(changes)
        return normalizer.compare_files(candidate_path, capture_path, **options)

    guards = [
        (
            "unknown-assignment-selector",
            "unknown assignment-RHS If projection schema",
            lambda: compare(assignment_rhs_if_schema="assignment-rhs-if-v9"),
        ),
        (
            "wrong-profile",
            "assignment-rhs-if-v1 requires source-span / call-block-full-ast-v1 / generic-types-v2",
            lambda: compare(profile="source-span-full-ast"),
        ),
        (
            "wrong-def-schema",
            "assignment-rhs-if-v1 requires source-span / call-block-full-ast-v1 / generic-types-v2",
            lambda: compare(def_field_schema="legacy-v1"),
        ),
        (
            "wrong-ast-schema",
            "assignment-rhs-if-v1 requires source-span / call-block-full-ast-v1 / generic-types-v2",
            lambda: compare(ast_field_schema="generic-types-v1"),
        ),
        (
            "assignment-plus-elsif-selector",
            "assignment-rhs-if-v1 refuses unrelated projection selectors",
            lambda: compare(elsif_chain_schema="if-elsif-chain-v1"),
        ),
        (
            "assignment-plus-floor-division-selector",
            "assignment-rhs-if-v1 refuses unrelated projection selectors",
            lambda: compare(floor_division_schema="floor-division-v1"),
        ),
    ]
    results = []
    for label, expected, invoke in guards:
        results.append({
            "case": label,
            "accepted": "false",
            "guard": expect_projection_refusal(normalizer, label, expected, invoke),
        })

    def construct_with_combined_selectors() -> Any:
        return normalizer.SourceSpanProjector(
            source,
            profile="source-span",
            def_field_schema=DEF_SCHEMA,
            ast_field_schema=AST_SCHEMA,
            assignment_rhs_if_schema=SELECTOR,
            elsif_chain_schema="if-elsif-chain-v1",
        )

    results.append({
        "case": "projector-constructor-refuses-combined-assignment-and-elsif",
        "accepted": "false",
        "guard": expect_projection_refusal(
            normalizer,
            "projector-constructor-refuses-combined-assignment-and-elsif",
            "assignment-rhs-if-v1 refuses unrelated projection selectors",
            construct_with_combined_selectors,
        ),
    })

    def construct_with_floor_division_selector() -> Any:
        return normalizer.SourceSpanProjector(
            source,
            profile="source-span",
            def_field_schema=DEF_SCHEMA,
            ast_field_schema=AST_SCHEMA,
            assignment_rhs_if_schema=SELECTOR,
            floor_division_schema="floor-division-v1",
        )

    results.append({
        "case": "projector-constructor-refuses-combined-assignment-and-floor-division",
        "accepted": "false",
        "guard": expect_projection_refusal(
            normalizer,
            "projector-constructor-refuses-combined-assignment-and-floor-division",
            "assignment-rhs-if-v1 refuses unrelated projection selectors",
            construct_with_floor_division_selector,
        ),
    })
    return results


def nested_rows(root: dict[str, Any]) -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    pending = [root]
    seen: set[int] = set()
    while pending:
        row = pending.pop()
        if type(row) is not dict or id(row) in seen:
            raise CheckError("candidate recursive tree is not an unshared object tree")
        seen.add(id(row))
        rows.append(row)
        children = row.get("children", [])
        if type(children) is not list:
            raise CheckError("candidate recursive node children are not an array")
        pending.extend(reversed(children))
    return rows


def check_projector_plan_lifecycle(normalizer: Any, source: bytes, raw_root: dict[str, Any]) -> dict[str, Any]:
    rows = nested_rows(raw_root)
    assignments = [row for row in rows if row.get("kind") == "Assign"]
    if len(assignments) != 1 or len(assignments[0].get("children", [])) != 2:
        raise CheckError("lifecycle control requires one authentic assignment-RHS If")
    assignment = assignments[0]
    value_if = assignment["children"][1]
    if value_if.get("kind") != "If":
        raise CheckError("lifecycle control assignment value is no longer an If")
    refs = [row.get("ref") for row in rows]
    if any(type(ref) is not int for ref in refs):
        raise CheckError("lifecycle control candidate refs are not integer identities")
    detached_if = copy.deepcopy(value_if)
    detached_if["ref"] = max(refs) + 1

    def projector() -> Any:
        return normalizer.SourceSpanProjector(
            source,
            profile="source-span",
            def_field_schema=DEF_SCHEMA,
            ast_field_schema=AST_SCHEMA,
            assignment_rhs_if_schema=SELECTOR,
        )

    successful = projector()
    projected = successful.project(raw_root)
    if not isinstance(projected, dict) or not {
        "ast", "candidate_refs_seen", "candidate_ref_ids", "projected_node_count",
    } <= projected.keys():
        raise CheckError("selected complete-root projection returned an unexpected result shape")
    if successful._assignment_rhs_if_projection_plan is not None:
        raise CheckError("successful complete-root projection retained its per-call assignment plan")
    success_direct_guard = expect_projection_refusal(
        normalizer,
        "direct-emit-after-successful-project",
        "If explicit else branch is outside this nominal-method projection",
        lambda: successful.emit(detached_if),
    )
    if successful._assignment_rhs_if_projection_plan is not None:
        raise CheckError("direct emit after success retained an assignment plan")

    failed_root = copy.deepcopy(raw_root)
    failed_rows = nested_rows(failed_root)
    failed_assignment = next(row for row in failed_rows if row.get("kind") == "Assign")
    target_ref = failed_assignment["children"][0].get("ref")
    unrelated_var = next(
        (row for row in failed_rows if row.get("kind") == "Var" and row.get("ref") != target_ref),
        None,
    )
    if unrelated_var is None:
        raise CheckError("cannot create a downstream projection failure outside the authenticated Assign")
    unrelated_var["name"] = None
    failed = projector()
    failure = expect_projection_refusal(
        normalizer,
        "failed-project-after-assignment-plan-build",
        "Var requires a name and no children",
        lambda: failed.project(failed_root),
    )
    if failed._assignment_rhs_if_projection_plan is not None:
        raise CheckError("failed complete-root projection retained its per-call assignment plan")
    failed_direct_guard = expect_projection_refusal(
        normalizer,
        "direct-emit-after-failed-project",
        "If explicit else branch is outside this nominal-method projection",
        lambda: failed.emit(detached_if),
    )
    if failed._assignment_rhs_if_projection_plan is not None:
        raise CheckError("direct emit after failure retained an assignment plan")
    return {
        "selected_complete_root": "accepted",
        "plan_cleared_after_success": True,
        "direct_emit_after_success_guard": success_direct_guard,
        "failed_project_guard": failure,
        "plan_cleared_after_failure": True,
        "direct_emit_after_failure_guard": failed_direct_guard,
    }


def check_one_pin_case(
    name: str, args: argparse.Namespace, wire: Any, schema: Any, schema_sha: str,
    normalizer: Any, output_dir: Path,
) -> dict[str, Any]:
    spec = PIN_CASES[name]
    source = read_regular(spec["source"])
    if sha256(source) != spec["source_sha256"]:
        raise CheckError(f"source fixture hash changed: {name}")
    capture_path = args.pin_capture_root / spec["capture_name"]
    capture_raw = read_regular(capture_path)
    if sha256(capture_raw) != spec["capture_sha256"]:
        raise CheckError(f"Pin capture hash changed: {name}")
    capture_doc = json.loads(capture_raw)
    if capture_doc.get("source_sha256") != sha256(source) or capture_doc.get("source") != source.decode("utf-8"):
        raise CheckError(f"Pin capture does not bind exact source bytes: {name}")
    capture = capture_doc.get("pin", {})
    if capture.get("root_kind") != spec["root_kind"] or capture.get("node_count") != spec["pin_nodes"]:
        raise CheckError(f"unexpected Pin root/count: {name}")
    candidate_path, candidate_doc, candidate_raw = get_candidate(args.candidate_output_root, name)
    candidate_tree = candidate_doc["cases"][0]["tree"]
    if candidate_tree.get("source_sha256") != sha256(source):
        raise CheckError(f"candidate serializer source SHA mismatch: {name}")
    raw_root = candidate_tree["root"]
    parity = normalizer.compare_files(
        candidate_path,
        capture_path,
        profile="source-span",
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
        assignment_rhs_if_schema=SELECTOR,
    )
    parity_dict = parity
    if not isinstance(parity_dict, dict) or not {
        "ast", "candidate_refs_seen", "candidate_ref_ids", "projected_node_count",
    } <= parity_dict.keys():
        raise CheckError(f"Pin comparison returned an unexpected result shape for {name}: {parity_dict!r}")
    tree = wire_tree(raw_root, source, wire)
    canonical_target = assert_canonical_target_var(raw_root, tree, "nominal")
    doc, bound = artifact_document(
        wire, schema_sha=schema_sha, source_path=spec["source"], source_bytes=source, tree=tree,
    )
    ok, detail = validate_public(wire, schema, doc, bound, source)
    if not ok:
        raise CheckError(f"strict v4 baseline rejected real candidate arena {name}: {detail}")
    written = output_dir / f"{name}-caller-bound-synthetic-v4.json"
    write_once(written, wire.canonical_json(doc))
    mutations = run_mutations(wire, schema, doc, bound, source, output_dir / name)
    if name == "nested_class":
        mutations.append(fun_frame_owner_counterfeit(
            wire, schema, schema_sha, tree, source, output_dir / name,
        ))
    detached = detached_owner_mutant(wire, schema, doc, source)
    detached_ok, detached_error = validate_public(
        wire, schema, detached, bound, source,
        "assignment-RHS If must reach an admitted direct-self nominal ClassDef/ModuleDef owner",
    )
    if not detached_ok:
        raise CheckError("detached MethodDef subtree did not reach the owner guard")
    write_once(output_dir / f"{name}-detached-owner.json", wire.canonical_json(detached))
    owner_case = {"case": "detached-method-owner", "accepted": False, "guard": detached_error}
    # Explicit selector omission is a separate projection boundary control.
    selector_error = expect_projection_refusal(
        normalizer,
        f"{name}-selector-omission",
        "source-authenticated assignment-RHS If projection requires an explicit assignment-rhs-if-v1 selector",
        lambda: normalizer.compare_files(
            candidate_path,
            capture_path,
            profile="source-span",
            def_field_schema=DEF_SCHEMA,
            ast_field_schema=AST_SCHEMA,
        ),
    )
    selector_guards = check_public_selector_guards(normalizer, candidate_path, capture_path, source)
    lifecycle = check_projector_plan_lifecycle(normalizer, source, raw_root) if name == "nested_class" else None
    return {
        "fixture": name,
        "source_sha256": sha256(source),
        "pin_capture_sha256": sha256(capture_raw),
        "candidate_wire_sha256": sha256(candidate_raw),
        "pin_root_kind": spec["root_kind"],
        "pin_node_count": spec["pin_nodes"],
        "candidate_tree_node_count": candidate_tree.get("node_count"),
        "pin_full_ast_equal": True,
        "comparison": parity_dict,
        "strict_v4_real_arena_accepted": True,
        "canonical_target_var": canonical_target,
        "caller_envelope": "synthetic-caller-bound; not source-closure provenance",
        "mutations": mutations + [owner_case],
        "selector_omission_refused": selector_error,
        "public_selector_guards": selector_guards,
        "projector_plan_lifecycle": lifecycle,
        "synthetic_capture_binding": bound["capture"],
    }


def check_wire_only(
    name: str, source_path: Path, candidate_path: Path, wire: Any, schema: Any,
    schema_sha: str, output_dir: Path,
) -> tuple[dict[str, Any], dict[str, Any], dict[str, Any], bytes, dict[str, Any]]:
    source = read_regular(source_path)
    raw = read_regular(candidate_path)
    candidate_doc = json.loads(raw)
    if candidate_doc.get("schema") != 1 or candidate_doc.get("candidate") != "AdamasV2":
        raise CheckError(f"wire-only serializer envelope is unsupported: {name}")
    cases = candidate_doc.get("cases")
    if not isinstance(cases, list) or len(cases) != 1:
        raise CheckError(f"wire-only serializer must return exactly one case: {name}")
    case = cases[0]
    if case.get("status") != "Complete" or case.get("name") != "source-span":
        raise CheckError(f"wire-only candidate is not Complete: {name}")
    root = case["tree"]["root"]
    if case["tree"].get("source_sha256") != sha256(source):
        raise CheckError(f"wire-only serializer source hash mismatch: {name}")
    tree = wire_tree(root, source, wire)
    canonical_target = None
    if name in {"postfix_compatibility", "legacy_root_compatibility"}:
        canonical_target = assert_canonical_target_var(root, tree, name)
    doc, bound = artifact_document(
        wire, schema_sha=schema_sha, source_path=source_path, source_bytes=source, tree=tree,
    )
    ok, detail = validate_public(wire, schema, doc, bound, source)
    if not ok:
        raise CheckError(f"strict v4 rejected wire-only positive {name}: {detail}")
    write_once(output_dir / f"{name}-caller-bound-synthetic-v4.json", wire.canonical_json(doc))
    row = {"fixture": name, "source_sha256": sha256(source), "candidate_wire_sha256": sha256(raw), "strict_v4_accepted": True, "scope": "wire-only; no Pin parity"}
    if canonical_target is not None:
        row["canonical_target_var"] = canonical_target
    return row, doc, bound, source, root


def postfix_newline_mutant(wire: Any, schema: Any, baseline: dict[str, Any], bound: dict[str, Any], source: bytes, output_dir: Path, crlf: bool = False) -> dict[str, Any]:
    marker = b" if "
    marker_start = source.find(marker)
    changed_source = source.replace(marker, b"\r\nif " if crlf else b"\nif ", 1)
    if changed_source == source or len(changed_source) != len(source) + (1 if crlf else 0):
        raise CheckError("postfix source lacks its expected same-line keyword corridor")
    doc = copy.deepcopy(baseline)
    member = copy.deepcopy(bound["member"])
    member["bytes"] = len(changed_source)
    member["sha256"] = sha256(changed_source)
    doc["member"] = member
    changed_bound = {"capture": bound["capture"], "member": member}
    if crlf:
        insertion_boundary = marker_start + 1
        delta = len(changed_source) - len(source)
        tree = doc["tree"]
        for row in tree["nodes"]:
            for field in ("span", "name_span", "end_span", "header_span"):
                span = row[field]
                if span is not None:
                    for key in ("start_byte", "end_byte"):
                        if span[key] >= insertion_boundary:
                            span[key] += delta
            for parameter in row["block_parameters"]:
                span = parameter["name_span"]
                for key in ("start_byte", "end_byte"):
                    if span[key] >= insertion_boundary:
                        span[key] += delta
    label = "postfix-lf-counterfeit" if not crlf else "postfix-crlf-counterfeit"
    write_once(output_dir / f"{label}.json", wire.canonical_json(doc))
    ok, error = validate_public(wire, schema, doc, changed_bound, changed_source, "candidate Assign-to-If edge has no authored assignment-RHS If source")
    if not ok:
        raise CheckError(f"{label} was not refused by the source-authenticated guard")
    return {"case": label, "accepted": False, "guard": error, "source_sha256": sha256(changed_source)}


def check_source_decoys(helper: Any) -> list[dict[str, Any]]:
    decoys = {
        "comment-string-and-identifier": b'class Decoy\n  def self.x(flag : Bool)\n    text = "value = if true" # value = if false\n    receiver.if\n    flag\n  end\nend\n',
        "character-and-comment": b'class Decoy\n  def self.x\n    marker = \'=\' # if true\n    marker\n  end\nend\n',
    }
    out = []
    for name, source in decoys.items():
        found = helper.source_has_assignment_rhs_if(source)
        if found:
            raise CheckError(f"source scanner found a false assignment-RHS If in {name}")
        out.append({"case": name, "assignment_rhs_if_source_fact": False, "scope": "scanner decoy only; no candidate tree"})
    return out


def check_elsif_balancing_controls(elsif: Any, mixed_source: bytes) -> dict[str, Any]:
    """Check that assignment-value balancing preserves only statement chains."""
    if not elsif.source_has_elsif_chain(mixed_source):
        raise CheckError("mixed source lost its ordinary source-authenticated elsif-chain fact")
    tokens = elsif._scan_tokens(mixed_source)
    controls, _def_ends, frames = elsif._build_source_controls(tokens)
    assignment_if_start = mixed_source.index(b"value = if") + len(b"value = ")
    assignment_if_tokens = [
        index for index, token in enumerate(tokens)
        if token.start == assignment_if_start and token.text == b"if"
    ]
    if len(assignment_if_tokens) != 1:
        raise CheckError("mixed source lacks one exact assignment-value If opener")
    assignment_if_index = assignment_if_tokens[0]
    assignment_frames = [
        frame for frame in frames
        if frame.kind == b"if" and frame.opener_index == assignment_if_index
    ]
    if len(assignment_frames) != 1 or assignment_frames[0].control is not None:
        raise CheckError("assignment-value If entered legacy statement-chain control membership")
    chains = [control for control in controls if len(control.branches) > 1 and control.end_index is not None]
    if len(chains) != 2 or sorted(len(control.branches) for control in chains) != [2, 2]:
        raise CheckError("mixed source did not retain exactly its two ordinary two-branch statement chains")

    counterfeit = (
        b"class AssignmentPrefixElsifCounterfeit\n"
        b"  def self.run(first : Bool, second : Bool) : Int32\n"
        b"    value = if first\n"
        b"      1\n"
        b"    elsif second\n"
        b"      2\n"
        b"    else\n"
        b"      3\n"
        b"    end\n"
        b"    value\n"
        b"  end\n"
        b"end\n"
    )
    try:
        elsif.source_has_elsif_chain(counterfeit)
    except elsif.IfChainWireError as exc:
        refusal = f"{type(exc).__name__}: {exc}"
        expected = "bare elsif marker is not owned by the innermost source If"
        if expected not in refusal:
            raise CheckError(f"assignment-prefix elsif counterfeit hit an unrelated guard: {refusal}") from exc
    except TypeError as exc:
        raise CheckError(f"assignment-prefix elsif counterfeit raised TypeError: {exc}") from exc
    else:
        raise CheckError("assignment-prefix elsif counterfeit was admitted as a legacy source chain")
    return {
        "mixed_source_statement_chains": len(chains),
        "assignment_value_if_control_membership": "excluded; lexical frame only",
        "assignment_prefix_elsif_counterfeit": "refused",
        "assignment_prefix_elsif_guard": refusal,
        "counterfeit_scope": "caller-created source-only guard evidence; no candidate tree or Pin parity claim",
    }


def run(args: argparse.Namespace) -> dict[str, Any]:
    start = time.monotonic()
    checker_path = Path(__file__).resolve()
    extras = [
        p for p in (
            args.postfix_source, args.postfix_candidate_wire,
            args.legacy_root_source, args.legacy_root_candidate_wire,
        ) if p is not None
    ]
    before = input_roster(args.candidate_output_root, args.pin_capture_root, extras, checker_path)
    if args.output_dir.exists():
        raise CheckError(f"output directory already exists: {args.output_dir}")
    args.output_dir.mkdir(parents=True, exist_ok=False)
    source_root = load_module("assignment_rhs_if_validation", REPOSITORY / "tools/candidate/source_closure_candidate_tree/assignment_rhs_if_validation.py")
    normalizer = load_module("assignment_rhs_if_normalizer", REPOSITORY / "tools/candidate/source_span_pin_normalizer.py")
    wire = load_module("assignment_rhs_if_wire", REPOSITORY / "tools/candidate/source_closure_candidate_tree/wire.py")
    schema_module = load_module("assignment_rhs_if_schema", REPOSITORY / "tools/candidate/source_closure_candidate_schema.py")
    elsif = load_module("assignment_rhs_if_elsif_validation", REPOSITORY / "tools/candidate/source_closure_candidate_tree/elsif_chain_validation.py")
    schema, schema_sha = schema_module.load_verified_schema_binding(REPOSITORY)
    result: dict[str, Any] = {
        "schema": 1,
        "checker": str(checker_path.relative_to(REPOSITORY)),
        "scope": "source-span assignment-RHS If projection and strict-v4 source guard",
        "selector": SELECTOR,
        "selector_tuple": {"profile": "source-span", "def_field_schema": DEF_SCHEMA, "ast_field_schema": AST_SCHEMA, "other_selectors": "absent"},
        "caller_envelope_scope": "synthetic caller-bound v4 documents; not authentic source-closure provenance",
        "pin_pairs": [],
        "wire_only_controls": [],
        "source_decoys": [],
        "elsif_balancing_controls": None,
        "status": "running",
    }
    try:
        if set(PIN_CASES) != {"nested_class", "module_single"}:
            raise CheckError("unexpected fixed Pin fixture set")
        for name in PIN_CASES:
            result["pin_pairs"].append(
                check_one_pin_case(name, args, wire, schema, schema_sha, normalizer, args.output_dir)
            )
        result["source_decoys"] = check_source_decoys(source_root)
        mixed_wire_path = args.candidate_output_root / "mixed_with_elsif" / "candidate-wire.json"
        mixed_row, _mixed_doc, _mixed_bound, mixed_source, _mixed_root = check_wire_only(
            "mixed_with_elsif", MIXED_SOURCE, mixed_wire_path, wire, schema, schema_sha, args.output_dir,
        )
        if sha256(mixed_source) != EXPECTED_MIXED_SHA256:
            raise CheckError("mixed assignment-plus-elsif source fixture hash changed")
        result["elsif_balancing_controls"] = check_elsif_balancing_controls(elsif, mixed_source)
        mixed_row["assignment_rhs_if_selector_membership"] = "not projected; strict-v4 wire validation is selector-independent"
        mixed_row["pin_parity"] = "not claimed; mixed source is a wire-only integration control"
        result["wire_only_controls"].append(mixed_row)
        for opt_source, opt_wire, name in (
            (args.postfix_source, args.postfix_candidate_wire, "postfix_compatibility"),
            (args.legacy_root_source, args.legacy_root_candidate_wire, "legacy_root_compatibility"),
        ):
            if (opt_source is None) != (opt_wire is None):
                raise CheckError(f"{name} source and candidate-wire options must be supplied together")
            if opt_source is None:
                continue
            candidate = opt_wire
            row, doc, bound, source, raw_root = check_wire_only(
                name, opt_source, candidate, wire, schema, schema_sha, args.output_dir,
            )
            if name == "postfix_compatibility":
                if sha256(source) != EXPECTED_POSTFIX_SHA256:
                    raise CheckError("postfix compatibility source hash changed")
                # The retained source has both postfix If and Unless controls and no prefix family fact.
                if source_root.source_has_assignment_rhs_if(source):
                    raise CheckError("postfix compatibility source was classified as prefix assignment-RHS If")
                row["assignment_rhs_if_selector_membership"] = "none; strict-wire-only compatibility control"
                row["newline_counterfeits"] = [
                    postfix_newline_mutant(wire, schema, doc, bound, source, args.output_dir),
                ]
                row["newline_counterfeits"].append(
                    postfix_newline_mutant(wire, schema, doc, bound, source, args.output_dir, crlf=True)
                )
            else:
                if sha256(source) != EXPECTED_LEGACY_SHA256:
                    raise CheckError("legacy root compatibility source hash changed")
                plan = source_root.validate_assignment_rhs_if_tree(source, raw_root)
                assignments = getattr(plan, "assignments_by_id", {})
                if assignments:
                    raise CheckError("legacy generic root control entered nominal selector membership")
                row["assignment_rhs_if_selector_membership"] = "none; inherited generic root compatibility only"
                row["pin_parity"] = "not claimed; no Pin root capture for this legacy control"
            row["target_var_mutations"] = target_var_mutations(
                wire, schema, doc, bound, source, args.output_dir / name, name, include_name=True,
            )
            result["wire_only_controls"].append(row)
        if not any(row["fixture"] == "postfix_compatibility" for row in result["wire_only_controls"]):
            raise CheckError("integrated checker requires actual postfix candidate artifact")
        if not any(row["fixture"] == "legacy_root_compatibility" for row in result["wire_only_controls"]):
            raise CheckError("integrated checker requires actual legacy root candidate artifact")
        if not any(row["fixture"] == "mixed_with_elsif" for row in result["wire_only_controls"]):
            raise CheckError("integrated checker requires actual mixed-with-elsif candidate artifact")
        after = input_roster(args.candidate_output_root, args.pin_capture_root, extras, checker_path)
        if before != after:
            raise CheckError("bound input bytes changed during checker execution")
        result["input_count"] = len(before)
        result["input_roster_sha256"] = sha256(json_bytes(before))
        result["inputs_stable"] = True
        result["elapsed_seconds"] = round(time.monotonic() - start, 6)
        result["status"] = "PASS"
    except Exception as exc:
        result["status"] = "FAIL"
        result["failure"] = f"{type(exc).__name__}: {exc}"
        result["traceback"] = traceback.format_exc(limit=8)
        result["elapsed_seconds"] = round(time.monotonic() - start, 6)
        after = None
        try:
            after = input_roster(args.candidate_output_root, args.pin_capture_root, extras, checker_path)
            result["inputs_stable"] = before == after
            result["input_count"] = len(before)
            result["input_roster_sha256"] = sha256(json_bytes(before))
        except Exception as snapshot_exc:
            result["post_snapshot_error"] = f"{type(snapshot_exc).__name__}: {snapshot_exc}"
    write_once(args.output_dir / "result.json", json_bytes(result))
    return result


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--candidate-output-root", type=Path, required=True)
    parser.add_argument("--pin-capture-root", type=Path, default=PIN_ROOT_DEFAULT)
    parser.add_argument("--output-dir", type=Path, required=True)
    parser.add_argument("--postfix-source", type=Path)
    parser.add_argument("--postfix-candidate-wire", type=Path)
    parser.add_argument("--legacy-root-source", type=Path)
    parser.add_argument("--legacy-root-candidate-wire", type=Path)
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    result = run(args)
    print(json.dumps({k: result.get(k) for k in ("status", "input_count", "input_roster_sha256", "elapsed_seconds", "failure")}, sort_keys=True))
    return 0 if result["status"] == "PASS" else 1


if __name__ == "__main__":
    raise SystemExit(main())
