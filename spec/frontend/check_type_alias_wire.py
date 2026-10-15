#!/usr/bin/env python3
"""Exercise the V5 TypeAlias wire boundary with authenticated synthetic trees.

This is a wire-admission test, not a parser or Pin-equivalence claim. It keeps
the source bytes and candidate spans paired, then asks the integrated V5 wire
validator to accept or refuse each complete artifact.
"""
from __future__ import annotations

import hashlib
import importlib.util
import json
from pathlib import Path
import sys
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
SCHEMA_PATH = ROOT / "tools/candidate/source_closure_candidate_schema_v5.json"
HISTORICAL_SCHEMA_PATH = ROOT / "tools/candidate/schema_history/source_closure_candidate_schema_v5.c29d791c5c57033801a3062f800b4f1a1e2f826c4e8ecd11358360851bf2067c.json"
EXPECTED_ACTIVE_SCHEMA_SHA256 = "1c65fd0292f09014f6f25e6591e3b725800b0bb1dd4cd495ab0ffa8620140578"
EXPECTED_HISTORICAL_SCHEMA_SHA256 = "c29d791c5c57033801a3062f800b4f1a1e2f826c4e8ecd11358360851bf2067c"
WIRE_PATH = ROOT / "tools/candidate/source_closure_candidate_tree/wire.py"
MANIFEST = "a" * 64
CLOSURE = "b" * 64
HEAD = "c" * 40
PIN = {"version": "1.21.1", "commit": "d" * 40, "tree": "e" * 40}
MEMBER_PATH = "spec/alias_wire_probe.cr"


def fail(message: str) -> None:
    raise AssertionError(message)


def sha256(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def load_wire():
    spec = importlib.util.spec_from_file_location("_type_alias_wire_integrated_v5", WIRE_PATH)
    if spec is None or spec.loader is None:
        fail("integrated V5 wire module cannot be loaded")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(spec.name, None)
        raise
    if not callable(getattr(module, "validate_artifact_bytes", None)):
        fail("integrated V5 wire module has no artifact validator")
    return module


def node(kind: str, start: int, end: int, children: list[int] | None = None,
         *, name: str | None = None, absolute: bool = False) -> dict[str, Any]:
    slot = len(NODES)
    NODES.append({
        "ref": {"arena_ref": "a0", "slot": slot},
        "kind": kind,
        "span": {"revision_ref": "r0", "start_byte": start, "end_byte": end},
        "name": name,
        "value": None,
        "call_form": None,
        "name_span": None,
        "path_is_absolute": absolute,
        "is_struct": False,
        "is_abstract": False,
        "visibility": None,
        "end_span": None,
        "integer_literal": None,
        "header_span": None,
        "children": [{"arena_ref": "a0", "slot": child} for child in (children or [])],
        "block_parameters": [],
    })
    return slot


def skip_horizontal(source: bytes, cursor: int) -> int:
    while cursor < len(source) and source[cursor] in (0x20, 0x09):
        cursor += 1
    return cursor


def skip_syntax_trivia(source: bytes, cursor: int) -> int:
    while cursor < len(source):
        byte = source[cursor]
        if byte in (0x20, 0x09, 0x0A):
            cursor += 1
        elif byte == 0x0D and source[cursor:cursor + 2] == b"\r\n":
            cursor += 2
        elif byte == 0x23:
            newline = source.find(b"\n", cursor)
            if newline < 0:
                return len(source)
            cursor = newline + 1
        else:
            break
    return cursor


def add_path(source: bytes, start: int) -> tuple[int, int, int]:
    absolute = source[start:start + 2] == b"::"
    cursor = start + (2 if absolute else 0)
    if absolute:
        cursor = skip_horizontal(source, cursor)
    segment_slots: list[int] = []
    segment_start = cursor
    while cursor < len(source):
        if source[cursor:cursor + 2] == b"::":
            if cursor == segment_start:
                fail("probe builder encountered an empty Path segment")
            text = source[segment_start:cursor].decode("utf-8", "strict")
            segment_slots.append(node("PathSegment", segment_start, cursor, name=text))
            cursor = skip_horizontal(source, cursor + 2)
            segment_start = cursor
            continue
        if source[cursor] in b" \t\r\n#|?()":
            break
        cursor += 1
    if cursor == segment_start:
        fail("probe builder could not find a Path segment")
    text = source[segment_start:cursor].decode("utf-8", "strict")
    segment_slots.append(node("PathSegment", segment_start, cursor, name=text))
    path_slot = node("Path", start, cursor, segment_slots, absolute=absolute)
    return path_slot, start, cursor


def make_artifact(source: bytes, *, root_kind: str = "ModuleDef", extra_body: bool = False,
                  double_pipe: bool = False) -> tuple[bytes, dict[str, Any]]:
    global NODES
    NODES = []
    alias_start = source.find(b"alias")
    if alias_start < 0:
        fail("probe source has no alias token")
    name_start = skip_horizontal(source, alias_start + len(b"alias"))
    name_ref, _, name_end = add_path(source, name_start)
    equals = source.find(b"=", name_end)
    if equals < 0:
        fail("probe source has no assignment marker")
    rhs_start = equals + 1
    if source[rhs_start:rhs_start + 1] in (b"=", b">", b"~"):
        rhs_start += 1
    rhs_start = skip_horizontal(source, rhs_start)
    first_ref, first_start, first_end = add_path(source, rhs_start)
    after_first = skip_syntax_trivia(source, first_end)
    value_ref = first_ref
    value_start, value_end = first_start, first_end
    if source[after_first:after_first + 1] == b"|":
        second_start = skip_syntax_trivia(source, after_first + 1)
        if double_pipe and source[second_start:second_start + 1] == b"|":
            second_start = skip_syntax_trivia(source, second_start + 1)
        second_ref, _, second_end = add_path(source, second_start)
        value_start, value_end = first_start, second_end
        value_ref = node("UnionType", value_start, value_end, [first_ref, second_ref])

    alias_ref = node("TypeAlias", alias_start, value_end, [name_ref, value_ref])
    body_ref = node("NominalBody", alias_start, value_end, [alias_ref])
    module_header = source.find(b"module ")
    if module_header < 0:
        fail("probe source has no module declaration")
    module_name_start = module_header + len(b"module ")
    module_name_ref = node("PathSegment", module_name_start, module_name_start + 1, name="M")
    module_path_ref = node("Path", module_name_start, module_name_start + 1, [module_name_ref])
    module_children = [module_path_ref, body_ref]
    if extra_body:
        module_children.append(node("NominalBody", len(source), len(source)))
    root_ref = node(root_kind, 0, len(source), module_children)
    if root_ref != len(NODES) - 1:
        fail("probe builder did not allocate a final tree root")
    tree = {
        "revision_ref": "r0",
        "arena_ref": "a0",
        "root": {"arena_ref": "a0", "slot": root_ref},
        "allocated_node_count": len(NODES),
        "nodes": NODES,
    }
    schema_raw = SCHEMA_PATH.read_bytes()
    schema = json.loads(schema_raw.decode("utf-8", "strict"))
    capture = {
        "manifest_sha256": MANIFEST,
        "closure_sha256": CLOSURE,
        "head": HEAD,
        "pin": PIN,
        "schema_sha256": sha256(schema_raw),
        "candidate_schema_id": "adamas-v2-candidate-syntax-graph/v5",
        "candidate_schema_version": 5,
    }
    member = {"order": 0, "path": MEMBER_PATH, "bytes": len(source), "sha256": sha256(source)}
    doc = {
        "schema": "adamas-v2-candidate-syntax-graph/v5",
        "candidate": "AdamasV2",
        "capture": capture,
        "member": member,
        "source_unit": {
            "workspace_id": "adamas-v2-source-closure",
            "uri": f"source-closure://{MANIFEST}/{MEMBER_PATH}",
            "resolution_root_id": f"closure:{CLOSURE}",
        },
        "parse": {"status": "Complete", "issue": None},
        "projection": {"status": "Complete", "issue": None},
        "tree": tree,
    }
    return json.dumps(doc, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8"), {
        "raw": source, "member": member, "capture": capture, "schema": schema, "tree": tree,
    }


def validate(wire: Any, artifact: tuple[bytes, dict[str, Any]]) -> None:
    raw, bound = artifact
    wire.validate_artifact_bytes(
        raw,
        expected_sha256=sha256(raw),
        expected_member=bound["member"],
        capture=bound["capture"],
        schema=bound["schema"],
        source_bytes=bound["raw"],
        candidate_schema_id=wire.CANDIDATE_SCHEMA_ID_V5,
    )


def rejected(wire: Any, label: str, artifact: tuple[bytes, dict[str, Any]]) -> None:
    try:
        validate(wire, artifact)
    except wire.CandidateWireError as exc:
        if "TypeAlias transport is invalid" not in str(exc):
            fail(f"{label} was refused outside the TypeAlias validator: {exc}")
        return
    fail(f"{label} unexpectedly passed the V5 wire validator")


def main() -> int:
    current_raw = SCHEMA_PATH.read_bytes()
    if sha256(current_raw) != EXPECTED_ACTIVE_SCHEMA_SHA256:
        fail("active V5 schema map differs from the current 82-kind TupleLiteral epoch")
    schema = json.loads(current_raw.decode("utf-8"))
    kinds = schema.get("enum_domains", {}).get("SyntaxNodeKind")
    historical_raw = HISTORICAL_SCHEMA_PATH.read_bytes()
    if sha256(historical_raw) != EXPECTED_HISTORICAL_SCHEMA_SHA256:
        fail("immutable c29d predecessor schema map differs from its raw digest")
    historical = json.loads(historical_raw.decode("utf-8"))
    historical_kinds = historical.get("enum_domains", {}).get("SyntaxNodeKind")
    if (
        type(kinds) is not list
        or len(kinds) != 82
        or len(set(kinds)) != 82
        or type(historical_kinds) is not list
        or len(historical_kinds) != 80
        or len(set(historical_kinds)) != 80
        or historical_kinds[76] != "TypeAlias"
        or historical_kinds[77:] != ["BeginRescue", "RescueArm", "RescueTypeList"]
        or kinds[:80] != historical_kinds
        or kinds[80:] != ["RangeLiteral", "TupleLiteral"]
    ):
        fail(
            "active V5 schema is not the exact append-only 82-kind TupleLiteral successor of immutable c29d"
        )
    wire = load_wire()

    basic = b"module M\n  alias T = SomeType\nend\n"
    validate(wire, make_artifact(basic))

    # Parser-facing transport accepts horizontal trivia, Unicode constants,
    # absolute/qualified paths, and complete syntax trivia around a union pipe.
    broad = "module M\n\talias\tΔelta\t=\t::Ωmega::\tБета\t| # arm note\n\tГамма\nend\n".encode("utf-8")
    validate(wire, make_artifact(broad))

    rejects = [
        ("class_owner", make_artifact(basic, root_kind="ClassDef")),
        ("nonfinal_module_body", make_artifact(basic, extra_body=True)),
        ("qualified_alias_name", make_artifact(b"module M\n  alias T::Nested = SomeType\nend\n")),
        ("comment_in_assignment_corridor", make_artifact(b"module M\n  alias T # gap\n    = SomeType\nend\n")),
        ("double_pipe", make_artifact(b"module M\n  alias T = A || B\nend\n", double_pipe=True)),
        ("equality_assignment", make_artifact(b"module M\n  alias T == A\nend\n")),
        ("arrow_assignment", make_artifact(b"module M\n  alias T => A\nend\n")),
        ("match_assignment", make_artifact(b"module M\n  alias T =~ A\nend\n")),
        ("keyword_suffix_boundary", make_artifact(b"module M\n  xalias T = A\nend\n")),
    ]
    for label, artifact in rejects:
        rejected(wire, label, artifact)

    # The shape layer rejects type constructors and union arms outside the
    # closed Alias RHS grammar even when the generic transport fields exist.
    non_path = make_artifact(b"module M\n  alias T = A | B\nend\n")
    non_path_doc = json.loads(non_path[0].decode("utf-8"))
    union = next(row for row in non_path_doc["tree"]["nodes"] if row["kind"] == "UnionType")
    union["children"][0]["slot"] = union["children"][1]["slot"]
    non_path_doc["tree"]["nodes"][union["children"][1]["slot"]]["kind"] = "GenericType"
    # Restore the first edge to a distinct path node so the generic one-parent
    # topology stays valid; TypeAlias shape then rejects its non-Path arm.
    _, original = make_artifact(b"module M\n  alias T = A | B\nend\n")
    original_nodes = original["tree"]["nodes"]
    original_union = next(row for row in original_nodes if row["kind"] == "UnionType")
    union["children"] = original_union["children"]
    non_path_doc["tree"]["nodes"][union["children"][0]["slot"]]["kind"] = "GenericType"
    non_path_bound = dict(non_path[1])
    non_path_raw = json.dumps(non_path_doc, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    rejected(wire, "non_path_union_arm", (non_path_raw, non_path_bound))

    nilable = make_artifact(basic)
    nilable_doc = json.loads(nilable[0].decode("utf-8"))
    alias = next(row for row in nilable_doc["tree"]["nodes"] if row["kind"] == "TypeAlias")
    value_slot = alias["children"][1]["slot"]
    nilable_doc["tree"]["nodes"][value_slot]["kind"] = "NilableType"
    nilable_raw = json.dumps(nilable_doc, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    rejected(wire, "nilable_rhs", (nilable_raw, nilable[1]))

    print("PASS TypeAlias V5 wire: 2 admitted forms; 11 source/shape/owner refusals")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
