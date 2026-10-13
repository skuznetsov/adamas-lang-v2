#!/usr/bin/env python3
"""Check named-call selector, route, and one-pair forwarding falsifiers.

The positive fixtures are immutable held Parser/MemberSerializer and Pin
artifacts. Their nested Pin trees are compared unchanged after authenticating
every Location filename against the fixture member path; this does not claim a
fresh CaptureRunner or VerifiedView provenance. Synthetic authority mutations
and the one-pair row exercise are separate controls and do not model the
105-member closure batch.
"""
from __future__ import annotations

import copy
import hashlib
import json
from pathlib import Path
import re
import sys
from types import SimpleNamespace
from typing import Any, Callable

ROOT = Path(__file__).resolve().parents[2]
SELECTOR = "named-call-arguments-v1"
V4_ID = "adamas-v2-candidate-syntax-graph/v4"
V5_ID = "adamas-v2-candidate-syntax-graph/v5"
# These immutable base artifacts remain available only for stale-map authority
# controls. Positive projection coverage binds the historical map-epoch-2 capture.
EXPECTED_CANDIDATE_SHA256 = (
    "c5f60e5f772a41456117014e539124e1271123fa1d23a0b4a1cdd1cc1bbf4af4",
    "1a4a3351acdfda2f5def2716306369e97abcdcb99a9c99dfbefcd5e59adce399",
)
EXPECTED_OLD_V5_SCHEMA_SHA256 = "3decf5dd51ac75d0ab4875d2839756c78b752e2773fb2df2e41168537f41b84b"
EXPECTED_EPOCH2_V5_SCHEMA_SHA256 = "97d41def3a620d5186d126547199564e530c442238a3506e7905076d110bb18c"
EXPECTED_LIVE_V5_SCHEMA_SHA256 = "5c66fed7abaf547611a2c70d99497f0503389a52eaa5cda218b6a7a07abad563"
EPOCH2_CANDIDATE_NAMES = (
    "candidate-direct-v5.json",
    "candidate-receiver-v5.json",
)
# These hashes bind candidate bytes emitted by Parser/MemberSerializer in the
# map-epoch-2 execution recorded in the sibling manifest.
EXPECTED_EPOCH2_CANDIDATE_SHA256: tuple[str, str] = (
    "b380f7bd7fa4826650d78e260720f2651bf17aaf989e2422d751b4c93d6da148",
    "a855578428df9ca8481b3a53c20a4b9bafe51051b28eafdba6ca4731d6283f21",
)
EXPECTED_PIN_SHA256 = (
    "e482ca123acbceddea32e0fec3ff6348333fe0cf4ef498cd7fc620ebe647109c",
    "5643c0c8445e3f495ef60e0084624223ff7d1c121e52b3baf1b13758a761dec0",
)
EXPECTED_SOURCE_SHA256 = (
    "2ec06ef72052974cc64e8fa350626660cb0721a529ee8e6fe33990423102fccf",
    "5bb08f9ee71d5b87bb913de29bf5e10ab77c6111dbae5b1efbdfccce017bfb8c",
)
PROJECTION_FIXTURE_DIR = ROOT / "spec/frontend/fixtures/named_call_arguments_projection"
EPOCH2_FIXTURE_DIR = PROJECTION_FIXTURE_DIR / "v5-map-epoch-2"
EPOCH2_SCHEMA_PATH = EPOCH2_FIXTURE_DIR / "candidate-schema-v5.json"
V4_CANDIDATE_PATH = PROJECTION_FIXTURE_DIR / "candidate-v4-positional-nominal-index-000093.json"
EXPECTED_V4_CANDIDATE_SHA256 = "6b506a68abc2ff30085603e6d1526aa1adc8f549608738c2d4aa8a47238986a0"
EXPECTED_V4_SCHEMA_SHA256 = "22b88288b10fff4341b90a8999c1db0920601b8092aa1382443ff6a3790f1ae7"
FIXTURE_STEMS = ("named_call_arguments_direct", "named_call_arguments_receiver")
FIXTURE_DIR = ROOT / "spec/frontend/fixtures/parser_source_span_full_file"

WIRE_ROW_KEYS = frozenset({
    "ref", "kind", "span", "name", "value", "call_form", "name_span",
    "path_is_absolute", "is_struct", "is_abstract", "visibility", "end_span",
    "integer_literal", "header_span", "children", "block_parameters",
})
WIRE_NODE_KINDS = frozenset({
    "Assign", "BoolLiteral", "Call", "ClassDef", "Expressions", "MethodBody",
    "MethodDef", "MethodSignature", "NamedArgument", "NominalBody", "NumberLiteral",
    "Path", "PathSegment", "StringLiteral", "Var",
})
WIRE_FIELD_KINDS = {
    "name": frozenset({"PathSegment", "MethodDef", "Call", "NamedArgument", "Var"}),
    "value": frozenset({"NumberLiteral", "BoolLiteral", "StringLiteral"}),
    "call_form": frozenset({"Call"}),
    "name_span": frozenset({"MethodDef", "Call", "NamedArgument"}),
    "end_span": frozenset({"ClassDef", "MethodDef"}),
    "integer_literal": frozenset({"NumberLiteral"}),
}
RAW_EXTRA_FIELDS = {
    "Assign": (),
    "BoolLiteral": ("value",),
    "Call": ("name", "name_span", "call_form"),
    "ClassDef": ("end_span",),
    "Expressions": (),
    "MethodBody": (),
    "MethodDef": ("name", "name_span", "end_span"),
    "MethodSignature": (),
    "NamedArgument": (
        "name", "name_span", "value", "call_form", "visibility", "end_span",
        "integer_literal", "header_span", "block_parameters",
    ),
    "NominalBody": (),
    "NumberLiteral": ("value", "integer_literal"),
    "Path": (),
    "PathSegment": ("name",),
    "StringLiteral": ("value",),
    "Var": ("name",),
}
RAW_COMMON_FIELDS = (
    "ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children",
)

if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from tools.candidate import source_closure_candidate_schema_v5 as v5_schema  # noqa: E402
from tools.candidate import source_closure_candidate_schema_route as route_api  # noqa: E402
from tools.candidate import source_span_named_call_arguments_projection as named_api  # noqa: E402
from tools.candidate import source_span_pin_normalizer as legacy  # noqa: E402
from tools.candidate.source_closure_ast_comparison import (  # noqa: E402
    batch_rows, compare, constructor_mapping, definition_mapping, leaf_mapping, normalize, offline_batch,
)
from tools.candidate.source_closure_candidate_tree import named_call_arguments_validation as owner_guard  # noqa: E402


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def sha256(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def read_json(path: Path) -> tuple[bytes, Any]:
    raw = path.read_bytes()
    return raw, json.loads(raw)


def expect_exception(label: str, callback: Callable[[], Any], exception_type: type[BaseException]) -> BaseException:
    try:
        callback()
    except exception_type as error:
        return error
    raise AssertionError(f"{label}: expected {exception_type.__name__}")


def span_pair(value: Any) -> list[int] | None:
    if value is None:
        return None
    require(type(value) is dict, "held candidate span is not an r0 object")
    require(value.get("revision_ref") == "r0", "held candidate span escaped revision r0")
    return [value["start_byte"], value["end_byte"]]


def checked_wire_span(value: Any, source: bytes, label: str, *, optional: bool = False) -> list[int] | None:
    if value is None:
        require(optional, f"{label} is missing its r0 span")
        return None
    require(type(value) is dict and set(value) == {"revision_ref", "start_byte", "end_byte"},
            f"{label} is not an exact r0 span")
    require(value["revision_ref"] == "r0", f"{label} escaped revision r0")
    start, end = value["start_byte"], value["end_byte"]
    require(type(start) is int and type(end) is int, f"{label} endpoints are not exact integers")
    require(0 <= start <= end <= len(source), f"{label} endpoints are outside the bound source")
    return [start, end]


def legacy_integer_value(row: dict[str, Any], span: list[int], source: bytes) -> int:
    """Convert only the captured Decimal/Int64 payload into the legacy int form."""
    payload = row.get("integer_literal")
    require(type(payload) is dict and set(payload) == {"kind", "raw_spelling", "value"},
            "NumberLiteral wire payload has unknown or missing fields")
    require(payload["kind"] == "Decimal", "NumberLiteral integer kind is outside this fixture adapter")
    raw_spelling = payload["raw_spelling"]
    wire_value = payload["value"]
    require(type(raw_spelling) is str and 0 < len(raw_spelling) <= 11,
            "NumberLiteral raw spelling exceeds the bounded decimal control")
    require(type(wire_value) is dict and set(wire_value) == {"type", "decimal"}
            and wire_value["type"] == "Int64", "NumberLiteral wire value is not the exact Int64 form")
    decimal = wire_value["decimal"]
    spelling = row.get("value")
    require(type(decimal) is str and type(spelling) is str,
            "NumberLiteral decimal and node spellings must be strings")
    require(decimal == raw_spelling == spelling,
            "NumberLiteral wire decimal, raw spelling, and node value disagree")
    require(re.fullmatch(r"(?:0|[1-9][0-9]*|-[1-9][0-9]*)", raw_spelling) is not None,
            "NumberLiteral spelling is not canonical bounded decimal")
    try:
        raw_bytes = raw_spelling.encode("ascii")
    except UnicodeEncodeError as error:
        raise AssertionError("NumberLiteral spelling is not ASCII") from error
    require(source[span[0]:span[1]] == raw_bytes,
            "NumberLiteral spelling differs from its exact source bytes")
    value = int(raw_spelling, 10)
    require(-(2**31) <= value < 2**31,
            "NumberLiteral decimal is outside the legacy Int32 projection")
    return value


def validate_wire_rows(document: dict[str, Any], source: bytes) -> tuple[list[dict[str, Any]], list[list[int]], list[list[int]]]:
    """Authenticate the exact V5 row envelope before building legacy nodes."""
    tree = document.get("tree")
    require(type(tree) is dict and type(tree.get("nodes")) is list,
            "candidate tree does not contain an ordered node array")
    rows = tree["nodes"]
    require(rows, "candidate tree has no node rows")
    root_ref = tree.get("root")
    require(type(root_ref) is dict and set(root_ref) == {"arena_ref", "slot"}
            and root_ref.get("arena_ref") == "a0" and type(root_ref.get("slot")) is int,
            "candidate root is not an exact a0 node reference")

    spans: list[list[int]] = []
    name_spans: list[list[int] | None] = []
    end_spans: list[list[int] | None] = []
    children_by_slot: list[list[int]] = []
    for index, row in enumerate(rows):
        require(type(row) is dict and set(row) == WIRE_ROW_KEYS,
                f"candidate node {index} does not have the exact 16-field V5 row")
        kind = row.get("kind")
        require(type(kind) is str and kind in WIRE_NODE_KINDS,
                f"candidate node {index} has a kind outside the exact 15-kind fixture domain")
        ref = row.get("ref")
        require(type(ref) is dict and set(ref) == {"arena_ref", "slot"}
                and ref.get("arena_ref") == "a0" and type(ref.get("slot")) is int
                and ref["slot"] == index,
                f"candidate node {index} has a noncanonical node reference")
        spans.append(checked_wire_span(row.get("span"), source, f"candidate node {index}.span"))
        name_spans.append(checked_wire_span(
            row.get("name_span"), source, f"candidate node {index}.name_span", optional=True,
        ))
        end_spans.append(checked_wire_span(
            row.get("end_span"), source, f"candidate node {index}.end_span", optional=True,
        ))
        require(row.get("path_is_absolute") is False and row.get("is_struct") is False
                and row.get("is_abstract") is False,
                f"candidate node {index} has nonneutral declaration flags")
        require(row.get("visibility") is None and row.get("header_span") is None,
                f"candidate node {index} carries unsupported visibility/header metadata")
        require(type(row.get("block_parameters")) is list and not row["block_parameters"],
                f"candidate node {index} carries unsupported block parameters")
        for field, admitted_kinds in WIRE_FIELD_KINDS.items():
            if kind in admitted_kinds:
                require(row.get(field) is not None, f"candidate {kind} omitted its {field} fact")
            else:
                require(row.get(field) is None, f"candidate {kind} carries nonneutral {field} metadata")
        if kind in {"NumberLiteral", "BoolLiteral", "StringLiteral"}:
            require(type(row["value"]) is str, f"candidate {kind} value is not an exact string")
        if kind == "Call":
            require(type(row["call_form"]) is str, "candidate Call form is not an exact string")
        child_refs = row.get("children")
        require(type(child_refs) is list, f"candidate node {index}.children is not an array")
        child_slots: list[int] = []
        for child_ref in child_refs:
            require(type(child_ref) is dict and set(child_ref) == {"arena_ref", "slot"}
                    and child_ref.get("arena_ref") == "a0" and type(child_ref.get("slot")) is int
                    and 0 <= child_ref["slot"] < len(rows),
                    f"candidate node {index} has an invalid child reference")
            child_slots.append(child_ref["slot"])
        children_by_slot.append(child_slots)

        if kind in {"PathSegment", "MethodDef", "Call", "NamedArgument", "Var"}:
            name = row.get("name")
            require(type(name) is str and name, f"candidate {kind} has no exact name")
            name_bytes = name.encode("utf-8", "strict")
            name_range = name_spans[index] if kind in {"MethodDef", "Call", "NamedArgument"} else spans[index]
            require(name_range is not None and source[name_range[0]:name_range[1]] == name_bytes,
                    f"candidate {kind} name differs from its exact source span")
        if kind == "Call":
            require(row["call_form"] in {"ParenthesizedDirect", "ReceiverParenthesized"},
                    "candidate Call form is outside the two held fixture forms")
        if kind == "BoolLiteral":
            require(row["value"] in {"true", "false"}
                    and source[spans[index][0]:spans[index][1]] == row["value"].encode("ascii"),
                    "candidate BoolLiteral is not an exact source-owned fixture token")
        if kind == "NumberLiteral":
            legacy_integer_value(row, spans[index], source)

    require(root_ref["slot"] < len(rows), "candidate root slot is out of range")
    return rows, spans, children_by_slot


def authenticate_pin_location_filenames(tree: dict[str, Any], member_path: str) -> int:
    """Verify Pin's Location fields already name the exact fixture member."""
    checked = 0
    pending = [tree]
    while pending:
        current = pending.pop()
        if type(current) is dict:
            if current.get("$record") == "Crystal::Location":
                fields = current.get("fields")
                require(type(fields) is list, "Pin Crystal::Location has no fields list")
                filenames = [field for field in fields if field.get("name") == "filename"]
                require(len(filenames) == 1, "Pin Crystal::Location has an ambiguous filename field")
                require(filenames[0].get("value") == member_path,
                        "Pin Crystal::Location filename differs from the authenticated member path")
                checked += 1
            pending.extend(current.values())
        elif type(current) is list:
            pending.extend(current)
    require(checked > 0, "expected Pin graph had no Crystal::Location filename fields")
    return checked


def route_copy(route: Any, *, version: Any = None) -> Any:
    """Make a per-row route value so mutation controls cannot poison authority."""
    return SimpleNamespace(
        schema_id=route.schema_id,
        version=route.version if version is None else version,
        map_path=route.map_path,
        wire_schema=route.wire_schema,
        view_schema=route.view_schema,
        run_schema=route.run_schema,
    )


def candidate_node_arrays(document: dict[str, Any]) -> tuple[list[dict[str, Any]], list[list[int]], list[tuple[int, int]]]:
    raw_nodes = document["tree"]["nodes"]
    nodes: list[dict[str, Any]] = []
    children: list[list[int]] = []
    spans: list[tuple[int, int]] = []
    for raw in raw_nodes:
        node = dict(raw)
        name_span = span_pair(raw["name_span"])
        node["name_span"] = None if name_span is None else {
            "revision_ref": "r0", "start_byte": name_span[0], "end_byte": name_span[1],
        }
        nodes.append(node)
        children.append([child["slot"] for child in raw["children"]])
        raw_span = span_pair(raw["span"])
        spans.append((raw_span[0], raw_span[1]))
    return nodes, children, spans


def candidate_nested_root(document: dict[str, Any], source: bytes) -> dict[str, Any]:
    """Adapt exact V5 rows to strict per-kind legacy nested nodes."""
    rows, spans, children_by_slot = validate_wire_rows(document, source)
    visiting: set[int] = set()
    visited: set[int] = set()

    def expand(slot: int) -> dict[str, Any]:
        require(type(slot) is int and 0 <= slot < len(rows), "candidate child slot is out of range")
        require(slot not in visiting and slot not in visited, "candidate fixture graph is cyclic or shared")
        visiting.add(slot)
        raw = rows[slot]
        kind = raw["kind"]
        result = {
            "ref": slot,
            "kind": kind,
            "span": spans[slot],
            "path_is_absolute": False,
            "is_struct": False,
            "is_abstract": False,
            "children": [expand(child_slot) for child_slot in children_by_slot[slot]],
        }
        for field in RAW_EXTRA_FIELDS[kind]:
            if field == "span":
                continue
            if field in {"name_span", "end_span"}:
                pair = checked_wire_span(
                    raw[field], source, f"candidate node {slot}.{field}", optional=raw[field] is None,
                )
                result[field] = pair
            elif field == "integer_literal":
                result[field] = None if raw[field] is None else {
                    "kind": "Decimal", "raw_spelling": raw[field]["raw_spelling"],
                    "value": legacy_integer_value(raw, spans[slot], source),
                }
            else:
                result[field] = raw[field]
        visiting.remove(slot)
        visited.add(slot)
        return result

    root_slot = document["tree"]["root"]["slot"]
    root = expand(root_slot)
    require(visited == set(range(len(rows))), "legacy root adapter did not cover the complete candidate arena")
    return root


def raw_adapter_falsifiers(document: dict[str, Any], source: bytes) -> dict[str, Any]:
    """Keep the checker-only raw adapter closed and source-bound."""
    original_document = copy.deepcopy(document)
    root = candidate_nested_root(document, source)
    require(document == original_document, "legacy raw adapter mutated the authenticated wire document")
    pending = [root]
    raw_nodes: list[dict[str, Any]] = []
    while pending:
        node = pending.pop()
        raw_nodes.append(node)
        pending.extend(reversed(node["children"]))
        expected_keys = set(RAW_COMMON_FIELDS) | set(RAW_EXTRA_FIELDS[node["kind"]])
        require(set(node) == expected_keys,
                f"legacy {node['kind']} adapter output has omitted or unrelated metadata")

    class_nodes = [node for node in raw_nodes if node["kind"] == "ClassDef"]
    require(len(class_nodes) == 1, "held fixture must have one ClassDef raw owner")
    require(set(class_nodes[0]) == {
        "ref", "kind", "span", "end_span", "path_is_absolute", "is_struct", "is_abstract", "children",
    }, "legacy ClassDef adapter did not preserve the exact eight-key shape")
    number_nodes = [node for node in raw_nodes if node["kind"] == "NumberLiteral"]
    require(number_nodes, "held fixture has no NumberLiteral payload for the adapter control")
    for node in number_nodes:
        payload = node.get("integer_literal")
        require(type(payload) is dict and payload.get("kind") == "Decimal"
                and payload.get("raw_spelling") == "3" and type(payload.get("value")) is int
                and payload["value"] == 3,
                "held Decimal/Int64/raw/source/value='3' payload did not convert to exact Python int")

    def expect_wire_refusal(label: str, edit: Callable[[dict[str, Any]], None]) -> None:
        forged = copy.deepcopy(document)
        edit(forged)
        expect_exception(label, lambda: candidate_nested_root(forged, source), AssertionError)
        require(document == original_document, f"{label}: adapter refusal mutated the original wire document")

    class_slot = next(index for index, row in enumerate(document["tree"]["nodes"])
                      if row["kind"] == "ClassDef")
    named_slot = next(index for index, row in enumerate(document["tree"]["nodes"])
                      if row["kind"] == "NamedArgument")
    number_slot = next(index for index, row in enumerate(document["tree"]["nodes"])
                       if row["kind"] == "NumberLiteral")
    expect_wire_refusal(
        "omitted exact wire metadata",
        lambda forged: forged["tree"]["nodes"][class_slot].pop("visibility"),
    )
    expect_wire_refusal(
        "extra wire metadata",
        lambda forged: forged["tree"]["nodes"][class_slot].__setitem__("dropped_value", None),
    )
    expect_wire_refusal(
        "ClassDef nonneutral dropped value",
        lambda forged: forged["tree"]["nodes"][class_slot].__setitem__("value", "spoof"),
    )
    expect_wire_refusal(
        "boolean span endpoint",
        lambda forged: forged["tree"]["nodes"][named_slot]["span"].__setitem__("end_byte", True),
    )
    expect_wire_refusal(
        "non-r0 span revision",
        lambda forged: forged["tree"]["nodes"][named_slot]["span"].__setitem__("revision_ref", "r1"),
    )
    expect_wire_refusal(
        "extra span metadata",
        lambda forged: forged["tree"]["nodes"][named_slot]["span"].__setitem__("extra", None),
    )
    expect_wire_refusal(
        "boolean node ref slot",
        lambda forged: forged["tree"]["nodes"][named_slot]["ref"].__setitem__("slot", True),
    )
    expect_wire_refusal(
        "boolean child ref slot",
        lambda forged: forged["tree"]["nodes"][named_slot]["children"][0].__setitem__("slot", True),
    )

    base_number = document["tree"]["nodes"][number_slot]
    number_span = checked_wire_span(base_number["span"], source, "NumberLiteral span")
    original_payload = base_number["integer_literal"]

    def reject_number_payload(label: str, *, payload: Any = None, node_value: Any = "3",
                              number_source: bytes = b"3") -> None:
        altered = copy.deepcopy(base_number)
        if payload is None:
            payload = copy.deepcopy(original_payload)
        altered["value"] = node_value
        altered["integer_literal"] = payload
        altered_source_span = [0, len(number_source)]
        expect_exception(
            label,
            lambda: legacy_integer_value(altered, altered_source_span, number_source),
            AssertionError,
        )

    wrong_type = copy.deepcopy(original_payload)
    wrong_type["value"]["type"] = "Int32"
    reject_number_payload("wrong NumberLiteral wire type", payload=wrong_type)
    bool_decimal = copy.deepcopy(original_payload)
    bool_decimal["value"]["decimal"] = True
    reject_number_payload("boolean NumberLiteral decimal", payload=bool_decimal)
    noncanonical = copy.deepcopy(original_payload)
    noncanonical["raw_spelling"] = "03"
    noncanonical["value"]["decimal"] = "03"
    reject_number_payload("noncanonical NumberLiteral spelling", payload=noncanonical,
                          node_value="03", number_source=b"03")
    mismatched = copy.deepcopy(original_payload)
    mismatched["value"]["decimal"] = "4"
    reject_number_payload("mismatched NumberLiteral decimal", payload=mismatched)
    out_of_range = copy.deepcopy(original_payload)
    out_of_range["raw_spelling"] = "2147483648"
    out_of_range["value"]["decimal"] = "2147483648"
    reject_number_payload("out-of-range NumberLiteral", payload=out_of_range,
                          node_value="2147483648",
                          number_source=b"2147483648")
    unsupported_kind = copy.deepcopy(original_payload)
    unsupported_kind["kind"] = "DecimalUInt64"
    reject_number_payload("unsupported NumberLiteral kind", payload=unsupported_kind)
    require(number_span is not None and source[number_span[0]:number_span[1]] == b"3",
            "held NumberLiteral source span no longer owns its exact '3' spelling")
    return root


def raw_plan_falsifiers(source: bytes, root: dict[str, Any]) -> None:
    """Exercise legacy list spans without changing the caller-owned raw tree."""
    pending = [root]
    raw_nodes: list[dict[str, Any]] = []
    while pending:
        node = pending.pop()
        raw_nodes.append(node)
        pending.extend(reversed(node["children"]))
    named_nodes = [node for node in raw_nodes if node.get("kind") == "NamedArgument"]
    call_nodes = [node for node in raw_nodes if node.get("kind") == "Call"]
    require(named_nodes and call_nodes, "legacy raw fixture has no named Call ownership")
    original_tree = copy.deepcopy(root)
    original_node_ids = [id(node) for node in raw_nodes]

    for node in named_nodes:
        key_span = node.get("name_span")
        require(type(key_span) is list and len(key_span) == 2
                and all(type(endpoint) is int for endpoint in key_span),
                "legacy raw NamedArgument does not use exact list-form endpoints")
        require(source[key_span[0]:key_span[1]] == node["name"].encode("ascii"),
                "legacy raw key span does not own its exact source spelling")

    plan = named_api.build_raw_named_call_plan(source, root)
    require(plan.occurrence_count == len(named_nodes), "raw plan occurrence count differs from source-owned wrappers")
    for node in named_nodes:
        projection = plan.named_for(node)
        require(projection is not None and projection.ref is node,
                "raw named plan lost original wrapper identity")
        require(projection.name == node["name"]
                and projection.key_span == tuple(node["name_span"])
                and projection.full_span == tuple(node["span"]),
                "raw named plan differs from original source-owned spans")
    for node in call_nodes:
        if not any(child.get("kind") == "NamedArgument" for child in node["children"]):
            continue
        projection = plan.call_for(node)
        require(projection is not None and projection.ref is node,
                "raw Call plan lost original Call identity")
    require(root == original_tree, "raw plan mutated the caller-owned nested tree")
    after_node_ids: list[int] = []
    pending = [root]
    while pending:
        node = pending.pop()
        after_node_ids.append(id(node))
        pending.extend(reversed(node["children"]))
    require(after_node_ids == original_node_ids, "raw plan replaced nodes in the caller-owned tree")

    def expect_raw_refusal(label: str, edit: Callable[[dict[str, Any]], None], *, source_bytes: bytes = source) -> None:
        forged = copy.deepcopy(root)
        pending_forged = [forged]
        forged_named = None
        while pending_forged:
            current = pending_forged.pop()
            if current.get("kind") == "NamedArgument":
                forged_named = current
                break
            pending_forged.extend(reversed(current["children"]))
        require(forged_named is not None, f"{label}: copied tree lost its NamedArgument")
        edit(forged_named)
        rejected_tree = copy.deepcopy(forged)
        rejected_node_ids: list[int] = []
        pending_ids = [forged]
        while pending_ids:
            current = pending_ids.pop()
            rejected_node_ids.append(id(current))
            pending_ids.extend(reversed(current["children"]))
        expect_exception(
            label,
            lambda: named_api.build_raw_named_call_plan(source_bytes, forged),
            named_api.NamedCallProjectionError,
        )
        require(forged == rejected_tree, f"{label}: rejected raw plan mutated the caller-owned tree")
        after_rejection_ids: list[int] = []
        pending_ids = [forged]
        while pending_ids:
            current = pending_ids.pop()
            after_rejection_ids.append(id(current))
            pending_ids.extend(reversed(current["children"]))
        require(after_rejection_ids == rejected_node_ids,
                f"{label}: rejected raw plan replaced caller-owned nodes")

    key_start, key_end = named_nodes[0]["name_span"]
    expect_raw_refusal("raw boolean key endpoint", lambda node: node.__setitem__("name_span", [True, key_end]))
    expect_raw_refusal("raw negative key endpoint", lambda node: node.__setitem__("name_span", [-1, key_end]))
    expect_raw_refusal("raw reversed key endpoints", lambda node: node.__setitem__("name_span", [key_end, key_start]))
    expect_raw_refusal("raw misaligned key span", lambda node: node.__setitem__("name_span", [key_start + 1, key_end + 1]))
    expect_raw_refusal("raw forged key spelling", lambda node: node.__setitem__("name", "forged"))
    forged_source = source.replace(b"enabled:", b"flagged:", 1)
    require(forged_source != source, "source-forgery control did not alter the fixture key")
    expect_raw_refusal("raw source key forgery", lambda _node: None, source_bytes=forged_source)


def active_normalize(
    document: dict[str, Any], artifact_bytes: bytes, source_bytes: bytes,
    schema: dict[str, Any], schema_sha256: str, schema_bytes: bytes,
    route: Any, pin_schema: dict[str, Any], *, selector: str | None = SELECTOR,
    candidate_schema_id: str = V5_ID, candidate_schema_override: dict[str, Any] | None = None,
    schema_sha256_override: str | None = None, schema_bytes_override: bytes | None = None,
    route_override: Any = None, capture_override: dict[str, Any] | None = None,
) -> Any:
    return normalize.normalize_member(
        artifact_bytes,
        expected_artifact_sha256=sha256(artifact_bytes),
        expected_member=document["member"],
        capture=document["capture"] if capture_override is None else capture_override,
        candidate_schema=schema if candidate_schema_override is None else candidate_schema_override,
        source_bytes=source_bytes,
        pin_schema=pin_schema,
        candidate_schema_id=candidate_schema_id,
        named_call_arguments_schema=selector,
        candidate_route=route if route_override is None else route_override,
        candidate_schema_sha256=schema_sha256 if schema_sha256_override is None else schema_sha256_override,
        candidate_schema_bytes=schema_bytes if schema_bytes_override is None else schema_bytes_override,
    )


def assert_refusal(result: Any, status: str, code: str, path: str) -> None:
    require(result.normalization_status == status, f"expected {status}, got {result.normalization_status}")
    require(result.tree is None, "refused normalization exposed a partial tree")
    require(result.issue is not None, "refused normalization omitted its typed issue")
    require((result.issue.code, result.issue.path) == (code, path),
            f"refusal issue differs: {(result.issue.code, result.issue.path)!r}")
    require(result.candidate_parse_status == "Complete", "selector/route gate ran before parse completion")
    require(result.candidate_projection_status == "Complete", "selector/route gate ran before projection completion")


def assert_wire_rejection(result: Any, code: str, path: str) -> None:
    """Keep pre-parse wire failures distinct from post-wire typed gates."""
    require(result.normalization_status == "Rejected", "wire-invalid artifact did not reject")
    require(result.tree is None, "wire-invalid artifact exposed a partial tree")
    require(result.issue is not None and (result.issue.code, result.issue.path) == (code, path),
            "wire-invalid artifact lost its typed rejection")


def legacy_positive_and_refusals(source: bytes, document: dict[str, Any], expected_ast: Any) -> None:
    raw_adapter_falsifiers(document, source)
    root = candidate_nested_root(document, source)
    raw_plan_falsifiers(source, root)
    projector = legacy.SourceSpanProjector(
        source,
        def_field_schema="call-block-full-ast-v1",
        ast_field_schema="generic-types-v2",
        named_call_arguments_schema=SELECTOR,
        profile="source-span",
    )
    projected = projector.project(root)
    difference = legacy.first_difference(projected["ast"], expected_ast)
    require(difference is None, f"legacy full-root Pin AST differs: {difference}")
    require(projected["candidate_refs_seen"] == len(document["tree"]["nodes"]),
            "legacy projection did not account for the complete candidate arena")
    require(projected["candidate_ref_ids"] == list(range(len(document["tree"]["nodes"]))),
            "legacy projection ref partition differs from the complete candidate arena")

    missing = legacy.SourceSpanProjector(
        source,
        def_field_schema="call-block-full-ast-v1",
        ast_field_schema="generic-types-v2",
        profile="source-span",
    )
    error = expect_exception("legacy missing selector", lambda: missing.project(root), legacy.ProjectionError)
    require("NamedCallSelectorRequired" in str(error), "legacy missing-selector refusal lost its code")
    error = expect_exception(
        "legacy unknown selector",
        lambda: legacy.SourceSpanProjector(
            source,
            def_field_schema="call-block-full-ast-v1",
            ast_field_schema="generic-types-v2",
            named_call_arguments_schema="unknown-named-call-schema",
            profile="source-span",
        ),
        legacy.ProjectionError,
    )
    require("selector" in str(error).lower(), "legacy unknown-selector refusal lacks context")
    error = expect_exception(
        "legacy mismatched tuple",
        lambda: named_api.validate_legacy_named_call_arguments_selector(
            SELECTOR,
            profile="source-span",
            def_field_schema="call-block-full-ast-v1",
            ast_field_schema="generic-types-v1",
            other_selectors={"property_schema": None},
        ),
        named_api.NamedCallProjectionError,
    )
    require((error.code, error.path) == ("NamedCallSelectorProfileMismatch", "$selector"),
            "legacy selector tuple did not refuse with its typed profile issue")


def source_owner_falsifiers(source: bytes, document: dict[str, Any]) -> None:
    """Source-only guard checks; these do not claim Pin projection evidence."""
    nodes, children, spans = candidate_node_arrays(document)
    owner_guard.validate_named_call_arguments_wire(nodes, children, spans, source)
    named_slots = [index for index, node in enumerate(nodes) if node.get("kind") == "NamedArgument"]
    require(named_slots, "positive candidate had no NamedArgument for omission falsifiers")

    list_spans = [dict(node) for node in nodes]
    key_span = list_spans[named_slots[0]]["name_span"]
    list_spans[named_slots[0]]["name_span"] = [key_span["start_byte"], key_span["end_byte"]]
    expect_exception(
        "active wire retains exact r0 NamedArgument key-span shape",
        lambda: owner_guard.validate_named_call_arguments_wire(list_spans, children, spans, source),
        ValueError,
    )

    retagged = [dict(node) for node in nodes]
    retagged[named_slots[0]]["kind"] = "Var"
    expect_exception(
        "source owner retagging named node",
        lambda: owner_guard.validate_named_call_arguments_wire(retagged, children, spans, source),
        ValueError,
    )
    omitted = [dict(node) for node in nodes]
    for node in omitted:
        if node.get("kind") == "NamedArgument":
            node["kind"] = "Var"
    require(not any(node.get("kind") == "NamedArgument" for node in omitted),
            "omission control retained a NamedArgument")
    expect_exception(
        "source owner omitting all named nodes",
        lambda: owner_guard.validate_named_call_arguments_wire(omitted, children, spans, source),
        ValueError,
    )


def active_positive_and_refusals(
    document: dict[str, Any], candidate_bytes: bytes, pin_doc: dict[str, Any], source: bytes,
    schema: dict[str, Any], schema_sha256: str, schema_bytes: bytes,
    route: Any, pin_schema: dict[str, Any], comparator: Any,
) -> tuple[Any, dict[str, Any], int]:
    expected_tree = pin_doc["tree"]
    authenticated_locations = authenticate_pin_location_filenames(
        expected_tree, document["member"]["path"],
    )
    complete = active_normalize(
        document, candidate_bytes, source, schema, schema_sha256, schema_bytes, route, pin_schema,
    )
    require(complete.normalization_status == "Complete" and complete.issue is None and type(complete.tree) is dict,
            f"active selected V5 baseline did not complete: {complete.issue}")
    require(complete.candidate_parse_status == complete.candidate_projection_status == "Complete",
            "active baseline lost the Complete parse/projection partition")
    require(not complete.provenance.unconsumed_candidate_roles,
            "active complete baseline left candidate semantic roles unconsumed")
    comparison = comparator.compare(complete.tree, expected_tree)
    require(type(comparison) is compare.Equal,
            f"active full-root held-fixture Pin comparison was not Equal: {comparison}")
    require(comparison.object_pairs == len(expected_tree["objects"]),
            "active comparator did not cover every full-root Pin object")

    missing = active_normalize(
        document, candidate_bytes, source, schema, schema_sha256, schema_bytes, route, pin_schema, selector=None,
    )
    assert_refusal(missing, "Unsupported", "NamedCallSelectorRequired", "$selector")
    unknown = active_normalize(
        document, candidate_bytes, source, schema, schema_sha256, schema_bytes, route, pin_schema,
        selector="unknown-named-call-schema",
    )
    assert_refusal(unknown, "Unsupported", "UnsupportedNamedCallSelector", "$selector")

    broken_route = SimpleNamespace(
        schema_id=route.schema_id, version=route.version - 1, map_path=route.map_path,
        wire_schema=route.wire_schema, view_schema=route.view_schema, run_schema=route.run_schema,
    )
    route_result = active_normalize(
        document, candidate_bytes, source, schema, schema_sha256, schema_bytes, route, pin_schema,
        route_override=broken_route,
    )
    assert_refusal(route_result, "Rejected", "CandidateSchemaRouteMismatch", "$candidate_schema")

    byte_result = active_normalize(
        document, candidate_bytes, source, schema, schema_sha256, schema_bytes, route, pin_schema,
        schema_bytes_override=schema_bytes + b" ",
    )
    assert_refusal(byte_result, "Rejected", "CandidateSchemaRouteMismatch", "$candidate_schema")
    digest_result = active_normalize(
        document, candidate_bytes, source, schema, schema_sha256, schema_bytes, route, pin_schema,
        schema_sha256_override="0" * 64,
    )
    assert_refusal(digest_result, "Rejected", "CandidateSchemaRouteMismatch", "$candidate_schema")

    wrong_embedded_int = copy.deepcopy(schema)
    require(type(wrong_embedded_int["coverage"]["transport_identity_fact"]) is int
            and wrong_embedded_int["coverage"]["transport_identity_fact"] == 1,
            "embedded JSON type discriminator is not integer 1")
    wrong_embedded_int["coverage"]["transport_identity_fact"] = True
    schema_object_result = active_normalize(
        document, candidate_bytes, source, schema, schema_sha256, schema_bytes, route, pin_schema,
        candidate_schema_override=wrong_embedded_int,
    )
    assert_refusal(schema_object_result, "Rejected", "CandidateSchemaRouteMismatch", "$candidate_schema")

    # Keep wire identity valid: bind the changed capture digest into both the
    # held artifact bytes and the caller capture, then let the later route
    # gate compare it with the unchanged loader-bound map digest.
    changed_capture_doc = copy.deepcopy(document)
    changed_capture_doc["capture"]["schema_sha256"] = "0" * 64
    changed_capture_bytes = json.dumps(
        changed_capture_doc, ensure_ascii=False, sort_keys=True, separators=(",", ":"),
    ).encode("utf-8")
    capture_result = active_normalize(
        changed_capture_doc, changed_capture_bytes, source, schema, schema_sha256, schema_bytes, route,
        pin_schema, capture_override=changed_capture_doc["capture"],
    )
    assert_refusal(capture_result, "Rejected", "CandidateSchemaRouteMismatch", "$candidate_schema")

    # This is deliberately a wire-invalid identity mutation. It is separate
    # from the authentic frozen V4 capability control below.
    v4_identity = active_normalize(
        document, candidate_bytes, source, schema, schema_sha256, schema_bytes, route, pin_schema,
        candidate_schema_id=V4_ID,
    )
    assert_wire_rejection(v4_identity, "CandidateArtifactInvalid", "$artifact")

    return complete, expected_tree, authenticated_locations


def route_helper_falsifiers(
    document: dict[str, Any], schema: dict[str, Any], schema_sha256: str, schema_bytes: bytes, route: Any,
) -> None:
    """Post-wire authority guards; caller first established a valid wire baseline."""
    capture = copy.deepcopy(document["capture"])

    def expect_route_error(label: str, **overrides: Any) -> None:
        arguments = dict(
            selector=SELECTOR,
            candidate_schema_id=V5_ID,
            candidate_route=route,
            candidate_schema=schema,
            candidate_schema_sha256=schema_sha256,
            candidate_schema_bytes=schema_bytes,
            capture=capture,
        )
        arguments.update(overrides)
        error = expect_exception(label, lambda: named_api.validate_active_named_call_arguments_route(**arguments),
                                 named_api.NamedCallProjectionError)
        require((error.code, error.path) == ("CandidateSchemaRouteMismatch", "$candidate_schema"),
                f"{label} did not preserve the typed route mismatch")

    wrong_typed_identity = copy.deepcopy(schema)
    transport_identity = wrong_typed_identity.get("coverage", {}).get("transport_identity_fact")
    require(type(transport_identity) is int and transport_identity == 1,
            "V5 coverage transport_identity_fact is not the exact integer discriminator")
    wrong_typed_identity["coverage"]["transport_identity_fact"] = True
    expect_route_error("JSON bool/int route identity", candidate_schema=wrong_typed_identity)

    changed_capture = dict(capture)
    changed_capture["schema_sha256"] = "0" * 64
    expect_route_error("capture digest mutation", capture=changed_capture)

    oversized = schema_bytes + (b" " * (named_api.MAX_SCHEMA_BYTES + 1))
    oversized_digest = sha256(oversized)
    oversized_capture = dict(capture, schema_sha256=oversized_digest)
    expect_route_error(
        "raw schema cap", candidate_schema_bytes=oversized,
        candidate_schema_sha256=oversized_digest, capture=oversized_capture,
    )

    deeply_nested = (
        b'{"schema_id":"' + V5_ID.encode("ascii") + b'","version":5,"x":'
        + b"[" * 1400 + b"0" + b"]" * 1400 + b"}"
    )
    deep_digest = sha256(deeply_nested)
    deep_capture = dict(capture, schema_sha256=deep_digest)
    expect_route_error(
        "deep raw JSON", candidate_schema_bytes=deeply_nested,
        candidate_schema_sha256=deep_digest, capture=deep_capture,
    )

    cyclic = copy.deepcopy(schema)
    cycle: list[Any] = []
    cycle.append(cycle)
    cyclic["synthetic_cycle_control"] = cycle
    expect_route_error("cyclic caller-carried schema", candidate_schema=cyclic)


def synthetic_node(kind: str, start: int, end: int, children: list[int] | None = None) -> dict[str, Any]:
    return {
        "kind": kind,
        "span": {"revision_ref": "r0", "start_byte": start, "end_byte": end},
        "children": [] if children is None else [
            {"arena_ref": "a0", "slot": slot} for slot in children
        ],
        "block_parameters": [],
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
    }


def bool_leaf_projection(source: bytes, value: Any, span: tuple[int, int], pin_schema: dict[str, Any], *,
                         name: Any = None, child: bool = False) -> Any:
    ref_type = normalize._graph.NodeRef
    ref = ref_type("a0", 0)
    node = synthetic_node("BoolLiteral", span[0], span[1])
    node["value"] = value
    node["name"] = name
    nodes = {ref: node}
    parent_of = {ref: None}
    if child:
        child_ref = ref_type("a0", 1)
        node["children"] = [{"arena_ref": "a0", "slot": 1}]
        child_node = synthetic_node("Nop", len(source), len(source))
        nodes[child_ref] = child_node
        parent_of[child_ref] = ref
    graph = SimpleNamespace(nodes=nodes, parent_of=parent_of, source_roles=())
    source_index = SimpleNamespace(
        at_boundary=lambda offset: SimpleNamespace(line=1, column=offset + 1),
    )
    context = constructor_mapping._Context(
        graph, source, pin_schema, "synthetic/bool_leaf.cr", source_index,
    )
    api = constructor_mapping._MappingAPI(context)
    return leaf_mapping._map_bool(api, ref)


def independent_bool_pin(source: bytes, start: int, end: int, pin_schema: dict[str, Any]) -> dict[str, Any]:
    visibility_domains = [row for row in pin_schema["enum_domains"]
                          if row.get("name") == "Crystal::Visibility"]
    require(len(visibility_domains) == 1, "Pin schema does not uniquely define Crystal::Visibility")
    public_rows = [row for row in visibility_domains[0]["variants"] if row.get("name") == "Public"]
    require(len(public_rows) == 1 and type(public_rows[0].get("value")) is int,
            "Pin schema does not uniquely define the Public enum wire value")

    def location(offset: int) -> dict[str, Any]:
        return {
            "$record": "Crystal::Location",
            "fields": [
                {"name": "filename", "value": "synthetic/bool_leaf.cr"},
                {"name": "line_number", "value": 1},
                {"name": "column_number", "value": offset + 1},
            ],
        }

    return {
        "type": "Crystal::BoolLiteral",
        "fields": [
            {"name": "location", "value": location(start)},
            {"name": "end_location", "value": location(end - 1) if end > start else None},
            {"name": "doc", "value": None},
            {"name": "name_location", "value": None},
            {"name": "name_size", "value": 0},
            {"name": "visibility", "value": {
                "$enum": "Crystal::Visibility", "declared_type": "Visibility", "name": "Public",
                "value": public_rows[0]["value"],
            }},
            {"name": "value", "value": source[start:end] == b"true"},
        ],
    }


def bool_leaf_falsifiers(pin_schema: dict[str, Any]) -> None:
    """Direct mapper controls with a separately authored expected Pin object."""
    source = b"false"
    mapped = bool_leaf_projection(source, "false", (0, 5), pin_schema)
    actual = {"type": mapped.type_name, "fields": [
        {"name": name, "value": value} for name, value in mapped.values.items()
    ]}
    expected = independent_bool_pin(source, 0, 5, pin_schema)
    require(actual == expected, "independent synthetic Crystal::BoolLiteral false oracle differs")

    def reject(label: str, call: Callable[[], Any], code: str, path: str) -> None:
        error = expect_exception(label, call, constructor_mapping.MappingUnsupported)
        require((error.code, error.path) == (code, path), f"{label} returned {(error.code, error.path)!r}")

    reject("Bool non-domain spelling", lambda: bool_leaf_projection(b"FALSE", "FALSE", (0, 5), pin_schema),
           "UnsupportedBoolLiteral", "tree.nodes[a0:0].value")
    reject("Bool non-string fact", lambda: bool_leaf_projection(source, True, (0, 5), pin_schema),
           "UnsupportedBoolLiteral", "tree.nodes[a0:0].value")
    reject("Bool source mismatch", lambda: bool_leaf_projection(b"other", "false", (0, 5), pin_schema),
           "BoolLiteralSourceMismatch", "tree.nodes[a0:0].span")
    reject("Bool span mismatch", lambda: bool_leaf_projection(b"false!", "false", (0, 4), pin_schema),
           "BoolLiteralSourceMismatch", "tree.nodes[a0:0].span")
    reject("Bool non-neutral fact", lambda: bool_leaf_projection(source, "false", (0, 5), pin_schema, name="spoof"),
           "NonNeutralCandidateFact", "tree.nodes[a0:0].name")
    reject("Bool child-bearing leaf", lambda: bool_leaf_projection(source, "false", (0, 5), pin_schema, child=True),
           "MalformedLeafChildren", "tree.nodes[a0:0].children")


def synthetic_method_mapping(source: bytes, pin_schema: dict[str, Any], *, receiver: bool = False,
                             signature_span: tuple[int, int] | None = None,
                             signature_name: str | None = None,
                             signature_child: bool = False) -> Any:
    ref_type = normalize._graph.NodeRef
    method_ref = ref_type("a0", 0)
    receiver_ref = ref_type("a0", 1) if receiver else None
    signature_slot = 2 if receiver else 1
    signature_ref = ref_type("a0", signature_slot)
    body_ref = ref_type("a0", signature_slot + 1)
    rows: dict[Any, dict[str, Any]] = {}
    parents: dict[Any, Any | None] = {method_ref: None}
    end_start = len(source) - 3
    name_start, name_end = ((9, 12) if receiver else (4, 7))
    method_children = ([1, signature_slot, signature_slot + 1] if receiver
                       else [signature_slot, signature_slot + 1])
    method_node = synthetic_node("MethodDef", 0, len(source), method_children)
    method_node.update({
        "name": "foo",
        "name_span": {"revision_ref": "r0", "start_byte": name_start, "end_byte": name_end},
        "end_span": {"revision_ref": "r0", "start_byte": end_start, "end_byte": len(source)},
        "is_abstract": False,
    })
    rows[method_ref] = method_node
    parents[signature_ref] = method_ref
    parents[body_ref] = method_ref
    if receiver_ref is not None:
        receiver_node = synthetic_node("MethodSelfReceiver", 4, 8)
        receiver_node["value"] = "self"
        rows[receiver_ref] = receiver_node
        parents[receiver_ref] = method_ref

    chosen_signature_span = signature_span if signature_span is not None else (name_end, name_end)
    signature_node = synthetic_node("MethodSignature", *chosen_signature_span)
    if signature_name is not None:
        signature_node["name"] = signature_name
    signature_children: list[int] = []
    if signature_child:
        nop_ref = ref_type("a0", signature_slot + 2)
        signature_children.append(nop_ref.slot)
        rows[nop_ref] = synthetic_node("Nop", chosen_signature_span[0], chosen_signature_span[1])
        parents[nop_ref] = signature_ref
    signature_node["children"] = [
        {"arena_ref": "a0", "slot": slot} for slot in signature_children
    ]
    rows[signature_ref] = signature_node
    body_start = end_start - 2
    rows[body_ref] = synthetic_node("MethodBody", body_start, body_start + 1)

    graph = SimpleNamespace(nodes=rows, parent_of=parents, source_roles=())
    source_index = SimpleNamespace(
        at_boundary=lambda offset: SimpleNamespace(line=1, column=offset + 1),
    )
    context = constructor_mapping._Context(
        graph, source, pin_schema, "synthetic/method_signature.cr", source_index,
    )
    api = constructor_mapping._MappingAPI(context)
    return definition_mapping._method(context, method_ref, api)


def method_signature_falsifiers(pin_schema: dict[str, Any]) -> None:
    direct_source = b"def foo\n\n\n\nend"
    receiver_source = b"def self.foo\n\n\n\nend"

    def reject(label: str, call: Callable[[], Any], code: str, path: str) -> None:
        error = expect_exception(label, call, constructor_mapping.MappingUnsupported)
        require((error.code, error.path) == (code, path), f"{label} returned {(error.code, error.path)!r}")

    reject("zero-width signature with receiver", lambda: synthetic_method_mapping(
        receiver_source, pin_schema, receiver=True),
        "UnsupportedMethodSignature", "tree.nodes[a0:2].span")
    reject("zero-width signature with child", lambda: synthetic_method_mapping(
        direct_source, pin_schema, signature_child=True),
        "UnsupportedMethodSignature", "tree.nodes[a0:1].span")
    reject("zero-width signature with inapplicable name", lambda: synthetic_method_mapping(
        direct_source, pin_schema, signature_name="intruder"),
        "NonNeutralCandidateFact", "tree.nodes[a0:1].name")
    reject("misanchored signature", lambda: synthetic_method_mapping(
        direct_source, pin_schema, signature_span=(6, 7)),
        "UnsupportedMethodHeader", "tree.nodes[a0:0].children")


def authentic_v4_selector_controls(pin_schema: dict[str, Any]) -> None:
    """Use a held V4 artifact under its actual identity, never a relabeled V5 tree."""
    artifact_bytes, document = read_json(V4_CANDIDATE_PATH)
    require(sha256(artifact_bytes) == EXPECTED_V4_CANDIDATE_SHA256,
            "immutable V4 candidate artifact changed")
    require(document.get("schema") == V4_ID and document.get("candidate") == "AdamasV2",
            "frozen V4 artifact identity differs from the authentic V4 control")
    route = route_api.select_candidate_schema(V4_ID)
    require(route.schema_id == V4_ID and route.version == 4,
            "resolved V4 route differs from the authentic fixture identity")
    schema_bytes = (ROOT / route.map_path).read_bytes()
    schema_sha256 = sha256(schema_bytes)
    require(schema_sha256 == EXPECTED_V4_SCHEMA_SHA256,
            "historical V4 route map bytes changed")
    schema = json.loads(schema_bytes)
    require(schema.get("schema_id") == V4_ID and type(schema.get("version")) is int
            and schema["version"] == 4,
            "historical V4 schema map is not the exact integer V4 identity")
    require(document["capture"].get("schema_sha256") == schema_sha256,
            "frozen V4 capture digest does not bind the raw V4 map")

    member = document["member"]
    source = (ROOT / member["path"]).read_bytes()
    require(len(source) == member["bytes"] and sha256(source) == member["sha256"],
            "frozen V4 member source bytes no longer match its captured identity")
    source_index = named_api.discover_source_index(source)
    require(not source_index.occurrences,
            "V4 positional compatibility control unexpectedly contains named-call source occurrences")

    def normalize_v4(selector: str | None) -> Any:
        return normalize.normalize_member(
            artifact_bytes,
            expected_artifact_sha256=sha256(artifact_bytes),
            expected_member=member,
            capture=document["capture"],
            candidate_schema=schema,
            source_bytes=source,
            pin_schema=pin_schema,
            candidate_schema_id=V4_ID,
            named_call_arguments_schema=selector,
            candidate_route=route,
            candidate_schema_sha256=schema_sha256,
            candidate_schema_bytes=schema_bytes,
        )

    positional = normalize_v4(None)
    require(positional.normalization_status == "Complete" and positional.issue is None
            and type(positional.tree) is dict,
            f"authentic V4 positional/no-selector baseline failed: {positional.issue}")
    require(positional.candidate_parse_status == positional.candidate_projection_status == "Complete",
            "authentic V4 positional/no-selector baseline lost its Complete wire partition")
    require(not positional.provenance.unconsumed_candidate_roles,
            "authentic V4 positional baseline left candidate roles unconsumed")

    graph = normalize._graph.build_candidate_graph(document, schema)
    has_nonempty_self_signature = False
    for ref in graph.preorder:
        if graph.nodes[ref]["kind"] != "MethodDef":
            continue
        child_refs = [normalize._graph.NodeRef(item["arena_ref"], item["slot"])
                      for item in graph.nodes[ref]["children"]]
        if len(child_refs) != 3 or graph.nodes[child_refs[0]]["kind"] != "MethodSelfReceiver":
            continue
        signature = graph.nodes[child_refs[1]]
        span = signature["span"]
        if span["end_byte"] > span["start_byte"]:
            has_nonempty_self_signature = True
            break
    require(has_nonempty_self_signature,
            "V4 positional baseline did not exercise the retained nonempty self-method signature path")

    selected = normalize_v4(SELECTOR)
    assert_refusal(selected, "Unsupported", "NamedCallSchemaUnsupported", "$candidate_schema")


def nullable_named_sequence_falsifier(actual_tree: dict[str, Any], expected_tree: dict[str, Any], comparator: Any) -> None:
    valid_tags = []
    for object_row in expected_tree["objects"]:
        if object_row.get("type") != "Crystal::Call":
            continue
        for field in object_row["fields"]:
            if field["name"] == "named_args" and type(field["value"]) is dict:
                valid_tags.append(field["value"].get("$sequence"))
    require(valid_tags and all(tag == "Array(NamedArgument)?" for tag in valid_tags),
            "independent held Pin graph lost its exact nullable named_args sequence tag")
    wrong = copy.deepcopy(expected_tree)
    mutated = False
    for object_row in wrong["objects"]:
        if object_row.get("type") != "Crystal::Call":
            continue
        for field in object_row["fields"]:
            if field["name"] == "named_args" and type(field["value"]) is dict:
                field["value"]["$sequence"] = "Array(NamedArgument)"
                mutated = True
                break
        if mutated:
            break
    require(mutated, "nullable named_args regression found no Call field to mutate")
    result = comparator.compare(actual_tree, wrong)
    require(type(result) is compare.ProjectionUnsupported,
            "Pin validator accepted the nonnullable Array(NamedArgument) tag")


def one_pair_forwarding(
    document: dict[str, Any], candidate_bytes: bytes, pin_bytes: bytes, expected_tree: dict[str, Any],
    source: bytes, schema: dict[str, Any], schema_sha256: str, schema_bytes: bytes, route: Any,
    pin_schema: dict[str, Any], comparator: Any,
) -> None:
    """Exercise the real one-pair processing seam without a 105-row BatchInputs."""
    rows = offline_batch._rows
    source_hash = sha256(source)
    member = document["member"]
    key = rows.SourceKey(member["path"], len(source), source_hash)
    candidate_row = rows.CandidateRowRef(
        key=key, order=member["order"], capture_status="Published",
        parse_status="Complete", parse_issue=None,
        projection_status="Complete", projection_issue=None,
        artifact_name=f"held-fixture/{Path(member['path']).name}",
        artifact_bytes=len(candidate_bytes), artifact_sha256=sha256(candidate_bytes),
    )
    pin_row = rows.PinRowRef(
        key=key, ordinal=member["order"] + 1, status="captured", artifact_status="written",
        parse_status="accepted", parse_issue=None, projection_status="projected", projection_issue=None,
        artifact_bytes=len(pin_bytes), artifact_sha256=sha256(pin_bytes), receipt_sha256="a" * 64,
        tree_available=True, unavailable_issue=None,
    )
    pair = rows.AuthenticatedPairRef(key, candidate_row, pin_row)

    def materialized(*, route_value: Any = None, raw_schema: bytes = schema_bytes) -> Any:
        row_route = route_copy(route) if route_value is None else route_value
        return rows.MaterializedPair(
            pair=pair,
            source_bytes=source,
            candidate_artifact_bytes=candidate_bytes,
            candidate_capture=copy.deepcopy(document["capture"]),
            candidate_expected_member=dict(member),
            candidate_schema=copy.deepcopy(schema),
            pin_schema=pin_schema,
            pin_tree=copy.deepcopy(expected_tree),
            candidate_schema_id=V5_ID,
            candidate_route=row_route,
            candidate_schema_sha256=schema_sha256,
            candidate_schema_bytes=raw_schema,
            named_call_arguments_schema=SELECTOR,
        )

    valid_materialized = materialized()
    calls = 0

    def normalize_spy(*args: Any, **kwargs: Any) -> Any:
        nonlocal calls
        calls += 1
        observed_route = kwargs["candidate_route"]
        require(tuple(getattr(observed_route, field) for field in (
            "schema_id", "version", "map_path", "wire_schema", "view_schema", "run_schema",
        )) == tuple(getattr(route, field) for field in (
            "schema_id", "version", "map_path", "wire_schema", "view_schema", "run_schema",
        )), "one-pair path did not forward the resolved six-field route")
        require(kwargs["candidate_schema_sha256"] == schema_sha256, "one-pair path did not forward loader digest")
        require(kwargs["candidate_schema_bytes"] == schema_bytes, "one-pair path did not forward raw schema bytes")
        require(kwargs["named_call_arguments_schema"] == SELECTOR, "one-pair path did not forward selector")
        return normalize.normalize_member(*args, **kwargs)

    inputs = SimpleNamespace(materialize_pair=lambda observed_pair: (
        valid_materialized if observed_pair is pair else (_ for _ in ()).throw(AssertionError("wrong pair"))
    ))
    row = offline_batch._process_pair(inputs, pair, normalize_spy, comparator.compare)
    require(calls == 1, "one-pair path did not invoke the selected normalizer exactly once")
    require(row.normalization_status == "Complete" and row.comparison_status == "Equal",
            "one-pair forwarded active route did not produce the full Equal result")
    require(row.comparison_object_pairs == len(expected_tree["objects"]),
            "one-pair result did not compare every full-root object")

    for label, mutation in (
        ("post-construction raw map bytes", lambda item: object.__setattr__(item, "candidate_schema_bytes", b"{}")),
        ("post-construction route", lambda item: object.__setattr__(item, "candidate_route", route_copy(route, version=4))),
        ("post-construction capture digest", lambda item: item.candidate_capture.__setitem__("schema_sha256", "0" * 64)),
    ):
        bad = materialized()
        mutation(bad)
        bad_inputs = SimpleNamespace(materialize_pair=lambda _observed_pair, bad=bad: bad)
        before = calls
        expect_exception(
            label,
            lambda: offline_batch._process_pair(bad_inputs, pair, normalize_spy, comparator.compare),
            rows.BatchError,
        )
        require(calls == before, f"{label} reached the normalizer before authority revalidation")


def check_fixture(
    ordinal: int, stem: str, route: Any, schema: dict[str, Any], schema_sha256: str,
    schema_bytes: bytes, pin_schema: dict[str, Any], comparator: Any,
) -> tuple[dict[str, Any], bytes, bytes, dict[str, Any], bytes, dict[str, Any], int]:
    candidate_name = EPOCH2_CANDIDATE_NAMES[ordinal]
    pin_name = ("pin-direct-full-root.json", "pin-receiver-full-root.json")[ordinal]
    candidate_path = EPOCH2_FIXTURE_DIR / candidate_name
    pin_path = EPOCH2_FIXTURE_DIR / pin_name
    candidate_bytes, document = read_json(candidate_path)
    pin_bytes, pin_doc = read_json(pin_path)
    expected_epoch2_sha256 = EXPECTED_EPOCH2_CANDIDATE_SHA256[ordinal]
    require(type(expected_epoch2_sha256) is str and re.fullmatch(r"[0-9a-f]{64}", expected_epoch2_sha256) is not None,
            "epoch-2 candidate artifact digest is malformed")
    require(sha256(candidate_bytes) == expected_epoch2_sha256,
            f"epoch-2 candidate artifact {ordinal} changed")
    require(sha256(pin_bytes) == EXPECTED_PIN_SHA256[ordinal], f"held Pin artifact {ordinal} changed")
    require(document.get("schema") == V5_ID and document.get("candidate") == "AdamasV2",
            f"held candidate {ordinal} is not the authenticated V5 route")
    member = document["member"]
    source_path = ROOT / member["path"]
    source = source_path.read_bytes()
    require(sha256(source) == EXPECTED_SOURCE_SHA256[ordinal], f"fixture source {ordinal} changed")
    require(len(source) == member["bytes"] and sha256(source) == member["sha256"],
            f"held candidate {ordinal} member binding differs from source bytes")
    require(document["capture"]["schema_sha256"] == schema_sha256,
            "held capture map digest differs from its historical map binding")
    require(pin_doc["source"]["path"] == member["path"] and pin_doc["source"]["sha256"] == member["sha256"],
            "held Pin artifact source identity differs from candidate member")
    fixture_raw, fixture = read_json(FIXTURE_DIR / f"{stem}.json")
    require(fixture["source_sha256"] == sha256(source), "immutable legacy fixture source binding differs")
    require(fixture_raw, "legacy fixture JSON was empty")

    active_plan_graph = normalize._graph.build_candidate_graph(document, schema)
    active_plan = named_api.build_authenticated_named_call_plan(source, active_plan_graph)
    expected_occurrences = 4 if ordinal == 0 else 3
    require(active_plan.occurrence_count == expected_occurrences,
            f"source-derived active plan occurrence count changed for {stem}")
    require([item.name for item in active_plan.named_arguments] == (
        ["enabled", "retries", "nested", "quoted"] if ordinal == 0 else ["mode", "enabled", "attempts"]
    ), f"active plan source-order keys changed for {stem}")
    source_owner_falsifiers(source, document)
    legacy_positive_and_refusals(source, document, fixture["pin"]["ast"])
    complete, expected_tree, authenticated_locations = active_positive_and_refusals(
        document, candidate_bytes, pin_doc, source, schema, schema_sha256, schema_bytes,
        route, pin_schema, comparator,
    )
    nullable_named_sequence_falsifier(complete.tree, expected_tree, comparator)
    if ordinal == 0:
        route_helper_falsifiers(document, schema, schema_sha256, schema_bytes, route)
    one_pair_forwarding(
        document, candidate_bytes, pin_bytes, expected_tree, source, schema,
        schema_sha256, schema_bytes, route, pin_schema, comparator,
    )
    return document, candidate_bytes, source, pin_doc, pin_bytes, expected_tree, authenticated_locations


def old_v5_map_epoch_controls(
    positive_rows: list[tuple[dict[str, Any], bytes, bytes, dict[str, Any], bytes, dict[str, Any], int]],
    schema: dict[str, Any], schema_sha256: str, schema_bytes: bytes, route: Any,
    pin_schema: dict[str, Any],
) -> None:
    """Keep both historical capture epochs separate from the live map binding."""
    require(schema_sha256 not in (EXPECTED_OLD_V5_SCHEMA_SHA256, EXPECTED_EPOCH2_V5_SCHEMA_SHA256),
            "stale-map controls require a live V5 raw map distinct from both held epochs")
    for ordinal, positive in enumerate(positive_rows):
        epoch2_document, epoch2_artifact_bytes, epoch2_source, _pin_doc, _pin_bytes, _expected_tree, _locations = positive
        old_name = ("candidate-direct-v5.json", "candidate-receiver-v5.json")[ordinal]
        old_path = PROJECTION_FIXTURE_DIR / old_name
        old_bytes, old_document = read_json(old_path)
        require(sha256(old_bytes) == EXPECTED_CANDIDATE_SHA256[ordinal],
                f"immutable epoch-1 candidate artifact {ordinal} changed")
        require(old_document.get("schema") == V5_ID and old_document.get("candidate") == "AdamasV2",
                f"epoch-1 candidate {ordinal} lost its original V5 wire identity")
        require(old_document["capture"].get("schema_sha256") == EXPECTED_OLD_V5_SCHEMA_SHA256,
                f"epoch-1 candidate {ordinal} no longer carries its original V5 map digest")
        old_member = old_document["member"]
        epoch2_member = epoch2_document["member"]
        require((old_member["path"], old_member["bytes"], old_member["sha256"])
                == (epoch2_member["path"], epoch2_member["bytes"], epoch2_member["sha256"]),
                f"epoch-1 and epoch-2 candidate {ordinal} no longer bind the same source member")
        require(len(epoch2_source) == old_member["bytes"] and sha256(epoch2_source) == old_member["sha256"],
                f"epoch-1 stale-map control {ordinal} lacks the exact bound source bytes")
        require(epoch2_document["capture"].get("schema_sha256") == EXPECTED_EPOCH2_V5_SCHEMA_SHA256,
                f"epoch-2 candidate {ordinal} capture lost its historical V5 map digest")
        require(epoch2_document["capture"] != old_document["capture"],
                f"epoch-2 candidate {ordinal} did not carry its distinct historical capture identity")

        original_old_capture = copy.deepcopy(old_document["capture"])
        stale_authority = active_normalize(
            old_document, old_bytes, epoch2_source, schema, schema_sha256, schema_bytes, route, pin_schema,
            selector=SELECTOR,
        )
        assert_refusal(
            stale_authority, "Rejected", "CandidateSchemaRouteMismatch", "$candidate_schema",
        )
        require(old_document["capture"] == original_old_capture,
                f"epoch-1 capture identity {ordinal} was mutated by stale-map normalization")

        original_epoch2_capture = copy.deepcopy(epoch2_document["capture"])
        stale_epoch2_authority = active_normalize(
            epoch2_document, epoch2_artifact_bytes, epoch2_source,
            schema, schema_sha256, schema_bytes, route, pin_schema, selector=SELECTOR,
        )
        assert_refusal(
            stale_epoch2_authority, "Rejected", "CandidateSchemaRouteMismatch", "$candidate_schema",
        )
        require(epoch2_document["capture"] == original_epoch2_capture,
                f"epoch-2 capture identity {ordinal} was mutated by live-map stale normalization")

        # Bind the epoch-2 capture to unchanged epoch-1 artifact bytes. This
        # crosses the earlier wire boundary and must fail before parse/projection.
        crossed_epoch = active_normalize(
            old_document, old_bytes, epoch2_source, schema, schema_sha256, schema_bytes, route, pin_schema,
            selector=SELECTOR,
            capture_override=epoch2_document["capture"],
        )
        assert_wire_rejection(crossed_epoch, "CandidateArtifactInvalid", "$artifact")
        require(crossed_epoch.candidate_parse_status is None
                and crossed_epoch.candidate_projection_status is None,
                f"cross-epoch wire rejection {ordinal} ran parse/projection")


def main() -> None:
    route = route_api.select_candidate_schema(V5_ID)
    schema_bytes = (ROOT / route.map_path).read_bytes()
    schema, schema_sha256 = v5_schema.load_verified_schema_binding(ROOT, ROOT / route.map_path)
    require(sha256(schema_bytes) == schema_sha256, "raw V5 map bytes differ from loader-returned digest")
    require(schema_sha256 == EXPECTED_LIVE_V5_SCHEMA_SHA256,
            "live V5 loader digest differs from the reviewed current map binding")
    require(schema_sha256 not in (EXPECTED_OLD_V5_SCHEMA_SHA256, EXPECTED_EPOCH2_V5_SCHEMA_SHA256),
            "live V5 loader map must differ from both historical fixture epochs")
    require(len(schema_bytes) <= named_api.MAX_SCHEMA_BYTES, "current V5 map exceeds the active authority cap")
    epoch2_schema_bytes, epoch2_schema = read_json(EPOCH2_SCHEMA_PATH)
    require(sha256(epoch2_schema_bytes) == EXPECTED_EPOCH2_V5_SCHEMA_SHA256,
            "historical epoch-2 map fixture differs from the committed V5 source map")
    require(epoch2_schema.get("schema_id") == V5_ID and type(epoch2_schema.get("version")) is int
            and epoch2_schema["version"] == 5,
            "historical epoch-2 map fixture does not carry the exact V5 identity")
    require(len(epoch2_schema_bytes) <= named_api.MAX_SCHEMA_BYTES,
            "historical epoch-2 map exceeds the active authority cap")
    require(all(type(value) is str and re.fullmatch(r"[0-9a-f]{64}", value) is not None
                for value in EXPECTED_EPOCH2_CANDIDATE_SHA256),
            "epoch-2 candidate digests are malformed")
    pin_schema_path = ROOT / "tools/oracle/pin_full_ast_projection/schema-v1.json"
    pin_schema = json.loads(pin_schema_path.read_bytes())
    comparator = compare.PinWireComparator()
    require(comparator._load_failure is None, f"pinned full-AST comparator unavailable: {comparator._load_failure}")

    bool_leaf_falsifiers(pin_schema)
    method_signature_falsifiers(pin_schema)
    authentic_v4_selector_controls(pin_schema)

    rows = []
    for ordinal, stem in enumerate(FIXTURE_STEMS):
        rows.append(check_fixture(
            ordinal, stem, route, epoch2_schema, EXPECTED_EPOCH2_V5_SCHEMA_SHA256,
            epoch2_schema_bytes, pin_schema, comparator,
        ))
    old_v5_map_epoch_controls(rows, schema, schema_sha256, schema_bytes, route, pin_schema)

    print("PASS: named-call projection selector and route falsifiers")


if __name__ == "__main__":
    main()
