#!/usr/bin/env python3
"""Check full-file Pin projection and source ownership for inline Case arms."""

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
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
FIXTURE = ROOT / "spec/frontend/fixtures/visibility_self_case_inline/decoded_simple_escape.cr"
PIN_CAPTURE = ROOT / "spec/frontend/fixtures/parser_source_span_full_file/visibility_self_case_inline.json"
PIN_ROOT = ROOT / ".cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source"
CRYSTAL = PIN_ROOT / ".build/crystal"
PIN_COMMIT = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
PIN_TREE = "730a7bb495489de56f9d9681e2f6fbcf86d64794"
PIN_COMPILER_SHA256 = "a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6"
SOURCE_SHA256 = "06fe726ba15fa284f3d7ff333c120d85c36e4286f1d8e03be7e37cbf238ac51c"
PIN_CAPTURE_SHA256 = "bebc6ef6b6a782adcc26453098686aa6c7b21479aeac7bc9c63540c12afe8faa"
PIN_NODE_COUNT = 46
CASE_WHEN_COUNT = 11
MAX_CHILD_SECONDS = 120

DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "call-block-full-ast-v1"
WIRE_AST_FIELD_SCHEMA = "generic-types-v2"
PROFILE = "source-span"
VISIBILITY_SCHEMA = "visibility-receiver-method-v1"
CASE_SCHEMA = "case-when-full-ast-v1"

SOURCE_CLOSURE = ROOT / "tools/candidate/source_closure_candidate_tree"
SCHEMA_PATH = ROOT / "tools/candidate/source_closure_candidate_schema_v4.json"
CANDIDATE_WIRE = ROOT / "tools/candidate/source_span_candidate_wire.cr"
NORMALIZER = ROOT / "tools/candidate/source_span_pin_normalizer.py"
VISIBILITY_PROJECTION = ROOT / "tools/candidate/visibility_receiver_method_projection.py"
RUNNER = ROOT / "tools/candidate/compare_native_slice.py"
WIRE = SOURCE_CLOSURE / "wire.py"
CASE_VALIDATOR = SOURCE_CLOSURE / "case_when_visibility_validation.py"
CASE_PROJECTION = ROOT / "tools/candidate/source_span_case_projection.py"


class CheckError(RuntimeError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckError(message)


def sha256(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def write_once(path: Path, raw: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(descriptor, "wb") as stream:
            stream.write(raw)
            stream.flush()
            os.fsync(stream.fileno())
    except BaseException:
        try:
            path.unlink()
        except OSError:
            pass
        raise


def write_json_once(path: Path, value: Any) -> None:
    write_once(path, (json.dumps(value, sort_keys=True, indent=2) + "\n").encode("utf-8"))


def strict_json(raw: bytes, label: str) -> Any:
    def unique_pairs(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
        result: dict[str, Any] = {}
        for key, value in pairs:
            if key in result:
                raise CheckError(f"{label} contains a duplicate JSON key")
            result[key] = value
        return result

    try:
        return json.loads(raw, object_pairs_hook=unique_pairs)
    except (UnicodeError, json.JSONDecodeError) as error:
        raise CheckError(f"{label} is not valid JSON: {error}") from error


def load_module(path: Path, name: str) -> Any:
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise CheckError(f"cannot load Python module at {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(name, None)
        raise
    return module


def tracked_inputs() -> list[Path]:
    source_files = [ROOT / "src/adamas_v2.cr"]
    source_files.extend(sorted((ROOT / "src/adamas_v2").rglob("*.cr")))
    fixed_files = [
        FIXTURE,
        PIN_CAPTURE,
        CRYSTAL,
        CANDIDATE_WIRE,
        NORMALIZER,
        VISIBILITY_PROJECTION,
        CASE_PROJECTION,
        RUNNER,
        SCHEMA_PATH,
        ROOT / "tools/candidate/capture_source_span_fixture.py",
        ROOT / "spec/frontend/visibility_self_case_inline_spec.cr",
        Path(__file__).resolve(),
    ]
    closure_files = [path for path in SOURCE_CLOSURE.iterdir() if path.is_file()]
    return sorted(set(source_files + fixed_files + closure_files), key=str)


def input_snapshot() -> dict[str, dict[str, Any]]:
    snapshot: dict[str, dict[str, Any]] = {}
    for path in tracked_inputs():
        require(path.is_file() and not path.is_symlink(), f"input is not a regular non-symlink file: {path}")
        raw = path.read_bytes()
        try:
            key = str(path.relative_to(ROOT))
        except ValueError:
            key = str(path)
        snapshot[key] = {"bytes": len(raw), "sha256": sha256(raw)}
    compiler_key = str(CRYSTAL.relative_to(ROOT))
    require(
        snapshot[compiler_key]["sha256"] == PIN_COMPILER_SHA256,
        "pinned Crystal compiler digest changed",
    )
    return snapshot


def crystal_environment(temporary_root: Path) -> dict[str, str]:
    require(CRYSTAL.is_file() and os.access(CRYSTAL, os.X_OK), "pinned Crystal executable is unavailable")
    pinned_lib = PIN_ROOT / "lib"
    pinned_src = PIN_ROOT / "src"
    require(pinned_lib.is_dir() and pinned_src.is_dir(), "pinned Crystal source libraries are unavailable")
    cache = temporary_root / "crystal-cache"
    temp = temporary_root / "tmp"
    xdg = temporary_root / "xdg-cache"
    for directory in (cache, temp, xdg):
        directory.mkdir(mode=0o700)
    return {
        "PATH": "/opt/homebrew/bin:/opt/homebrew/opt/llvm/bin:/usr/bin:/bin",
        "LANG": "C",
        "LC_ALL": "C",
        "SDKROOT": "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk",
        "DEVELOPER_DIR": "/Library/Developer/CommandLineTools",
        "LIBRARY_PATH": "/opt/homebrew/lib",
        "CRYSTAL_LIBRARY_PATH": "/opt/homebrew/lib",
        "CRYSTAL_PATH": os.pathsep.join((str(ROOT / "src"), str(pinned_lib), str(pinned_src))),
        "CRYSTAL_CACHE_DIR": str(cache),
        "TMPDIR": str(temp),
        "XDG_CACHE_HOME": str(xdg),
    }


def pin_nodes(ast: dict[str, Any]) -> list[dict[str, Any]]:
    result: list[dict[str, Any]] = []
    pending = [ast]
    while pending:
        node = pending.pop()
        require(type(node) is dict and type(node.get("kind")) is str, "Pin AST contains a malformed node")
        result.append(node)
        children = node.get("children")
        require(type(children) is list, "Pin AST node has malformed children")
        for child in reversed(children):
            require(type(child) is dict and type(child.get("node")) is dict, "Pin AST edge is malformed")
            pending.append(child["node"])
    return result


def verify_pin_capture() -> tuple[bytes, dict[str, Any]]:
    capture_bytes = PIN_CAPTURE.read_bytes()
    require(sha256(capture_bytes) == PIN_CAPTURE_SHA256, "full-file Pin capture hash changed")
    capture = strict_json(capture_bytes, "full-file Pin capture")
    source = FIXTURE.read_bytes()
    require(sha256(source) == SOURCE_SHA256, "source fixture hash changed")
    require(capture.get("schema") == 1 and capture.get("profile") == PROFILE, "Pin capture profile changed")
    require(capture.get("source") == source.decode("utf-8"), "Pin capture source bytes differ")
    require(capture.get("source_sha256") == SOURCE_SHA256, "Pin capture source digest differs")
    pin = capture.get("pin")
    require(type(pin) is dict, "Pin capture has no Pin record")
    require(
        pin.get("commit") == PIN_COMMIT
        and pin.get("parse_mode") == "Normal"
        and pin.get("root_kind") == "Crystal::ModuleDef"
        and pin.get("node_count") == PIN_NODE_COUNT,
        "Pin capture compiler or root identity changed",
    )
    ast = pin.get("ast")
    require(type(ast) is dict and ast.get("kind") == "Crystal::ModuleDef", "Pin AST root is not ModuleDef")
    rows = pin_nodes(ast)
    require(len(rows) == PIN_NODE_COUNT, "Pin AST node count changed")
    cases = [node for node in rows if node.get("kind") == "Crystal::Case"]
    require(len(cases) == 1, "Pin AST must retain one source Case")
    case = cases[0]
    case_children = case.get("children", [])
    require(
        len(case_children) == CASE_WHEN_COUNT + 2
        and case_children[0].get("edge") == "cond"
        and [edge.get("edge") for edge in case_children[1:-1]]
        == [f"whens[{index}]" for index in range(CASE_WHEN_COUNT)]
        and case_children[-1].get("edge") == "else"
        and all(edge["node"].get("kind") == "Crystal::When" for edge in case_children[1:-1]),
        "Pin AST Case arm topology changed",
    )
    require(case.get("fields", {}).get("when_count") == CASE_WHEN_COUNT, "Pin AST When count changed")
    defs = [node for node in rows if node.get("kind") == "Crystal::Def"]
    wrappers = [node for node in rows if node.get("kind") == "Crystal::VisibilityModifier"]
    require(len(defs) == len(wrappers) == 1, "Pin AST visibility/self method shape changed")
    require(wrappers[0].get("fields", {}).get("modifier") == "Private", "Pin AST visibility changed")
    def_children = defs[0].get("children", [])
    require(
        len(def_children) == 4
        and def_children[0].get("edge") == "receiver"
        and def_children[0]["node"].get("kind") == "Crystal::Var"
        and def_children[0]["node"].get("fields", {}).get("name") == "self"
        and def_children[-1].get("edge") == "body"
        and def_children[-1]["node"].get("kind") == "Crystal::Case",
        "Pin AST direct-self method route changed",
    )
    return source, capture


def candidate_input(source: bytes) -> dict[str, Any]:
    return {"source": source.decode("utf-8"), "source_sha256": sha256(source)}


def pin_adapter(source: bytes, capture: dict[str, Any]) -> dict[str, Any]:
    pin = capture["pin"]
    return {
        "schema": 1,
        "profile": PROFILE,
        "source": source.decode("utf-8"),
        "source_sha256": sha256(source),
        "pin": {
            "commit": pin["commit"],
            "parse_mode": pin["parse_mode"],
            "ast": pin["ast"],
            "node_count": pin["node_count"],
        },
    }


def wire_range(value: list[int] | None) -> dict[str, Any] | None:
    if value is None:
        return None
    require(
        type(value) is list and len(value) == 2 and all(type(part) is int for part in value),
        "candidate span is not an exact byte range",
    )
    return {"revision_ref": "r0", "start_byte": value[0], "end_byte": value[1]}


def wire_literal(value: Any) -> dict[str, Any] | None:
    if value is None:
        return None
    require(type(value) is dict and type(value.get("kind")) is str, "candidate integer literal is malformed")
    kind = value["kind"]
    numeric_type = "UInt64" if kind == "DecimalUInt64" else "Int64"
    return {
        "kind": kind,
        "raw_spelling": value["raw_spelling"],
        "value": {"type": numeric_type, "decimal": str(value["value"])},
    }


def candidate_tree(candidate_root: dict[str, Any]) -> tuple[dict[str, Any], list[list[int]], list[tuple[int, int]]]:
    by_ref: dict[int, dict[str, Any]] = {}
    pending = [candidate_root]
    while pending:
        node = pending.pop()
        ref = node.get("ref")
        require(type(ref) is int and ref not in by_ref, "candidate node refs are duplicate or malformed")
        by_ref[ref] = node
        children = node.get("children")
        require(type(children) is list, "candidate node children are malformed")
        pending.extend(reversed(children))
    require(set(by_ref) == set(range(len(by_ref))), "candidate refs are not dense")
    rows: list[dict[str, Any]] = []
    slots: list[list[int]] = []
    spans: list[tuple[int, int]] = []
    for ref in range(len(by_ref)):
        raw = by_ref[ref]
        span = wire_range(raw.get("span"))
        require(span is not None, f"candidate node {ref} omitted its span")
        spans.append((span["start_byte"], span["end_byte"]))
        children = raw["children"]
        child_slots: list[int] = []
        for child in children:
            child_ref = child.get("ref")
            require(type(child_ref) is int and child_ref in by_ref, "candidate child ref is malformed")
            child_slots.append(child_ref)
        slots.append(child_slots)
        rows.append({
            "ref": {"arena_ref": "a0", "slot": ref},
            "kind": raw.get("kind"),
            "span": span,
            "name": raw.get("name"),
            "value": raw.get("value"),
            "call_form": raw.get("call_form"),
            "name_span": wire_range(raw.get("name_span")),
            "path_is_absolute": raw.get("path_is_absolute", False),
            "is_struct": raw.get("is_struct", False),
            "is_abstract": raw.get("is_abstract", False),
            "visibility": raw.get("visibility"),
            "end_span": wire_range(raw.get("end_span")),
            "integer_literal": wire_literal(raw.get("integer_literal")),
            "header_span": wire_range(raw.get("header_span")),
            "children": [{"arena_ref": "a0", "slot": child} for child in child_slots],
            "block_parameters": raw.get("block_parameters", []),
        })
    return {
        "revision_ref": "r0",
        "arena_ref": "a0",
        "root": {"arena_ref": "a0", "slot": candidate_root["ref"]},
        "allocated_node_count": len(rows),
        "nodes": rows,
    }, slots, spans


def parent_tables(child_slots: list[list[int]]) -> tuple[list[int], list[int]]:
    parents = [-1] * len(child_slots)
    parent_slots = [-1] * len(child_slots)
    for parent, children in enumerate(child_slots):
        for position, child in enumerate(children):
            require(type(child) is int and 0 <= child < len(child_slots), "mutation child ref is malformed")
            require(parents[child] == -1, "mutation introduced a shared child")
            parents[child] = parent
            parent_slots[child] = position
    return parents, parent_slots


def ancestor_slots(child_slots: list[list[int]], node: int) -> set[int]:
    parents, _ = parent_tables(child_slots)
    result: set[int] = set()
    current = parents[node]
    while current >= 0:
        result.add(current)
        current = parents[current]
    return result


def remap_span_ranges(value: Any, position: int, width: int, slot: int, end_ancestors: set[int]) -> Any:
    if isinstance(value, dict):
        if type(value.get("start_byte")) is int and type(value.get("end_byte")) is int:
            updated = dict(value)
            if updated["start_byte"] >= position:
                updated["start_byte"] += width
            if updated["end_byte"] > position or (
                updated["end_byte"] == position and slot in end_ancestors
            ):
                updated["end_byte"] += width
            return updated
        return {
            key: remap_span_ranges(child, position, width, slot, end_ancestors)
            for key, child in value.items()
        }
    if isinstance(value, list):
        return [remap_span_ranges(child, position, width, slot, end_ancestors) for child in value]
    return value


def rebuild_tree(
    nodes: list[dict[str, Any]], child_slots: list[list[int]], root: int,
) -> tuple[list[dict[str, Any]], list[list[int]], list[tuple[int, int]], int]:
    new_nodes: list[dict[str, Any]] = []
    new_children: list[list[int]] = []
    new_spans: list[tuple[int, int]] = []
    active: set[int] = set()
    seen: set[int] = set()

    def visit(old: int) -> int:
        require(old not in active and old not in seen, "mutation introduced a cycle or shared node")
        active.add(old)
        child_map = [visit(child) for child in child_slots[old]]
        active.remove(old)
        seen.add(old)
        row = copy.deepcopy(nodes[old])
        arena = row["ref"]["arena_ref"]
        new_slot = len(new_nodes)
        row["ref"] = {"arena_ref": arena, "slot": new_slot}
        row["children"] = [{"arena_ref": arena, "slot": child} for child in child_map]
        new_nodes.append(row)
        new_children.append(child_map)
        span = row["span"]
        new_spans.append((span["start_byte"], span["end_byte"]))
        return new_slot

    new_root = visit(root)
    require(len(seen) == len(nodes), "mutation orphaned a candidate node")
    require(new_root == len(new_nodes) - 1, "mutation root is not the final allocation")
    return new_nodes, new_children, new_spans, new_root


def case_arm_slots(nodes: list[dict[str, Any]], child_slots: list[list[int]]) -> tuple[int, list[int]]:
    cases = [index for index, node in enumerate(nodes) if node.get("kind") == "Case"]
    require(len(cases) == 1, "candidate tree has no unique Case for local source controls")
    case_index = cases[0]
    arms = child_slots[case_index][1:]
    require(len(arms) == CASE_WHEN_COUNT + 1, "candidate Case arm count changed")
    return case_index, arms


def raw_case_and_arms(root: dict[str, Any]) -> tuple[dict[str, Any], list[dict[str, Any]]]:
    pending = [root]
    cases: list[dict[str, Any]] = []
    while pending:
        node = pending.pop()
        if node.get("kind") == "Case":
            cases.append(node)
        children = node.get("children")
        require(type(children) is list, "raw candidate node children are malformed")
        pending.extend(reversed(children))
    require(len(cases) == 1, "raw candidate tree has no unique Case")
    children = cases[0]["children"]
    require(type(children) is list and len(children) == CASE_WHEN_COUNT + 2, "raw Case arm count changed")
    return cases[0], children[1:]


def shift_raw_spans(value: Any, position: int, width: int) -> Any:
    """Shift candidate source ranges after one synthetic source insertion."""
    if type(value) is dict:
        shifted = copy.deepcopy(value)
        for field in ("span", "name_span", "end_span", "header_span"):
            span = shifted.get(field)
            if type(span) is list and len(span) == 2 and all(type(part) is int for part in span):
                start, end = span
                shifted[field] = [
                    start + width if start >= position else start,
                    end + width if end > position else end,
                ]
        if type(shifted.get("children")) is list:
            shifted["children"] = [shift_raw_spans(child, position, width) for child in shifted["children"]]
        return shifted
    if type(value) is list:
        return [shift_raw_spans(item, position, width) for item in value]
    return value


def insert_case_gap_bytes(
    source: bytes,
    root: dict[str, Any],
    *,
    arm_kind: str,
    inserted: bytes,
) -> tuple[bytes, dict[str, Any]]:
    """Create one local source-gap forgery while keeping AST ranges paired."""
    _case, arms = raw_case_and_arms(root)
    if arm_kind == "then":
        arm = arms[0]
        header, body = arm["children"]
        body_children = body["children"]
        require(type(body_children) is list and body_children, "first WhenBody has no statement")
        header_end = header["span"][1]
        body_start = body_children[0]["span"][0]
        marker = source.find(b"then", header_end, body_start)
        require(marker >= 0, "first WhenArm has no exact then token")
        position = marker + len(b"then")
    elif arm_kind == "else":
        arm = arms[-1]
        marker_span = arm.get("name_span")
        require(type(marker_span) is list and len(marker_span) == 2, "ElseArm marker span is missing")
        position = marker_span[1]
    else:
        raise CheckError(f"unsupported local Case gap arm: {arm_kind}")
    changed_source = source[:position] + inserted + source[position:]
    changed_root = shift_raw_spans(root, position, len(inserted))
    return changed_source, changed_root


def projector_gap_control(
    normalizer: Any,
    name: str,
    source: bytes,
    raw_root: dict[str, Any],
) -> dict[str, Any]:
    case, _arms = raw_case_and_arms(raw_root)
    projector = normalizer.SourceSpanProjector(
        source,
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
        case_schema=CASE_SCHEMA,
        visibility_receiver_method_schema=VISIBILITY_SCHEMA,
        profile=PROFILE,
    )
    try:
        normalizer._project_case(projector, case, "method-statement")
    except normalizer.ProjectionError as error:
        message = str(error)
        require(
            any(fragment in message for fragment in ("horizontal", "line break", "trivia", "inline")),
            f"{name} projector refused at an unrelated seam: {message}",
        )
        return {"name": name, "result": "refused", "error": message}
    raise CheckError(f"{name} unexpectedly passed the Case projector source-gap guard")


def source_gap_controls(
    validator: Any,
    normalizer: Any,
    source: bytes,
    raw_root: dict[str, Any],
) -> dict[str, Any]:
    controls = [
        ("then_lf_before_body", "then", b"\n      "),
        ("then_trailing_comment_body_forgery", "then", b" # forged body"),
        ("else_trailing_comment_body_forgery", "else", b" # forged body"),
    ]
    wire_results: list[dict[str, Any]] = []
    projector_results: list[dict[str, Any]] = []
    for name, arm_kind, inserted in controls:
        changed_source, changed_root = insert_case_gap_bytes(
            source, raw_root, arm_kind=arm_kind, inserted=inserted,
        )
        wire_tree, child_slots, spans = candidate_tree(changed_root)
        wire_results.append(helper_control(
            validator,
            name,
            changed_source,
            wire_tree["nodes"],
            child_slots,
            spans,
            "visibility Case is not on its exact direct method/Case-arm source route",
        ))
        projector_results.append(projector_gap_control(
            normalizer, name, changed_source, changed_root,
        ))
    return {
        "scope": "source-gap mutations of the authenticated Case candidate at the local projector and wire-helper seams; not Parser or full-root Pin results",
        "wire": wire_results,
        "projector": projector_results,
    }


def inline_second_statement_control(
    source: bytes,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    root: int,
    spans: list[tuple[int, int]],
) -> tuple[bytes, list[dict[str, Any]], list[list[int]], list[tuple[int, int]]]:
    _case, arms = case_arm_slots(nodes, child_slots)
    first_arm = arms[0]
    header, body = child_slots[first_arm]
    require(nodes[body].get("kind") == "WhenBody" and len(child_slots[body]) == 1, "first arm is not a one-statement WhenBody")
    old_child = child_slots[body][0]
    require(nodes[old_child].get("kind") == "NumberLiteral", "first arm body is not a number literal")
    header_end = nodes[header]["span"]["end_byte"]
    body_start = spans[old_child][0]
    require(b"then" in source[header_end:body_start], "first fixture arm is no longer inline")
    position = spans[old_child][1]
    inserted = b"\n      123"
    changed_source = source[:position] + inserted + source[position:]
    width = len(inserted)
    end_ancestors = ancestor_slots(child_slots, old_child)
    changed_nodes = [
        remap_span_ranges(copy.deepcopy(row), position, width, slot, end_ancestors)
        for slot, row in enumerate(nodes)
    ]
    changed_spans = [
        (row["span"]["start_byte"], row["span"]["end_byte"])
        for row in changed_nodes
    ]
    added = copy.deepcopy(changed_nodes[old_child])
    new_slot = len(changed_nodes)
    added.update({
        "ref": {"arena_ref": "a0", "slot": new_slot},
        "kind": "NumberLiteral",
        "span": {
            "revision_ref": "r0",
            "start_byte": position + width - 3,
            "end_byte": position + width,
        },
        "name": None,
        "value": "123",
        "call_form": None,
        "name_span": None,
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "visibility": None,
        "end_span": None,
        "integer_literal": {
            "kind": "Decimal",
            "raw_spelling": "123",
            "value": {"type": "Int64", "decimal": "123"},
        },
        "header_span": None,
        "children": [],
        "block_parameters": [],
    })
    changed_nodes.append(added)
    changed_spans.append((position + width - 3, position + width))
    changed_children = copy.deepcopy(child_slots) + [[]]
    changed_children[body] = [*changed_children[body], new_slot]
    rebuilt = rebuild_tree(changed_nodes, changed_children, root)
    return changed_source, rebuilt[0], rebuilt[1], rebuilt[2]


def cross_arm_source_transplant_control(
    nodes: list[dict[str, Any]], child_slots: list[list[int]], root: int,
) -> tuple[list[dict[str, Any]], list[list[int]], list[tuple[int, int]]]:
    _case, arms = case_arm_slots(nodes, child_slots)
    first_arm, second_arm = arms[:2]
    first_header, first_body = child_slots[first_arm]
    _second_header, second_body = child_slots[second_arm]
    require(
        len(child_slots[first_body]) == len(child_slots[second_body]) == 1,
        "cross-arm source transplant requires one direct expression in each source arm",
    )
    donor = child_slots[second_body][0]
    require(nodes[donor].get("kind") == "NumberLiteral", "cross-arm donor is not a NumberLiteral")
    donor_span = nodes[donor]["span"]
    require(type(donor_span) is dict, "cross-arm donor lacks a source span")
    first_statement = child_slots[first_body][0]
    require(nodes[first_statement].get("kind") == "NumberLiteral", "first-arm expression is not a NumberLiteral")
    forged_rows = copy.deepcopy(nodes)
    original_ref = copy.deepcopy(forged_rows[first_statement]["ref"])
    original_children = copy.deepcopy(forged_rows[first_statement]["children"])
    forged_rows[first_statement] = copy.deepcopy(nodes[donor])
    forged_rows[first_statement]["ref"] = original_ref
    forged_rows[first_statement]["children"] = original_children
    header_span = forged_rows[first_header]["span"]
    forged_rows[first_body]["span"] = copy.deepcopy(donor_span)
    forged_rows[first_arm]["span"] = {
        "revision_ref": "r0",
        "start_byte": header_span["start_byte"],
        "end_byte": donor_span["end_byte"],
    }
    rows, children, spans, _new_root = rebuild_tree(forged_rows, copy.deepcopy(child_slots), root)
    return rows, children, spans


def helper_control(
    validator: Any,
    name: str,
    source: bytes,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    spans: list[tuple[int, int]],
    expected: str | None,
) -> dict[str, Any]:
    try:
        validator.validate_case_visibility_wire(nodes, child_slots, spans, source)
    except validator.CaseVisibilityWireError as error:
        message = str(error)
        require(expected is not None and expected in message, f"{name} refused at an unexpected seam: {message}")
        return {"name": name, "result": "refused", "error": message}
    if expected is not None:
        raise CheckError(f"{name} unexpectedly passed the source-owned Case helper")
    return {"name": name, "result": "accepted"}


def source_owned_controls(
    validator: Any,
    normalizer: Any,
    source: bytes,
    nodes: list[dict[str, Any]],
    child_slots: list[list[int]],
    spans: list[tuple[int, int]],
    root: int,
    raw_root: dict[str, Any],
) -> dict[str, Any]:
    baseline = helper_control(validator, "baseline", source, nodes, child_slots, spans, None)

    retagged = copy.deepcopy(nodes)
    case_index = next(index for index, row in enumerate(retagged) if row.get("kind") == "Case")
    retagged[case_index]["kind"] = "Nop"
    case_retag = helper_control(
        validator, "retagged_case_breaks_owner_authentication", source, retagged, copy.deepcopy(child_slots), spans,
        "visibility-wrapped Case requires an authenticated nominal method",
    )

    wrong_owner = copy.deepcopy(nodes)
    wrapper_index = next(index for index, row in enumerate(wrong_owner) if row.get("kind") == "VisibilityModifier")
    wrong_owner[wrapper_index]["visibility"] = "Public"
    owner_control = helper_control(
        validator, "visibility_owner_retagged", source, wrong_owner, copy.deepcopy(child_slots), spans,
        "visibility-wrapped Case requires an authenticated nominal method",
    )

    extra_source, extra_nodes, extra_children, extra_spans = inline_second_statement_control(
        source, nodes, child_slots, root, spans,
    )
    inline_control = helper_control(
        validator, "inline_then_second_direct_statement", extra_source,
        extra_nodes, extra_children, extra_spans,
        "visibility Case is not on its exact direct method/Case-arm source route",
    )

    transplant_nodes, transplant_children, transplant_spans = cross_arm_source_transplant_control(
        nodes, child_slots, root,
    )
    transplant_control = helper_control(
        validator, "first_arm_borrows_next_arm_source_expression", source,
        transplant_nodes, transplant_children, transplant_spans,
        "visibility Case is not on its exact direct method/Case-arm source route",
    )
    gap_controls = source_gap_controls(validator, normalizer, source, raw_root)
    return {
        "scope": "direct source-ownership helper calls on authenticated candidate rows; the retagged-Case control is rejected by method-owner authentication, not an independent completeness assertion; mutations do not claim Parser or full-root Pin results",
        "baseline": baseline,
        "mutations": [case_retag, owner_control, inline_control, transplant_control],
        "source_gap_controls": gap_controls,
    }


def selector_isolation_controls(
    normalizer: Any, candidate_path: Path, adapter_path: Path,
) -> dict[str, Any]:
    # The original Case-only tuple remains admitted. Its five-fixture checker
    # is still a separate gate step; this control protects the shared profile.
    normalizer.validate_fixture_profile(
        PROFILE,
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
        property_schema=None,
        case_schema=CASE_SCHEMA,
    )
    cases = [
        (
            "combined_missing_visibility_selector",
            {"visibility_receiver_method_schema": None},
            "visibility-wrapped receiver MethodDef is outside this exact SourceSpan grammar",
        ),
        (
            "combined_wrong_visibility_selector",
            {"visibility_receiver_method_schema": "visibility-receiver-method-v2"},
            "unknown visibility receiver method projection schema: visibility-receiver-method-v2",
        ),
        (
            "combined_wrong_ast_schema",
            {"ast_field_schema": "generic-types-v2"},
            "visibility-receiver-method-v1 requires its isolated full-AST fixture profile",
        ),
        (
            "combined_extra_index_read_selector",
            {"index_read_schema": "index-read-v1"},
            "visibility-receiver-method-v1 requires its isolated full-AST fixture profile",
        ),
    ]
    refused: list[dict[str, str]] = []
    for name, overrides, expected in cases:
        options: dict[str, Any] = {
            "profile": PROFILE,
            "def_field_schema": DEF_SCHEMA,
            "ast_field_schema": AST_SCHEMA,
            "visibility_receiver_method_schema": VISIBILITY_SCHEMA,
            "case_schema": CASE_SCHEMA,
        }
        options.update(overrides)
        try:
            normalizer.compare_files(candidate_path, adapter_path, **options)
        except normalizer.ProjectionError as error:
            message = str(error)
            require(expected in message, f"{name} refused at an unrelated seam: {message}")
            refused.append({"name": name, "result": "refused", "error": message})
        else:
            raise CheckError(f"{name} unexpectedly passed selector isolation")
    return {
        "case_only_component_tuple": "admitted",
        "existing_case_only_checker": "unchanged; exercised by its separate gate step",
        "combined_refusals": refused,
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--output-root", required=True, type=Path)
    args = parser.parse_args()
    output_root = args.output_root.expanduser().absolute()
    require(not output_root.exists() and not output_root.is_symlink(), f"output root already exists: {output_root}")
    output_root.mkdir(parents=True, mode=0o700)
    run_dir = output_root / "visibility_self_case_inline"
    run_dir.mkdir(mode=0o700)
    record: dict[str, Any] = {
        "schema": "adamas-visibility-self-case-inline-projection-check/v1",
        "status": "RUNNING",
        "selectors": {
            "profile": PROFILE,
            "def_field_schema": DEF_SCHEMA,
            "ast_field_schema": AST_SCHEMA,
            "visibility_receiver_method_schema": VISIBILITY_SCHEMA,
            "case_schema": CASE_SCHEMA,
        },
        "limits": {"crystal_child_seconds": MAX_CHILD_SECONDS},
    }
    before: dict[str, dict[str, Any]] | None = None
    try:
        before = input_snapshot()
        record["input_before"] = before
        source, capture = verify_pin_capture()
        source_input_path = run_dir / "candidate-input.json"
        adapter_path = run_dir / "pin-adapter.json"
        candidate_path = run_dir / "candidate-wire.json"
        write_json_once(source_input_path, candidate_input(source))
        write_json_once(adapter_path, pin_adapter(source, capture))

        runner = load_module(RUNNER, "_visibility_self_case_runner")
        normalizer = load_module(NORMALIZER, "_visibility_self_case_normalizer")
        wire = load_module(WIRE, "_visibility_self_case_wire")
        validator = load_module(CASE_VALIDATOR, "_visibility_self_case_wire_validator")
        schema_bytes = SCHEMA_PATH.read_bytes()
        schema = strict_json(schema_bytes, "candidate schema")

        with tempfile.TemporaryDirectory(prefix="visibility-self-case-crystal-", dir=run_dir) as temporary:
            env = crystal_environment(Path(temporary))
            command = [str(CRYSTAL), str(CANDIDATE_WIRE), str(source_input_path), str(candidate_path), WIRE_AST_FIELD_SCHEMA]
            child = runner.run_bounded(
                command,
                cwd=ROOT,
                env=env,
                timeout=MAX_CHILD_SECONDS,
                label="visibility self Case candidate wire",
            )
        stdout = child.stdout.encode("utf-8")
        stderr = child.stderr.encode("utf-8")
        write_once(run_dir / "candidate.stdout", stdout)
        write_once(run_dir / "candidate.stderr", stderr)
        require(child.returncode == 0, f"candidate wire exited {child.returncode}: {child.stderr[-1000:]}")
        require(candidate_path.is_file() and not candidate_path.is_symlink(), "candidate wire output is missing")

        candidate = strict_json(candidate_path.read_bytes(), "candidate wire output")
        require(candidate.get("schema") == 1 and candidate.get("candidate") == "AdamasV2", "candidate wire header changed")
        cases = candidate.get("cases")
        require(type(cases) is list and len(cases) == 1, "candidate wire row count changed")
        row = cases[0]
        require(row.get("name") == "source-span" and row.get("status") == "Complete", "candidate wire did not emit a complete source-span row")
        tree_wrapper = row.get("tree")
        require(
            type(tree_wrapper) is dict
            and tree_wrapper.get("source_sha256") == SOURCE_SHA256
            and type(tree_wrapper.get("root")) is dict
            and type(tree_wrapper.get("node_count")) is int,
            "candidate wire source identity or tree is malformed",
        )
        tree, child_slots, spans = candidate_tree(tree_wrapper["root"])
        require(tree["allocated_node_count"] == tree_wrapper["node_count"], "candidate node count differs from its row")
        wire._validate_tree(tree, source_bytes=source, schema=schema)

        projection = normalizer.compare_files(
            candidate_path,
            adapter_path,
            profile=PROFILE,
            def_field_schema=DEF_SCHEMA,
            ast_field_schema=AST_SCHEMA,
            visibility_receiver_method_schema=VISIBILITY_SCHEMA,
            case_schema=CASE_SCHEMA,
        )
        require(projection.get("projected_node_count") == PIN_NODE_COUNT, "combined projection differs from the 46-node Pin AST")
        require(
            projection.get("candidate_refs_seen") == tree_wrapper["node_count"],
            "combined projection did not account for every candidate ref",
        )
        controls = source_owned_controls(
            validator,
            normalizer,
            source,
            tree["nodes"],
            child_slots,
            spans,
            tree["root"]["slot"],
            tree_wrapper["root"],
        )
        selector_controls = selector_isolation_controls(normalizer, candidate_path, adapter_path)

        after = input_snapshot()
        require(before == after, "source, fixtures, tools, schema, or compiler changed during the check")
        record.update({
            "fixture": {
                "path": str(FIXTURE.relative_to(ROOT)),
                "bytes": len(source),
                "sha256": SOURCE_SHA256,
                "pin_capture_sha256": PIN_CAPTURE_SHA256,
                "pin_root_kind": capture["pin"]["root_kind"],
                "pin_node_count": capture["pin"]["node_count"],
                "case_when_count": CASE_WHEN_COUNT,
            },
            "candidate": {
                "status": row["status"],
                "node_count": tree_wrapper["node_count"],
                "stdout_sha256": sha256(stdout),
                "stderr_bytes": len(stderr),
            },
            "projection": projection,
            "source_owned_wire_controls": controls,
            "selector_isolation_controls": selector_controls,
            "input_before": before,
            "input_after": after,
            "inputs_stable": True,
            "result": "PASS",
            "status": "PASS",
        })
        write_json_once(output_root / "result.json", record)
        wire_refusal_count = (
            len(controls["mutations"])
            + len(controls["source_gap_controls"]["wire"])
        )
        print(json.dumps({
            "result": "PASS",
            "pin_nodes": PIN_NODE_COUNT,
            "when_arms": CASE_WHEN_COUNT,
            "wire_refusal_controls": wire_refusal_count,
            "projector_gap_refusals": len(controls["source_gap_controls"]["projector"]),
            "selector_refusals": len(selector_controls["combined_refusals"]),
            "output": str(output_root / "result.json"),
        }, sort_keys=True))
        return 0
    except Exception as error:
        record["failure"] = f"{type(error).__name__}: {error}"
        if before is not None:
            try:
                record["input_after"] = input_snapshot()
                record["inputs_stable"] = record["input_before"] == record["input_after"]
            except Exception as snapshot_error:
                record["snapshot_failure"] = f"{type(snapshot_error).__name__}: {snapshot_error}"
        try:
            write_json_once(output_root / "result.json", record)
        except FileExistsError:
            pass
        raise


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except CheckError as error:
        print(f"visibility self Case projection check failed: {error}", file=sys.stderr)
        raise SystemExit(1)
