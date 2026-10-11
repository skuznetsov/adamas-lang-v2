#!/usr/bin/env python3
"""Focused historical EnumDef component-mapping falsifier.

This checker binds the unchanged historical candidate, source, full Pin
graph, and raw V5 map. It authenticates the full candidate first, then maps
only the source-owned EnumDef in its actual full-graph context and compares
that component with the exact subtree from the immutable Pin graph. It does
not claim full-member normalization or whole-file parity.
"""
from __future__ import annotations

import argparse
import copy
import dataclasses
import hashlib
import json
from pathlib import Path
import re
import sys
from typing import Any

ROOT = Path(__file__).resolve().parents[2]
if not (
    (ROOT / "shard.yml").is_file()
    and (ROOT / "tools/candidate/source_closure_ast_comparison/normalize.py").is_file()
):
    raise RuntimeError("checker must be copied to spec/frontend in the repository")

FIXTURES = Path(__file__).resolve().parent / "fixtures/enum_def_pin_normalization"
CANDIDATE_PATH = FIXTURES / "candidate-v5.json"
PIN_PATH = FIXTURES / "pin-full-ast.json"
SOURCE_PATH = FIXTURES / "source.cr"
HISTORICAL_MAP_PATH = FIXTURES / "candidate-schema-v5-epoch-2.json"
LIVE_MAP_PATH = ROOT / "tools/candidate/source_closure_candidate_schema_v5.json"
PIN_SCHEMA_PATH = ROOT / "tools/oracle/pin_full_ast_projection/schema-v1.json"
V5_ID = "adamas-v2-candidate-syntax-graph/v5"
MEMBER_PATH = "src/adamas_v2/frontend/decimal_uint64_literal.cr"
EXPECTED = {
    CANDIDATE_PATH.name: "125b9ced22373a508582b856655e35c6762b28f2d66aea7b1bcbf4599bf3a5a3",
    PIN_PATH.name: "bf9345363b7261df49dc1f4de3ab8874ddbaece34c51cd503feef146ac527452",
    SOURCE_PATH.name: "db080963a95038f0cb4980574431bdb118c29b16264437c667c2e72a6feb906c",
    HISTORICAL_MAP_PATH.name: "97d41def3a620d5186d126547199564e530c442238a3506e7905076d110bb18c",
}
EXPECTED_MEMBERS = ("NotCandidate", "Malformed", "OutOfRange", "Valid")
EXPECTED_ENUM = "DecimalUInt64LiteralStatus"


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def digest(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def _pairs_no_duplicates(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key {key!r}")
        result[key] = value
    return result


def _reject_constant(value: str) -> Any:
    raise ValueError(f"non-JSON numeric constant {value!r}")


def strict_json(raw: bytes, label: str) -> Any:
    require(type(raw) is bytes and len(raw) <= 2 * 1024 * 1024, f"{label}: exceeds local fixture bound")
    return json.loads(
        raw.decode("utf-8", "strict"),
        object_pairs_hook=_pairs_no_duplicates,
        parse_constant=_reject_constant,
        parse_float=lambda value: (_ for _ in ()).throw(ValueError(f"float not allowed: {value}")),
    )


def read_bound(path: Path, expected_sha256: str) -> tuple[bytes, Any]:
    raw = path.read_bytes()
    require(digest(raw) == expected_sha256, f"fixture digest changed: {path.name}")
    return raw, strict_json(raw, path.name)


def _span(node: dict[str, Any]) -> tuple[int, int]:
    raw = node.get("span")
    require(
        type(raw) is dict and set(raw) == {"revision_ref", "start_byte", "end_byte"}
        and raw.get("revision_ref") == "r0"
        and type(raw.get("start_byte")) is int and type(raw.get("end_byte")) is int,
        f"candidate node {node.get('ref')} has a malformed source span",
    )
    return raw["start_byte"], raw["end_byte"]


def _slot(ref: Any) -> int:
    require(
        type(ref) is dict and set(ref) == {"arena_ref", "slot"}
        and ref.get("arena_ref") == "a0" and type(ref.get("slot")) is int,
        "candidate child reference is malformed",
    )
    return ref["slot"]


def _line_inventory(source: bytes) -> dict[str, Any]:
    """Derive this closed bare-constant enum inventory directly from bytes."""
    lines: list[tuple[int, bytes]] = []
    offset = 0
    for line in source.splitlines(keepends=True):
        lines.append((offset, line))
        offset += len(line)
    require(offset == len(source), "source line walk did not cover every byte")
    module = [(start, line) for start, line in lines if line == b"module AdamasV2\n"]
    headers = [(start, line) for start, line in lines if line == b"  enum DecimalUInt64LiteralStatus\n"]
    require(len(module) == 1 and module[0][0] == 0, "source module shell differs from the bound fixture")
    require(len(headers) == 1, "source must contain one exact enum header")
    header_start, header_line = headers[0]
    enum_start = header_start + 2
    name_start = header_start + len(b"  enum ")
    name_end = name_start + len(EXPECTED_ENUM)
    members: list[dict[str, Any]] = []
    close: tuple[int, int] | None = None
    after_header = False
    member_pattern = re.compile(rb"    ([A-Z][A-Za-z0-9_]*)\n\Z")
    for line_start, line in lines:
        if line_start == header_start:
            after_header = True
            continue
        if not after_header:
            continue
        if line == b"  end\n":
            close = (line_start + 2, line_start + 5)
            break
        if line == b"\n":
            continue
        match = member_pattern.fullmatch(line)
        require(match is not None, "enum body contains syntax outside bare constant members")
        name_bytes = match.group(1)
        try:
            name = name_bytes.decode("ascii", "strict")
        except UnicodeError as error:
            raise AssertionError("enum member is not ASCII") from error
        token_start = line_start + 4
        members.append({"name": name, "start": token_start, "end": token_start + len(name_bytes)})
    require(close is not None, "enum has no exact closing end token")
    require(tuple(item["name"] for item in members) == EXPECTED_MEMBERS, "independent source member inventory changed")
    require(header_line[name_start - header_start:name_end - header_start] == EXPECTED_ENUM.encode("ascii"), "enum name slice mismatch")
    return {
        "name": EXPECTED_ENUM,
        "name_start": name_start,
        "name_end": name_end,
        "start": enum_start,
        "end_start": close[0],
        "end": close[1],
        "body_start": members[0]["start"],
        "body_end": members[-1]["end"],
        "members": members,
    }


def _node_table(document: dict[str, Any]) -> tuple[list[dict[str, Any]], dict[int, dict[str, Any]]]:
    nodes = document["tree"]["nodes"]
    require(type(nodes) is list, "candidate node table must be an array")
    by_slot: dict[int, dict[str, Any]] = {}
    for ordinal, node in enumerate(nodes):
        require(type(node) is dict and _slot(node.get("ref")) == ordinal, "candidate slots must be contiguous")
        by_slot[ordinal] = node
    return nodes, by_slot


def _field_neutral(node: dict[str, Any], *, allow: set[str]) -> None:
    for key in ("value", "call_form", "name_span", "visibility", "integer_literal", "header_span"):
        if key not in allow:
            require(node.get(key) is None, f"{node.get('kind')} unexpectedly carries {key}")
    for key in ("path_is_absolute", "is_struct", "is_abstract"):
        if key not in allow:
            require(node.get(key) is False, f"{node.get('kind')} unexpectedly sets {key}")
    if "block_parameters" not in allow:
        require(node.get("block_parameters") == [], f"{node.get('kind')} has block parameters")


def authenticate_candidate_inventory(document: dict[str, Any], source: bytes) -> dict[str, int]:
    inventory = _line_inventory(source)
    nodes, by_slot = _node_table(document)
    root_slot = _slot(document["tree"]["root"])
    root = by_slot[root_slot]
    require(root["kind"] == "ModuleDef" and len(root["children"]) == 2, "historical candidate root is not the direct ModuleDef shell")
    root_path = by_slot[_slot(root["children"][0])]
    nominal = by_slot[_slot(root["children"][1])]
    require(root_path["kind"] == "Path" and nominal["kind"] == "NominalBody", "root owner corridor changed")
    require(nominal["ref"] == root["children"][1], "NominalBody is not the direct final ModuleDef child")
    body_children = [_slot(ref) for ref in nominal["children"]]
    enum_slots = [slot for slot in body_children if by_slot[slot]["kind"] == "EnumDef"]
    require(len(enum_slots) == 1, "source-owned root body must contain exactly one EnumDef")
    enum_slot = enum_slots[0]
    enum = by_slot[enum_slot]
    require(_span(enum) == (inventory["start"], inventory["end"]), "EnumDef span does not cover its authored header through end")
    require(enum.get("end_span") == {"revision_ref": "r0", "start_byte": inventory["end_start"], "end_byte": inventory["end"]}, "EnumDef end_span does not own exact source end")
    require(len(enum["children"]) == 2, "EnumDef must own exactly Path and EnumBody")
    enum_path = by_slot[_slot(enum["children"][0])]
    enum_body = by_slot[_slot(enum["children"][1])]
    require(enum_path["kind"] == "Path" and enum_body["kind"] == "EnumBody", "EnumDef child roles changed")
    require(_span(enum_path) == (inventory["name_start"], inventory["name_end"]), "Enum name Path span differs from source")
    require(len(enum_path["children"]) == 1, "enum name path must contain one source segment")
    name_segment = by_slot[_slot(enum_path["children"][0])]
    require(name_segment["kind"] == "PathSegment" and name_segment["name"] == inventory["name"], "enum path segment name differs from source")
    require(_span(name_segment) == (inventory["name_start"], inventory["name_end"]), "enum path segment span differs from source")
    require(_span(enum_body) == (inventory["body_start"], inventory["body_end"]), "EnumBody span differs from source inventory")
    member_slots = [_slot(ref) for ref in enum_body["children"]]
    require(len(member_slots) == len(inventory["members"]), "candidate enum member count differs from source inventory")
    for slot, expected in zip(member_slots, inventory["members"], strict=True):
        member = by_slot[slot]
        require(member["kind"] == "EnumMember", "EnumBody contains a non-member node")
        require(member["name"] == expected["name"], "candidate enum member name differs from authored source")
        require(_span(member) == (expected["start"], expected["end"]), "candidate member span differs from source token")
        require(member["children"] == [], "bare EnumMember unexpectedly has children")
        _field_neutral(member, allow={"name"})
    _field_neutral(enum, allow={"end_span"})
    _field_neutral(enum_body, allow=set())
    _field_neutral(enum_path, allow=set())
    _field_neutral(name_segment, allow={"name"})
    return {"root": root_slot, "nominal": _slot(root["children"][1]), "enum": enum_slot, "enum_body": _slot(enum["children"][1])}


def compact_candidate(document: dict[str, Any]) -> dict[str, Any]:
    """Drop unreachable nodes after a coherent candidate-tree mutation."""
    result = copy.deepcopy(document)
    tree = result["tree"]
    nodes = tree["nodes"]
    root_slot = _slot(tree["root"])
    reachable: set[int] = set()
    pending = [root_slot]
    while pending:
        slot = pending.pop()
        if slot in reachable:
            continue
        require(0 <= slot < len(nodes), "candidate mutation has a dangling slot")
        reachable.add(slot)
        pending.extend(_slot(child) for child in nodes[slot]["children"])
    ordered = [slot for slot in range(len(nodes)) if slot in reachable]
    remap = {old: new for new, old in enumerate(ordered)}
    compacted: list[dict[str, Any]] = []
    for old in ordered:
        node = copy.deepcopy(nodes[old])
        node["ref"]["slot"] = remap[old]
        for child in node["children"]:
            child["slot"] = remap[_slot(child)]
        compacted.append(node)
    tree["nodes"] = compacted
    tree["allocated_node_count"] = len(compacted)
    tree["root"]["slot"] = remap[root_slot]
    require(tree["root"]["slot"] == len(compacted) - 1, "compacted candidate root must remain final allocation")
    return result


def wire_authenticate(raw: bytes, document: dict[str, Any], schema: dict[str, Any], source: bytes) -> dict[str, Any]:
    from tools.candidate.source_closure_candidate_tree import wire

    return wire.validate_artifact_bytes(
        raw,
        expected_sha256=digest(raw),
        expected_member=document["member"],
        capture=document["capture"],
        schema=schema,
        source_bytes=source,
        candidate_schema_id=V5_ID,
    )


def canonical_document_bytes(document: dict[str, Any]) -> bytes:
    return json.dumps(document, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")


def normalize_document(
    raw: bytes,
    document: dict[str, Any],
    *,
    schema: dict[str, Any],
    schema_raw: bytes,
    source: bytes,
    pin_schema: dict[str, Any],
    route: Any,
    capture: dict[str, Any] | None = None,
) -> Any:
    from tools.candidate.source_closure_ast_comparison import normalize as normalize_module

    return normalize_module.normalize_member(
        raw,
        expected_artifact_sha256=digest(raw),
        expected_member=document["member"],
        capture=document["capture"] if capture is None else capture,
        candidate_schema=schema,
        source_bytes=source,
        pin_schema=pin_schema,
        candidate_schema_id=V5_ID,
        named_call_arguments_schema=None,
        candidate_route=route,
        candidate_schema_sha256=digest(schema_raw),
        candidate_schema_bytes=schema_raw,
    )


def pin_fields(row: dict[str, Any]) -> dict[str, Any]:
    return {field["name"]: field["value"] for field in row["fields"]}


def _refs_in(value: Any) -> list[int]:
    found: list[int] = []
    pending = [value]
    while pending:
        current = pending.pop()
        if type(current) is dict:
            if "$ref" in current:
                require(type(current["$ref"]) is int, "Pin reference must use an exact integer")
                found.append(current["$ref"])
            else:
                pending.extend(current.values())
        elif type(current) is list:
            pending.extend(current)
    return found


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

    new_rows: list[dict[str, Any]] = []
    for old in ordered:
        row = copy.deepcopy(by_id[old])
        row["id"] = remap[old]
        row["fields"] = rewrite(row["fields"])
        new_rows.append(row)
    original_root = by_id[root_id]
    return {
        "root": {"$ref": remap[root_id], "kind": original_root["identity_kind"], "type": original_root["type"]},
        "objects": new_rows,
    }


def _source_line_column(source: bytes, byte_offset: int) -> tuple[int, int]:
    require(0 <= byte_offset <= len(source), "source byte offset is out of bounds")
    line_number = source.count(b"\n", 0, byte_offset) + 1
    line_start = source.rfind(b"\n", 0, byte_offset) + 1
    return line_number, byte_offset - line_start + 1


def _pin_location(line_number: int, column_number: int) -> dict[str, Any]:
    return {
        "$record": "Crystal::Location",
        "fields": [
            {"name": "filename", "value": MEMBER_PATH},
            {"name": "line_number", "value": line_number},
            {"name": "column_number", "value": column_number},
        ],
    }


def pin_enum_info(pin_tree: dict[str, Any], inventory: dict[str, Any], source: bytes) -> tuple[int, dict[str, Any]]:
    rows = pin_tree["objects"]
    matches = [row for row in rows if row.get("type") == "Crystal::EnumDef"]
    require(len(matches) == 1, "full Pin graph must contain exactly one EnumDef")
    enum_row = matches[0]
    fields = pin_fields(enum_row)
    require(fields.get("base_type") is None, "Pin EnumDef unexpectedly has a base type")
    name_ref = fields.get("name")
    require(type(name_ref) is dict and name_ref.get("type") == "Crystal::Path", "Pin EnumDef name must be Path")
    member_seq = fields.get("members")
    require(type(member_seq) is dict and member_seq.get("$sequence") == "Array(ASTNode)", "Pin enum members sequence changed")
    member_rows = {row["id"]: row for row in rows}
    names: list[str] = []
    for item, expected_member in zip(member_seq.get("items", []), inventory["members"], strict=True):
        require(type(item) is dict and item.get("type") == "Crystal::Arg", "Pin enum member is not an Arg")
        member_fields = pin_fields(member_rows[item["$ref"]])
        name = member_fields.get("name")
        require(type(name) is str, "Pin Arg member name is not text")
        names.append(name)
        line_number, column_number = _source_line_column(source, expected_member["start"])
        expected_location = _pin_location(line_number, column_number)
        require(member_fields.get("location") == expected_location, "Pin enum Arg location must equal the authored member token start")
        require(member_fields.get("end_location") == expected_location, "Pin enum Arg end_location must equal the authored member token start")
        require(member_fields.get("name_size") == len(name.encode("utf-8")), "Pin enum Arg name_size must preserve the authored identifier byte width")
        require(member_fields.get("name_location") is None, "Pin enum Arg name_location must remain null")
    require(tuple(names) == EXPECTED_MEMBERS, "Pin member inventory differs from source-derived order")
    return enum_row["id"], enum_row


def tree_row(tree: dict[str, Any], object_id: int) -> dict[str, Any]:
    rows = {row["id"]: row for row in tree["objects"]}
    require(object_id in rows, "normalized Pin object identity is absent")
    return rows[object_id]


def field_value(row: dict[str, Any], field_name: str) -> Any:
    matches = [field["value"] for field in row["fields"] if field["name"] == field_name]
    require(len(matches) == 1, f"Pin object {row.get('id')} must have one {field_name} field")
    return matches[0]


def mutate_first_arg_end_column(tree: dict[str, Any], column: int) -> None:
    root_id = tree["root"]["$ref"]
    enum = tree_row(tree, root_id)
    sequence = field_value(enum, "members")
    require(type(sequence) is dict and sequence.get("$sequence") == "Array(ASTNode)", "component EnumDef has no Pin member sequence")
    require(bool(sequence["items"]), "component EnumDef has no first member")
    first_ref = sequence["items"][0]
    require(type(first_ref) is dict and type(first_ref.get("$ref")) is int, "component first member reference is malformed")
    first = tree_row(tree, first_ref["$ref"])
    end_location = field_value(first, "end_location")
    require(type(end_location) is dict and end_location.get("$record") == "Crystal::Location", "component first Arg has no location record")
    column_fields = [field for field in end_location["fields"] if field["name"] == "column_number"]
    require(len(column_fields) == 1, "component first Arg has no unique end column")
    column_fields[0]["value"] = column


def require_typed_tree_free(result: Any, label: str, expected_code: str | None = None) -> None:
    require(result.normalization_status in {"Unsupported", "Rejected"}, f"{label}: expected typed refusal")
    require(result.tree is None, f"{label}: refusal leaked a partial tree")
    require(result.issue is not None and type(result.issue.code) is str, f"{label}: missing typed issue")
    if expected_code is not None:
        require(result.issue.code == expected_code, f"{label}: expected {expected_code}, got {result.issue.code}")


def _build_graph(document: dict[str, Any], schema: dict[str, Any]) -> Any:
    from tools.candidate.source_closure_ast_comparison import normalize as normalize_module

    return normalize_module._graph.build_candidate_graph(document, schema)


def _find_enum_slot(graph: Any, inventory: dict[str, Any]) -> int:
    matches = [
        ref.slot for ref, node in graph.nodes.items()
        if node["kind"] == "EnumDef" and _span(node) == (inventory["start"], inventory["end"])
    ]
    require(len(matches) == 1, "authenticated graph must contain one EnumDef at the source-owned span")
    return matches[0]


def _map_enum_component(
    graph: Any,
    enum_slot: int,
    *,
    source: bytes,
    pin_schema: dict[str, Any],
) -> tuple[dict[str, Any], Any, Any]:
    """Map one EnumDef using the full graph's actual owner and parent context."""
    from tools.candidate.source_closure_ast_comparison import normalize as normalize_module

    mapping = normalize_module._mapping
    enum_ref = graph.by_slot[enum_slot]
    context = mapping._Context(
        graph,
        source,
        pin_schema,
        MEMBER_PATH,
        normalize_module._locations.SourceIndex(source),
        None,
    )
    api = mapping._MappingAPI(context)
    mapped = api.map_node(enum_ref)
    tree = mapping._serialize(mapped, pin_schema)
    return tree, context, enum_ref


def _subtree_slots(graph: Any, root_ref: Any) -> set[int]:
    found: set[Any] = set()
    pending = [root_ref]
    while pending:
        ref = pending.pop()
        if ref in found:
            continue
        found.add(ref)
        node = graph.nodes[ref]
        pending.extend(type(ref)(child["arena_ref"], child["slot"]) for child in node["children"])
    return {ref.slot for ref in found}


def _expected_component_roles(graph: Any, slots: set[int]) -> set[Any]:
    """Return roles owned by component nodes, excluding the parent's incoming edge.

    CandidateRole.candidate_ref identifies the edge target for child-edge
    records, while the role path remains owned by the parent node. Mapping
    consumption follows that owner path, so component accounting must do the
    same instead of selecting every role that merely points into the subtree.
    """
    prefixes = tuple(f"tree.nodes[a0:{slot}]" for slot in slots)
    return {
        role for role in graph.source_roles
        if any(role.role.startswith(prefix) for prefix in prefixes)
    }


def _component_roles_match(consumed_roles: Any, graph: Any, slots: set[int]) -> bool:
    return type(consumed_roles) is set and consumed_roles == _expected_component_roles(graph, slots)


def _expect_component_refusal(
    graph: Any,
    enum_slot: int,
    *,
    source: bytes,
    pin_schema: dict[str, Any],
    expected_code: str,
    label: str,
) -> None:
    from tools.candidate.source_closure_ast_comparison import normalize as normalize_module

    try:
        _map_enum_component(graph, enum_slot, source=source, pin_schema=pin_schema)
    except normalize_module._mapping.MappingUnsupported as exc:
        require(exc.code == expected_code, f"{label}: expected {expected_code}, got {exc.code}")
        require(type(exc.path) is str and type(exc.reason) is str, f"{label}: malformed typed refusal")
        return
    raise AssertionError(f"{label}: mapper accepted an invalid EnumDef component")


def run(argv: list[str]) -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    args = parser.parse_args(argv)
    if str(ROOT) not in sys.path:
        sys.path.insert(0, str(ROOT))

    candidate_raw, candidate = read_bound(CANDIDATE_PATH, EXPECTED[CANDIDATE_PATH.name])
    _, pin_doc = read_bound(PIN_PATH, EXPECTED[PIN_PATH.name])
    source = SOURCE_PATH.read_bytes()
    require(digest(source) == EXPECTED[SOURCE_PATH.name], "source fixture digest changed")
    map_raw, historical_schema = read_bound(HISTORICAL_MAP_PATH, EXPECTED[HISTORICAL_MAP_PATH.name])
    require(type(historical_schema) is dict, "historical map must be an object")
    require(historical_schema.get("schema_id") == V5_ID and type(historical_schema.get("version")) is int and historical_schema["version"] == 5, "historical map identity/version mismatch")
    require(candidate["candidate"] == "AdamasV2" and candidate["schema"] == V5_ID, "candidate wire identity changed")
    require(candidate["member"] == {
        "order": 6,
        "path": MEMBER_PATH,
        "bytes": len(source),
        "sha256": digest(source),
    }, "candidate source roster binding changed")
    require(candidate["capture"]["schema_sha256"] == digest(map_raw), "capture is not bound to exact historical raw map bytes")
    require(candidate["capture"]["candidate_schema_id"] == V5_ID and candidate["capture"]["candidate_schema_version"] == 5, "candidate capture schema identity changed")
    require(candidate["parse"] == {"status": "Complete", "issue": None}, "historical candidate parse is not complete")
    require(candidate["projection"] == {"status": "Complete", "issue": None}, "historical candidate projection is not complete")

    inventory = _line_inventory(source)
    slots = authenticate_candidate_inventory(candidate, source)
    pin_tree = pin_doc["tree"]
    require(pin_doc["parse_status"] == "accepted" and pin_doc["projection_status"] == "projected", "historical Pin artifact is not accepted/projected")
    require(pin_doc["source"] == {
        "path": MEMBER_PATH,
        "bytes": len(source),
        "sha256": digest(source),
    }, "Pin source identity differs from historical candidate")
    require(pin_doc["schema_map_sha256"] == "feae9121410ddd2a414db15d1c5006f8868ee27ead9e2389fc9a2b6cb746e00d", "Pin schema-map authority differs from its paired artifact")
    require(pin_doc["pin"] == {
        "version": "1.21.1",
        "commit": "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef",
        "tree": "730a7bb495489de56f9d9681e2f6fbcf86d64794",
    }, "Pin implementation identity differs from its paired artifact")
    pin_enum_id, _ = pin_enum_info(pin_tree, inventory, source)
    from tools.candidate.source_closure_ast_comparison.compare import Equal, compare_graphs
    self_check = compare_graphs(pin_tree, pin_tree)
    require(isinstance(self_check, Equal), f"full immutable Pin graph does not validate against its schema: {self_check}")

    pin_schema = strict_json(PIN_SCHEMA_PATH.read_bytes(), PIN_SCHEMA_PATH.name)
    from tools.candidate.source_closure_ast_comparison import normalize as normalize_module
    from tools.candidate.source_closure_candidate_schema_route import select_candidate_schema
    route = select_candidate_schema(V5_ID)

    authenticated = wire_authenticate(candidate_raw, candidate, historical_schema, source)
    graph = _build_graph(authenticated, historical_schema)
    enum_slot = _find_enum_slot(graph, inventory)
    require(enum_slot == slots["enum"], "wire-authenticated graph EnumDef slot differs from the source inventory")
    # The positive uses a component mapper call over the unchanged, wire-
    # authenticated full graph. No candidate subtree is pruned or re-rooted.
    component_tree, component_context, enum_ref = _map_enum_component(
        graph, enum_slot, source=source, pin_schema=pin_schema,
    )
    require(component_tree["root"]["type"] == "Crystal::EnumDef", "component mapper root is not the Pin EnumDef")
    actual_component = compare_graphs(component_tree, pin_subtree(pin_tree, pin_enum_id))
    require(isinstance(actual_component, Equal), f"mapped EnumDef component differs from immutable Pin subtree: {actual_component}")
    subtree_slots = _subtree_slots(graph, enum_ref)
    expected_component_roles = _expected_component_roles(graph, subtree_slots)
    require(_component_roles_match(component_context.consumed_roles, graph, subtree_slots), "component role accounting escaped or omitted an EnumDef-owned role")

    # CandidateRole assigns an incoming child edge to its target ref, but the
    # mapper consumes the edge through its parent node. That NominalBody edge
    # is outside this component; neither omitting an owned role nor claiming
    # that parent-owned edge may pass exact accounting.
    owner_ref = graph.parent_of[enum_ref]
    require(owner_ref is not None, "authenticated EnumDef has no full-graph owner")
    owner_prefix = f"tree.nodes[a0:{owner_ref.slot}]"
    incoming_roles = {
        role for role in graph.source_roles
        if role.candidate_ref == enum_ref and role.role.startswith(owner_prefix + ".children[")
    }
    edge_paths = {
        role.role[:-len(".arena_ref")] if role.role.endswith(".arena_ref")
        else role.role[:-len(".slot")] if role.role.endswith(".slot")
        else role.role
        for role in incoming_roles
    }
    require(len(incoming_roles) == 3 and len(edge_paths) == 1, "EnumDef owner edge must contribute exactly its edge, arena_ref, and slot roles")
    require(incoming_roles.isdisjoint(expected_component_roles), "component expected roles improperly include the parent-owned EnumDef edge")
    underclaimed_roles = set(component_context.consumed_roles)
    underclaimed_roles.remove(next(iter(expected_component_roles)))
    require(not _component_roles_match(underclaimed_roles, graph, subtree_slots), "component role accounting accepted an omitted owned role")
    overclaimed_roles = set(component_context.consumed_roles)
    overclaimed_roles.update(incoming_roles)
    require(not _component_roles_match(overclaimed_roles, graph, subtree_slots), "component role accounting accepted the parent-owned incoming edge")
    require(component_context.generated == [], "bare EnumDef mapping unexpectedly generated constructor nodes")

    # Keep the comparator sensitive to the precise prior bug shape: the bare
    # Enum Arg end location points to the final character rather than token start.
    wrong_end_location = copy.deepcopy(component_tree)
    first_member = inventory["members"][0]
    _, first_column = _source_line_column(source, first_member["start"])
    final_character_column = first_column + len(first_member["name"]) - 1
    mutate_first_arg_end_column(wrong_end_location, final_character_column)
    location_negative = compare_graphs(wrong_end_location, pin_subtree(pin_tree, pin_enum_id))
    require(not isinstance(location_negative, Equal), "comparator accepted end_location at the final identifier character")
    require(
        getattr(location_negative, "path", None) == "root.members.items[0].end_location.fields[2].value",
        f"location regression control failed at an unexpected path: {location_negative}",
    )

    # The closing-LF rule is tested at the private mapper boundary. This source
    # prefix is deliberately not a wire-authenticated artifact or authority.
    source_without_closing_lf = source[:inventory["end"]]
    _expect_component_refusal(
        graph, enum_slot, source=source_without_closing_lf, pin_schema=pin_schema,
        expected_code="EnumEndSourceMismatch", label="non-LF closing-end profile control",
    )

    # A coherent full-tree omission must still pass strict wire validation
    # before source inventory is attributed to the mapper.
    omitted = copy.deepcopy(candidate)
    _, omitted_nodes = _node_table(omitted)
    omitted_body = omitted_nodes[slots["enum_body"]]
    require(len(omitted_body["children"]) == len(EXPECTED_MEMBERS), "omission setup lost original EnumMember inventory")
    omitted_body["children"].pop(1)
    omitted = compact_candidate(omitted)
    omitted_raw = canonical_document_bytes(omitted)
    omitted_auth = wire_authenticate(omitted_raw, omitted, historical_schema, source)
    omitted_graph = _build_graph(omitted_auth, historical_schema)
    omitted_slot = _find_enum_slot(omitted_graph, inventory)
    _expect_component_refusal(
        omitted_graph, omitted_slot, source=source, pin_schema=pin_schema,
        expected_code="EnumMemberInventoryMismatch", label="wire-valid EnumMember omission",
    )

    # Rerooting attacks the owner guard at the internal component API only.
    # The re-rooted context is not a wire document and is never counted as one.
    rerooted_parent = dict(graph.parent_of)
    rerooted_parent[enum_ref] = None
    rerooted_graph = dataclasses.replace(graph, root=enum_ref, parent_of=rerooted_parent)
    _expect_component_refusal(
        rerooted_graph, enum_slot, source=source, pin_schema=pin_schema,
        expected_code="UnsupportedEnumOwner", label="helper-level EnumDef reroot",
    )

    # The authentic full member remains a separate whole-normalizer frontier.
    full = normalize_document(
        candidate_raw, candidate, schema=historical_schema, schema_raw=map_raw,
        source=source, pin_schema=pin_schema, route=route,
    )
    if full.normalization_status == "Complete":
        require(full.tree is not None and isinstance(compare_graphs(full.tree, pin_tree), Equal), "naturally complete full historical member differs from full Pin graph")
    else:
        require_typed_tree_free(full, "unpruned historical member")
        require(not (full.issue.code == "ConstructorMappingNotImplemented" and full.issue.path == f"tree.nodes[a0:{enum_slot}].kind"), "unpruned member did not advance past EnumDef")

    # The exact current workspace map is only a negative substitution control.
    live_map_raw = LIVE_MAP_PATH.read_bytes()
    live_schema = strict_json(live_map_raw, "current workspace V5 map")
    require(live_schema.get("schema_id") == V5_ID and type(live_schema.get("version")) is int and live_schema["version"] == 5, "current workspace map identity/version changed")
    require(digest(live_map_raw) != digest(map_raw), "current map substitution no longer differs from the historical capture")
    wire_authenticate(candidate_raw, candidate, live_schema, source)
    live_substitution = normalize_document(
        candidate_raw, candidate, schema=live_schema, schema_raw=live_map_raw,
        source=source, pin_schema=pin_schema, route=route,
    )
    require_typed_tree_free(live_substitution, "current-map substitution", "CandidateSchemaRouteMismatch")

    changed_capture = copy.deepcopy(candidate["capture"])
    changed_capture["schema_sha256"] = "0" * 64
    capture_mutation = normalize_document(
        candidate_raw, candidate, schema=historical_schema, schema_raw=map_raw,
        source=source, pin_schema=pin_schema, route=route, capture=changed_capture,
    )
    require_typed_tree_free(capture_mutation, "capture digest mutation", "CandidateArtifactInvalid")

    print(
        "PASS enum-def component: authenticated full-graph EnumDef subtree equals Pin; "
        "end_location-at-final-character mismatch detected; exact component role accounting "
        "rejects missing owned roles and parent-edge overclaim; wire-valid member omission "
        "and helper-level profile/owner controls refuse; "
        "full-member normalization remains a separate typed frontier; whole EnumDef omission remains open"
    )



if __name__ == "__main__":
    run(sys.argv[1:])
