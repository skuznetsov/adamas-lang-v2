#!/usr/bin/env python3
"""Offline falsifiers for the bounded candidate full-tree wire.

These checks validate transport shape, authenticated identities, ranges, graph
topology, and containment. Candidate kind-specific AST semantics are validated
by the Crystal Parser/SyntaxTree producer, not inferred from this wire reader.
"""
from __future__ import annotations

import copy
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from typing import Any, Callable


ROOT = Path(__file__).resolve().parents[2]
SCHEMA_PATH = ROOT / "tools/candidate/source_closure_candidate_schema.py"
WIRE_PATH = ROOT / "tools/candidate/source_closure_candidate_tree/wire.py"
PREPARER_PATH = ROOT / "tools/candidate/source_closure_candidate_tree/prepare_verified_view.py"


def load_module(path: Path, name: str):
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise AssertionError(f"cannot load module {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


schema_module = load_module(SCHEMA_PATH, "candidate_tree_schema_under_test")
wire = load_module(WIRE_PATH, "candidate_tree_wire_under_test")


def digest(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def node(kind: str, slot: int, start: int, end: int, *, children: list[int] | None = None) -> dict[str, Any]:
    return {
        "ref": {"arena_ref": "a0", "slot": slot},
        "kind": kind,
        "span": {"revision_ref": "r0", "start_byte": start, "end_byte": end},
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
        "children": [{"arena_ref": "a0", "slot": child} for child in (children or [])],
        "block_parameters": [],
    }


def setup_artifact(schema: dict[str, Any]) -> tuple[dict[str, Any], dict[str, Any], dict[str, Any], bytes]:
    source = b"1"
    capture = {
        "manifest_sha256": "1" * 64,
        "closure_sha256": "2" * 64,
        "head": "3" * 40,
        "pin": {"version": "1.21.1", "commit": "4" * 40, "tree": "5" * 40},
        "schema_sha256": digest((ROOT / "tools/candidate/source_closure_candidate_schema_v4.json").read_bytes()),
    }
    member = {"order": 0, "path": "src/one.cr", "bytes": len(source), "sha256": digest(source)}
    document = {
        "schema": wire.WIRE_SCHEMA,
        "candidate": "AdamasV2",
        "capture": capture,
        "member": member,
        "source_unit": {
            "workspace_id": "adamas-v2-source-closure",
            "uri": f"source-closure://{capture['manifest_sha256']}/{member['path']}",
            "resolution_root_id": f"closure:{capture['closure_sha256']}",
        },
        "parse": {"status": "Complete", "issue": None},
        "projection": {"status": "Complete", "issue": None},
        "tree": {
            "revision_ref": "r0",
            "arena_ref": "a0",
            "root": {"arena_ref": "a0", "slot": 0},
            "allocated_node_count": 1,
            "nodes": [node("NumberLiteral", 0, 0, 1)],
        },
    }
    literal = document["tree"]["nodes"][0]
    literal["value"] = "1"
    literal["integer_literal"] = {
        "kind": "Decimal",
        "raw_spelling": "1",
        "value": {"type": "Int64", "decimal": "1"},
    }
    return document, capture, member, source


def setup_method_keyword_separator(
    schema: dict[str, Any], source: bytes = b"*",
) -> tuple[dict[str, Any], dict[str, Any], dict[str, Any], bytes]:
    document, capture, _member, _ = setup_artifact(schema)
    member = {"order": 0, "path": "src/one.cr", "bytes": len(source), "sha256": digest(source)}
    document["member"] = member
    document["source_unit"]["uri"] = f"source-closure://{capture['manifest_sha256']}/{member['path']}"
    document["tree"] = {
        "revision_ref": "r0",
        "arena_ref": "a0",
        "root": {"arena_ref": "a0", "slot": 0},
        "allocated_node_count": 1,
        "nodes": [node("MethodKeywordSeparator", 0, 0, 1)],
    }
    return document, capture, member, source


def setup_loop_transfer(
    schema: dict[str, Any],
    kind: str,
    *,
    spelling: bytes | None = None,
    payload: str | None = None,
    untyped: bool = False,
    later_method: bool = False,
    owner_form: str = "class",
) -> tuple[dict[str, Any], dict[str, Any], dict[str, Any], bytes, dict[str, int]]:
    if kind not in {"Break", "Next"}:
        raise AssertionError(f"unsupported loop-transfer control kind: {kind}")
    keyword = kind.lower().encode("ascii")
    spelling = spelling if spelling is not None else keyword + (b" " + payload.encode("ascii") if payload is not None else b"")
    owner_headers = {
        "class": (b"class Fixture\n", "ClassDef", False, False),
        "module": (b"module Fixture\n", "ModuleDef", False, False),
        "struct": (b"struct Fixture\n", "ClassDef", True, False),
        "abstract_class": (b"abstract class Fixture\n", "ClassDef", False, True),
        "abstract_newline": (b"abstract\nclass Fixture\n", "ClassDef", False, True),
        "abstract_comment": (b"abstract # gap\nclass Fixture\n", "ClassDef", False, True),
    }
    try:
        owner_header, owner_kind, owner_is_struct, owner_is_abstract = owner_headers[owner_form]
    except KeyError as exc:
        raise AssertionError(f"unsupported nominal owner control: {owner_form}") from exc
    method_header = b"  def run\n" if untyped else b"  def run : Int32\n"
    second_method = b"  def other : Int32\n    1\n  end\n" if later_method else b""
    source = owner_header + method_header + b"    " + spelling + b"\n  end\n" + second_method + b"end\n"
    transfer_start = source.index(spelling)
    keyword_end = transfer_start + len(keyword)
    transfer_end = transfer_start + len(spelling)
    nodes: list[dict[str, Any]] = []
    slots: dict[str, int] = {}

    def add(kind_name: str, start: int, end: int, children: list[int] | None = None) -> int:
        index = len(nodes)
        nodes.append(node(kind_name, index, start, end, children=children))
        return index

    fixture_start = source.index(b"Fixture")
    fixture_end = fixture_start + len(b"Fixture")
    fixture_segment_slot = add("PathSegment", fixture_start, fixture_end)
    nodes[fixture_segment_slot]["name"] = "Fixture"
    fixture_path_slot = add("Path", fixture_start, fixture_end, [fixture_segment_slot])
    slots["owner_path"] = fixture_path_slot

    child_slot: int | None = None
    if payload is not None:
        open_paren = spelling.find(b"(")
        if open_paren >= 0:
            child_start = transfer_start + open_paren + 1
            child_end = transfer_start + len(spelling) - 1
            transfer_end = child_end
            literal_start = child_start
            literal_end = child_end
            literal_raw = source[literal_start:literal_end]
            literal_decimal = str(int(literal_raw.decode("ascii"), 10))
            child_slot = add("NumberLiteral", literal_start, literal_end)
            nodes[child_slot]["value"] = literal_decimal
            nodes[child_slot]["integer_literal"] = {
                "kind": "Decimal",
                "raw_spelling": literal_raw.decode("ascii"),
                "value": {"type": "Int64", "decimal": literal_decimal},
            }
        else:
            payload_bytes = payload.encode("ascii")
            child_start = source.index(payload_bytes, transfer_start + len(keyword))
            child_end = child_start + len(payload_bytes)
            literal_raw = source[child_start:child_end]
            literal_decimal = str(int(literal_raw.decode("ascii"), 10))
            child_slot = add("NumberLiteral", child_start, child_end)
            nodes[child_slot]["value"] = literal_decimal
            nodes[child_slot]["integer_literal"] = {
                "kind": "Decimal",
                "raw_spelling": literal_raw.decode("ascii"),
                "value": {"type": "Int64", "decimal": literal_decimal},
            }
    transfer_children = [] if child_slot is None else [child_slot]
    transfer_slot = add(kind, transfer_start, transfer_end, transfer_children)
    slots["transfer"] = transfer_slot

    method_start = source.index(b"def run")
    name_start = source.index(b"run", method_start)
    name_end = name_start + len(b"run")
    type_start = source.index(b"Int32", method_start) if not untyped else name_end
    type_end = type_start + len(b"Int32") if not untyped else type_start
    signature_children: list[int] = []
    if not untyped:
        segment_slot = add("PathSegment", type_start, type_end)
        nodes[segment_slot]["name"] = "Int32"
        path_slot = add("Path", type_start, type_end, [segment_slot])
        signature_children = [path_slot]
        slots.update(path=path_slot)
    signature_slot = add("MethodSignature", type_start, type_end, signature_children)
    body_slot = add("MethodBody", transfer_start, transfer_end, [transfer_slot])
    method_end_start = source.index(b"  end\n", method_start) + 2
    method_end = method_end_start + 3
    method_slot = add("MethodDef", method_start, method_end, [signature_slot, body_slot])
    nodes[method_slot]["name"] = "run"
    nodes[method_slot]["name_span"] = {
        "revision_ref": "r0", "start_byte": name_start, "end_byte": name_end,
    }
    nodes[method_slot]["end_span"] = {
        "revision_ref": "r0", "start_byte": method_end_start, "end_byte": method_end,
    }
    slots.update(signature=signature_slot, body=body_slot, method=method_slot)
    nominal_members = [method_slot]
    nominal_end = method_end
    if later_method:
        later_start = source.index(b"def other")
        literal_start = source.index(b"1", later_start)
        literal_end = literal_start + 1
        later_literal = add("NumberLiteral", literal_start, literal_end)
        nodes[later_literal]["value"] = "1"
        nodes[later_literal]["integer_literal"] = {
            "kind": "Decimal", "raw_spelling": "1", "value": {"type": "Int64", "decimal": "1"},
        }
        later_type_start = source.index(b"Int32", later_start)
        later_type_end = later_type_start + len(b"Int32")
        later_segment = add("PathSegment", later_type_start, later_type_end)
        nodes[later_segment]["name"] = "Int32"
        later_path = add("Path", later_type_start, later_type_end, [later_segment])
        later_signature = add("MethodSignature", later_type_start, later_type_end, [later_path])
        later_body = add("MethodBody", literal_start, literal_end, [later_literal])
        later_end_start = source.index(b"  end\n", later_start) + 2
        later_end = later_end_start + 3
        later_method = add("MethodDef", later_start, later_end, [later_signature, later_body])
        nodes[later_method]["name"] = "other"
        later_name = source.index(b"other", later_start)
        nodes[later_method]["name_span"] = {
            "revision_ref": "r0", "start_byte": later_name, "end_byte": later_name + len(b"other"),
        }
        nodes[later_method]["end_span"] = {
            "revision_ref": "r0", "start_byte": later_end_start, "end_byte": later_end,
        }
        nominal_members.append(later_method)
        nominal_end = later_end
    nominal_slot = add("NominalBody", method_start, nominal_end, nominal_members)
    class_end = source.rfind(b"end") + 3
    class_slot = add(owner_kind, 0, class_end, [fixture_path_slot, nominal_slot])
    nodes[class_slot]["is_struct"] = owner_is_struct
    nodes[class_slot]["is_abstract"] = owner_is_abstract
    slots.update(nominal=nominal_slot, root=class_slot, owner=class_slot)

    document, capture, _member, _ = setup_artifact(schema)
    member = {"order": 0, "path": "src/one.cr", "bytes": len(source), "sha256": digest(source)}
    document["member"] = member
    document["source_unit"]["uri"] = f"source-closure://{capture['manifest_sha256']}/{member['path']}"
    document["tree"] = {
        "revision_ref": "r0",
        "arena_ref": "a0",
        "root": {"arena_ref": "a0", "slot": class_slot},
        "allocated_node_count": len(nodes),
        "nodes": nodes,
    }
    return document, capture, member, source, slots


def validate_document(document: dict[str, Any], capture: dict[str, Any], member: dict[str, Any], source: bytes,
                      schema: dict[str, Any], *, expected_sha256: str | None = None) -> dict[str, Any]:
    raw = wire.canonical_json(document)
    return wire.validate_artifact_bytes(
        raw,
        expected_sha256=expected_sha256 or digest(raw),
        expected_member=member,
        capture=capture,
        schema=schema,
        source_bytes=source,
    )


def expect_wire_error(label: str, thunk: Callable[[], Any]) -> None:
    try:
        thunk()
    except wire.CandidateWireError:
        return
    raise AssertionError(f"{label}: malformed wire input was accepted")


def test_graph_guards(schema: dict[str, Any]) -> None:
    original, capture, member, source = setup_artifact(schema)
    validate_document(original, capture, member, source, schema)

    for version in ("v1", "v2"):
        historical_document = copy.deepcopy(original)
        historical_document["schema"] = f"adamas-v2-candidate-syntax-graph/{version}"
        expect_wire_error(
            f"historical {version} graph label under the current v4 reader",
            lambda historical_document=historical_document: validate_document(
                historical_document, capture, member, source, schema
            ),
        )

    # Same node count and kind, but a changed scalar must not match the sealed
    # artifact digest. This is integrity evidence, not semantic AST validation.
    changed = copy.deepcopy(original)
    changed["tree"]["nodes"][0]["value"] = "2"
    changed["tree"]["nodes"][0]["integer_literal"]["raw_spelling"] = "2"
    changed["tree"]["nodes"][0]["integer_literal"]["value"]["decimal"] = "2"
    original_sha = digest(wire.canonical_json(original))
    expect_wire_error(
        "same-count literal mutation",
        lambda: validate_document(changed, capture, member, source, schema, expected_sha256=original_sha),
    )

    for label, mutate in (
        ("omitted nullable field", lambda d: d["tree"]["nodes"][0].pop("name")),
        ("unknown field", lambda d: d["tree"]["nodes"][0].update({"unreviewed": None})),
        ("unknown kind", lambda d: d["tree"]["nodes"][0].update({"kind": "FutureNode"})),
        ("foreign revision", lambda d: d["tree"]["nodes"][0]["span"].update({"revision_ref": "r1"})),
        ("foreign arena", lambda d: d["tree"]["nodes"][0]["ref"].update({"arena_ref": "a1"})),
        ("negative slot", lambda d: d["tree"]["nodes"][0]["ref"].update({"slot": -1})),
        ("cycle/non-earlier edge", lambda d: d["tree"]["nodes"][0]["children"].append({"arena_ref": "a0", "slot": 0})),
        ("allocated count mismatch", lambda d: d["tree"].update({"allocated_node_count": 2})),
    ):
        candidate = copy.deepcopy(original)
        mutate(candidate)
        expect_wire_error(label, lambda candidate=candidate: validate_document(candidate, capture, member, source, schema))

    # A malformed nested graph is rejected even when its artifact digest is
    # recomputed. The offline contract checks topology and containment only.
    outside, capture, member, source = setup_artifact(schema)
    source = b"12"
    member = {"order": 0, "path": "src/one.cr", "bytes": 2, "sha256": digest(source)}
    outside["member"] = member
    outside["source_unit"]["uri"] = f"source-closure://{capture['manifest_sha256']}/{member['path']}"
    outside["tree"].update({
        "root": {"arena_ref": "a0", "slot": 2},
        "allocated_node_count": 3,
        "nodes": [node("Nop", 0, 1, 2), node("Expressions", 1, 0, 1, children=[0]),
                  node("Expressions", 2, 0, 2, children=[1])],
    })
    expect_wire_error("child span outside parent", lambda: validate_document(outside, capture, member, source, schema))

    orphan, capture, member, source = setup_artifact(schema)
    orphan["tree"].update({
        "root": {"arena_ref": "a0", "slot": 1},
        "allocated_node_count": 2,
        "nodes": [node("Nop", 0, 0, 0), node("Expressions", 1, 0, 1)],
    })
    expect_wire_error("orphan allocation", lambda: validate_document(orphan, capture, member, source, schema))

    multiple_parent, capture, member, source = setup_artifact(schema)
    multiple_parent["tree"].update({
        "root": {"arena_ref": "a0", "slot": 2},
        "allocated_node_count": 3,
        "nodes": [node("Nop", 0, 0, 0), node("Expressions", 1, 0, 1, children=[0]),
                  node("Expressions", 2, 0, 1, children=[0, 1])],
    })
    expect_wire_error("multiple parents", lambda: validate_document(multiple_parent, capture, member, source, schema))

    # The offline checker intentionally does not impose generic child ordering.
    # Parser-owned postfix-control shapes retain their separately checked rule.
    unordered, capture, member, _ = setup_artifact(schema)
    source = b"abcd"
    member = {"order": 0, "path": "src/one.cr", "bytes": 4, "sha256": digest(source)}
    unordered["member"] = member
    unordered["source_unit"]["uri"] = f"source-closure://{capture['manifest_sha256']}/{member['path']}"
    unordered["tree"].update({
        "root": {"arena_ref": "a0", "slot": 2},
        "allocated_node_count": 3,
        "nodes": [node("Nop", 0, 2, 3), node("Nop", 1, 0, 1), node("Expressions", 2, 0, 4, children=[0, 1])],
    })
    validate_document(unordered, capture, member, source, schema)

    issue = copy.deepcopy(original)
    issue["parse"] = {
        "status": "Unsupported",
        "issue": {"code": "UnsupportedSyntax", "message": "frontier", "range": {
            "type": "SourceSpan", "revision_ref": "r0", "start_byte": 0, "end_byte": 1,
        }},
    }
    issue["projection"] = {"status": "NotAttempted", "issue": None}
    issue["tree"] = None
    # The unordered-edge fixture above deliberately replaces the capture,
    # member, and source bindings. Rebind this independent Unsupported row to
    # its own original one-byte fixture before validating it.
    _, capture, member, source = setup_artifact(schema)
    validate_document(issue, capture, member, source, schema)


def test_method_keyword_separator_leaf(schema: dict[str, Any]) -> None:
    document, capture, member, source = setup_method_keyword_separator(schema)
    validate_document(document, capture, member, source, schema)

    wrong_source, capture, member, source = setup_method_keyword_separator(schema, b"x")
    expect_wire_error(
        "marker kind does not authenticate against its source byte",
        lambda: validate_document(wrong_source, capture, member, source, schema),
    )

    mutations = (
        ("marker payload", lambda d: d["tree"]["nodes"][0].update({"value": "*"})),
        ("marker name", lambda d: d["tree"]["nodes"][0].update({"name": "*"})),
        ("marker call metadata", lambda d: d["tree"]["nodes"][0].update({"call_form": "Implicit"})),
        ("marker name span", lambda d: d["tree"]["nodes"][0].update({
            "name_span": {"revision_ref": "r0", "start_byte": 0, "end_byte": 1},
        })),
        ("marker absolute path metadata", lambda d: d["tree"]["nodes"][0].update({"path_is_absolute": True})),
        ("marker struct metadata", lambda d: d["tree"]["nodes"][0].update({"is_struct": True})),
        ("marker abstract metadata", lambda d: d["tree"]["nodes"][0].update({"is_abstract": True})),
        ("marker visibility", lambda d: d["tree"]["nodes"][0].update({"visibility": "Private"})),
        ("marker end span", lambda d: d["tree"]["nodes"][0].update({
            "end_span": {"revision_ref": "r0", "start_byte": 0, "end_byte": 1},
        })),
        ("marker integer payload", lambda d: d["tree"]["nodes"][0].update({
            "integer_literal": {"kind": "Decimal", "raw_spelling": "1", "value": {"type": "Int64", "decimal": "1"}},
        })),
        ("marker header span", lambda d: d["tree"]["nodes"][0].update({
            "header_span": {"revision_ref": "r0", "start_byte": 0, "end_byte": 1},
        })),
        ("marker children", lambda d: d["tree"]["nodes"][0].update({"children": [{"arena_ref": "a0", "slot": 0}]})),
        ("marker block parameters", lambda d: d["tree"]["nodes"][0].update({"block_parameters": [{
            "name": "x", "name_span": {"revision_ref": "r0", "start_byte": 0, "end_byte": 1},
        }]})),
        ("marker wider span", lambda d: d["tree"]["nodes"][0]["span"].update({"end_byte": 2})),
    )
    for label, mutate in mutations:
        candidate, capture, member, source = setup_method_keyword_separator(schema)
        mutate(candidate)
        expect_wire_error(
            label,
            lambda candidate=candidate, capture=capture, member=member, source=source:
            validate_document(candidate, capture, member, source, schema),
        )


def test_loop_transfer_wire(schema: dict[str, Any]) -> None:
    # Source- and parent-shaped synthetic controls exercise the strict wire
    # boundary. Production parser admission remains covered by the Crystal
    # ownership suite and captured artifacts.
    for kind in ("Break", "Next"):
        for spelling, payload in (
            (None, None),
            (kind.lower().encode("ascii") + b" 1", "1"),
            (kind.lower().encode("ascii") + b" +1", "+1"),
            (kind.lower().encode("ascii") + b" -1", "-1"),
        ):
            document, capture, member, source, _slots = setup_loop_transfer(
                schema, kind, spelling=spelling, payload=payload,
            )
            validate_document(document, capture, member, source, schema)

        owner_forms = (
            ("class", "Break"),
            ("module", "Next"),
            ("struct", "Next"),
            ("abstract_class", "Break"),
            ("abstract_newline", "Next"),
            ("abstract_comment", "Break"),
        )
        for owner_form, transfer_kind in owner_forms:
            document, capture, member, source, _slots = setup_loop_transfer(
                schema, transfer_kind, owner_form=owner_form,
            )
            validate_document(document, capture, member, source, schema)

        forged_owner, capture, member, source, slots = setup_loop_transfer(schema, "Break")
        forged_owner["tree"]["nodes"][slots["owner"]]["is_struct"] = True
        expect_wire_error(
            "ClassDef struct metadata disagrees with its source keyword",
            lambda: validate_document(forged_owner, capture, member, source, schema),
        )
        forged_owner, capture, member, source, slots = setup_loop_transfer(schema, "Break")
        forged_owner["tree"]["nodes"][slots["owner"]]["is_abstract"] = True
        expect_wire_error(
            "ClassDef abstract metadata disagrees with its source keyword",
            lambda: validate_document(forged_owner, capture, member, source, schema),
        )
        forged_owner, capture, member, source, slots = setup_loop_transfer(
            schema, "Break", owner_form="struct",
        )
        forged_owner["tree"]["nodes"][slots["owner"]]["is_struct"] = False
        expect_wire_error(
            "struct source keyword without struct metadata",
            lambda: validate_document(forged_owner, capture, member, source, schema),
        )
        forged_owner, capture, member, source, slots = setup_loop_transfer(schema, "Break")
        source = b"classxFixture\n" + source[len(b"class Fixture\n"): ]
        forged_owner["member"]["bytes"] = len(source)
        forged_owner["member"]["sha256"] = digest(source)
        forged_owner["source_unit"]["uri"] = f"source-closure://{capture['manifest_sha256']}/{forged_owner['member']['path']}"
        # This owner prefix cannot be emitted by the parser, but must fail at
        # the source-authenticated owner shell rather than an earlier guard.
        try:
            validate_document(forged_owner, capture, forged_owner["member"], source, schema)
        except wire.CandidateWireError as exc:
            if "lacks an authenticated method, loop, case, or callback statement owner" not in str(exc):
                raise AssertionError(f"nominal owner keyword prefix failed for an unrelated reason: {exc}") from exc
        else:
            raise AssertionError("nominal owner keyword prefix authorized a loop transfer")

        for spelling in (kind.lower().encode("ascii") + b"+1", kind.lower().encode("ascii") + b"-1"):
            document, capture, member, source, _slots = setup_loop_transfer(
                schema, kind, spelling=spelling, payload=spelling[-2:].decode("ascii"),
            )
            try:
                validate_document(document, capture, member, source, schema)
            except wire.CandidateWireError as exc:
                if "adjacent value has no authenticated producer delimiter" not in str(exc):
                    raise AssertionError(f"{kind} adjacent signed value failed for an unrelated reason: {exc}") from exc
            else:
                raise AssertionError(f"{kind} adjacent signed value was accepted without Pin parity evidence")

        for spelling in (kind.lower().encode("ascii") + b"(1)", kind.lower().encode("ascii") + b" (1)"):
            document, capture, member, source, _slots = setup_loop_transfer(
                schema, kind, spelling=spelling, payload="1",
            )
            try:
                validate_document(document, capture, member, source, schema)
            except wire.CandidateWireError as exc:
                if "parenthesized value is outside the authenticated wire domain" not in str(exc):
                    raise AssertionError(f"{kind} parenthesized value failed for an unrelated reason: {exc}") from exc
            else:
                raise AssertionError(f"{kind} parenthesized value entered the wire domain before parser/projector support")

        invalid_signed_source = kind.lower().encode("ascii") + b" + 1"
        signed_literal = node("NumberLiteral", 1, len(kind.lower()) + 1, len(invalid_signed_source))
        signed_literal["value"] = "1"
        signed_nodes = [
            node(kind, 0, 0, len(invalid_signed_source), children=[1]),
            signed_literal,
        ]
        helper = load_module(WIRE_PATH.with_name("loop_transfer_wire.py"), "candidate_signed_transfer_wire")
        try:
            helper.validate_loop_transfer_wire(
                signed_nodes,
                [[1], []],
                [(0, len(invalid_signed_source)), (len(kind.lower()) + 1, len(invalid_signed_source))],
                invalid_signed_source,
            )
        except ValueError as exc:
            if "signed literal separates its sign from the digits" not in str(exc):
                raise AssertionError(f"{kind} split signed literal failed for an unrelated reason: {exc}") from exc
        else:
            raise AssertionError(f"{kind} accepted a signed literal with whitespace between sign and digits")

        for method_shape in ({"untyped": True}, {"later_method": True}):
            document, capture, member, source, _slots = setup_loop_transfer(schema, kind, **method_shape)
            validate_document(document, capture, member, source, schema)

        forged_spelling = kind.lower().encode("ascii") + b"1"
        document, capture, member, source, _slots = setup_loop_transfer(
            schema, kind, spelling=forged_spelling, payload="1",
        )
        try:
            validate_document(document, capture, member, source, schema)
        except wire.CandidateWireError as exc:
            if "joined to an identifier continuation" not in str(exc):
                raise AssertionError(f"{kind} identifier-continuation forgery failed for an unrelated reason: {exc}") from exc
        else:
            raise AssertionError(f"{kind} forged keyword joined to an identifier was accepted")

        for suffix in (b"?", b"!"):
            document, capture, member, source, _slots = setup_loop_transfer(
                schema, kind, spelling=kind.lower().encode("ascii") + suffix,
            )
            try:
                validate_document(document, capture, member, source, schema)
            except wire.CandidateWireError as exc:
                if "joined to an identifier continuation" not in str(exc):
                    raise AssertionError(f"{kind}{suffix.decode()} failed for an unrelated reason: {exc}") from exc
            else:
                raise AssertionError(f"{kind}{suffix.decode()} identifier suffix was accepted")

        document, capture, member, source, slots = setup_loop_transfer(
            schema, kind, spelling=b"x" + kind.lower().encode("ascii"),
        )
        document["tree"]["nodes"][slots["transfer"]]["span"]["start_byte"] += 1
        try:
            validate_document(document, capture, member, source, schema)
        except wire.CandidateWireError as exc:
            if "begins inside an identifier" not in str(exc):
                raise AssertionError(f"{kind} embedded keyword failed for an unrelated reason: {exc}") from exc
        else:
            raise AssertionError(f"{kind} embedded in an identifier was accepted")

    document, capture, member, source, slots = setup_loop_transfer(schema, "Break")
    # Replace MethodBody with Break in MethodDef and move the detached body
    # under NominalBody; the edge-authentication failure is the expected reason.
    nodes = document["tree"]["nodes"]
    signature = nodes[slots["signature"]]
    body = nodes[slots["body"]]
    method = nodes[slots["method"]]
    nominal = nodes[slots["nominal"]]
    signature["children"] = []
    method["children"][1] = {"arena_ref": "a0", "slot": slots["transfer"]}
    body["span"] = nodes[slots["path"]]["span"]
    body["children"] = [{"arena_ref": "a0", "slot": slots["path"]}]
    nominal["children"].append({"arena_ref": "a0", "slot": slots["body"]})
    try:
        validate_document(document, capture, member, source, schema)
    except wire.CandidateWireError as exc:
        if "lacks an authenticated method, loop, case, or callback statement owner" not in str(exc):
            raise AssertionError(f"mis-parented transfer failed for an unrelated reason: {exc}") from exc
    else:
        raise AssertionError("Break replacing MethodBody was accepted as a statement transfer")

    document, capture, member, source, slots = setup_loop_transfer(schema, "Next")
    document["tree"]["nodes"][slots["transfer"]]["name"] = "next"
    expect_wire_error(
        "Break/Next must have metadata-free shape",
        lambda: validate_document(document, capture, member, source, schema),
    )

    helper = load_module(WIRE_PATH.with_name("loop_transfer_wire.py"), "candidate_loop_transfer_wire_under_test")
    for branch_kind in ("WhenBody", "ElseArm"):
        orphan_branch = [node(branch_kind, 0, 0, 5, children=[1]), node("Break", 1, 0, 5)]
        try:
            helper.validate_loop_transfer_wire(orphan_branch, [[1], []], [(0, 5), (0, 5)], b"break")
        except ValueError as exc:
            if "lacks an authenticated method, loop, case, or callback statement owner" not in str(exc):
                raise AssertionError(f"orphan {branch_kind} branch failed for an unrelated reason: {exc}") from exc
        else:
            raise AssertionError(f"orphan {branch_kind} branch authorized a transfer without its owning case")


def test_postfix_transfer_ownership(schema: dict[str, Any]) -> None:
    helper = load_module(WIRE_PATH.with_name("loop_transfer_wire.py"), "candidate_postfix_loop_transfer_wire")

    def tree(*, postfix: bool, clear_end_span: bool = False) -> tuple[list[dict[str, Any]], list[list[int]], list[tuple[int, int]], bytes]:
        if postfix:
            source = b"class Fixture\n  def run\n    break if x\n  end\nend\n"
            transfer_start = source.index(b"break")
            transfer_end = transfer_start + len(b"break")
            condition_start = source.index(b"x", transfer_end)
            condition_end = condition_start + 1
            if_start, if_end = transfer_start, condition_end
            if_end_span = None
            nop_start = nop_end = condition_end
        else:
            source = b"class Fixture\n  def run\n    if x\n      break\n    end\n  end\nend\n"
            if_start = source.index(b"if x")
            condition_start = source.index(b"x", if_start)
            condition_end = condition_start + 1
            transfer_start = source.index(b"break", condition_end)
            transfer_end = transfer_start + len(b"break")
            end_start = source.index(b"end", transfer_end)
            if_end = end_start + 3
            if_end_span = {
                "revision_ref": "r0", "start_byte": end_start, "end_byte": if_end,
            }
            nop_start = nop_end = end_start
            if clear_end_span:
                if_end_span = None

        fixture_start = source.index(b"Fixture")
        fixture_end = fixture_start + len(b"Fixture")
        nodes = [
            node("Break", 0, transfer_start, transfer_end),
            node("Var", 1, condition_start, condition_end),
            node("Nop", 2, nop_start, nop_end),
            node("If", 3, if_start, if_end, children=[1, 0, 2]),
            node("MethodSignature", 4, source.index(b"run") + 3, source.index(b"run") + 3),
            node("MethodBody", 5, if_start, if_end, children=[3]),
            node("MethodDef", 6, source.index(b"def run"), source.index(b"  end\n", source.index(b"def run")) + 5, children=[4, 5]),
            node("NominalBody", 7, source.index(b"def run"), source.rfind(b"end") + 3, children=[6]),
            node("PathSegment", 8, fixture_start, fixture_end),
            node("Path", 9, fixture_start, fixture_end, children=[8]),
            node("ClassDef", 10, 0, source.rfind(b"end") + 3, children=[9, 7]),
        ]
        nodes[1]["name"] = "x"
        nodes[8]["name"] = "Fixture"
        nodes[3]["end_span"] = if_end_span
        method = nodes[6]
        method["name"] = "run"
        name_start = source.index(b"run", source.index(b"def run"))
        method["name_span"] = {"revision_ref": "r0", "start_byte": name_start, "end_byte": name_start + 3}
        method_end_start = source.index(b"  end\n", source.index(b"def run")) + 2
        method_end = method_end_start + 3
        method["end_span"] = {"revision_ref": "r0", "start_byte": method_end_start, "end_byte": method_end}
        children = [[], [], [], [1, 0, 2], [], [3], [4, 5], [6], [], [8], [9, 7]]
        spans = [(entry["span"]["start_byte"], entry["span"]["end_byte"]) for entry in nodes]
        return nodes, children, spans, source

    valid = tree(postfix=True)
    helper.validate_loop_transfer_wire(*valid)

    forged = tree(postfix=False, clear_end_span=True)
    try:
        helper.validate_loop_transfer_wire(*forged)
    except ValueError as exc:
        if "lacks an authenticated method, loop, case, or callback statement owner" not in str(exc):
            raise AssertionError(f"ordinary If forged as postfix failed for an unrelated reason: {exc}") from exc
    else:
        raise AssertionError("ordinary If with cleared end_span authorized a Break transfer")


def test_loop_transfer_ancestry_depth(schema: dict[str, Any]) -> None:
    def document_with_nested_expressions(depth: int):
        document, capture, member, source, slots = setup_loop_transfer(schema, "Break")
        tree = document["tree"]
        nodes = tree["nodes"]
        transfer_slot = slots["transfer"]
        method_body_slot = slots["body"]
        start = nodes[transfer_slot]["span"]["start_byte"]
        end = nodes[transfer_slot]["span"]["end_byte"]
        current = transfer_slot
        for _ in range(depth):
            filler_slot = len(nodes)
            nodes.append(node("Nop", filler_slot, start, end))
            expression_slot = len(nodes)
            nodes.append(node("Expressions", expression_slot, start, end, children=[current, filler_slot]))
            current = expression_slot
        nodes[method_body_slot]["children"] = [{"arena_ref": "a0", "slot": current}]

        # Rebuild in the same child-before-parent allocation order required by
        # the wire refs after placing the wrappers between MethodBody and Break.
        root_slot = tree["root"]["slot"]
        order: list[int] = []
        pending = [(root_slot, False)]
        while pending:
            current_slot, expanded = pending.pop()
            if expanded:
                order.append(current_slot)
                continue
            pending.append((current_slot, True))
            for edge in reversed(nodes[current_slot]["children"]):
                pending.append((edge["slot"], False))
        if len(order) != len(nodes):
            raise AssertionError("deep ancestry fixture did not retain one rooted allocation per node")
        remap = {old_slot: new_slot for new_slot, old_slot in enumerate(order)}
        reordered = [copy.deepcopy(nodes[old_slot]) for old_slot in order]
        for new_slot, item in enumerate(reordered):
            item["ref"]["slot"] = new_slot
            for edge in item["children"]:
                edge["slot"] = remap[edge["slot"]]
        tree["nodes"] = reordered
        tree["allocated_node_count"] = len(reordered)
        tree["root"]["slot"] = remap[root_slot]
        return document, capture, member, source

    for wrapper_count in (251, 252, 1050):
        document, capture, member, source = document_with_nested_expressions(wrapper_count)
        raw = wire.canonical_json(document)
        validate = lambda: wire.validate_artifact_bytes(
            raw,
            expected_sha256=digest(raw),
            expected_member=member,
            capture=capture,
            schema=schema,
            source_bytes=source,
        )
        if wrapper_count == 251:
            # The measured parent path includes ClassDef/root, NominalBody,
            # MethodDef, MethodBody, 251 Expressions, and Break: 256 nodes.
            validate()
            continue
        try:
            validate()
        except wire.CandidateWireError as exc:
            expected = "Break/Next transport ancestry exceeds its bounded walk depth 256"
            if expected not in str(exc):
                raise AssertionError(f"deep Break ancestry failed for an unrelated reason: {exc}") from exc
        except RecursionError as exc:
            raise AssertionError("deep Break ancestry leaked Python recursion failure") from exc
        else:
            raise AssertionError(
                f"Break ancestry depth {wrapper_count + 5} exceeded the transfer transport ancestry ceiling"
            )


def test_integer_literal_storage_types(schema: dict[str, Any]) -> None:
    def fixture(raw: str, kind: str, number_type: str, decimal: str) -> tuple[dict[str, Any], dict[str, Any], bytes]:
        document, capture, member, _ = setup_artifact(schema)
        source = raw.encode("ascii")
        member = {"order": 0, "path": "src/literal.cr", "bytes": len(source), "sha256": digest(source)}
        document["member"] = member
        document["source_unit"]["uri"] = f"source-closure://{capture['manifest_sha256']}/{member['path']}"
        literal = document["tree"]["nodes"][0]
        literal["span"] = {"revision_ref": "r0", "start_byte": 0, "end_byte": len(source)}
        literal["value"] = str(int(decimal, 10))
        literal["integer_literal"] = {
            "kind": kind,
            "raw_spelling": raw,
            "value": {"type": number_type, "decimal": decimal},
        }
        return document, member, source

    # The parser decodes hex digits with to_i64?(16), so this real UInt8
    # literal carries Int64 even though its source-language domain is 0..255.
    document, member, source = fixture("0xc0_u8", "HexUInt8", "Int64", "192")
    validate_document(document, document["capture"], member, source, schema)

    for label, raw, kind, number_type, decimal in (
        ("HexUInt8 wrong storage type", "0xc0_u8", "HexUInt8", "UInt64", "192"),
        ("HexUInt8 negative value", "-0x1_u8", "HexUInt8", "Int64", "-1"),
        ("HexUInt8 above domain", "0x100_u8", "HexUInt8", "Int64", "256"),
        ("Decimal wrong storage type", "1", "Decimal", "UInt64", "1"),
    ):
        candidate, member, source = fixture(raw, kind, number_type, decimal)
        expect_wire_error(
            label,
            lambda candidate=candidate, member=member, source=source: validate_document(
                candidate, candidate["capture"], member, source, schema
            ),
        )

    # Decimal _i64 reuses the frozen Decimal/Int64 wire vocabulary. The wire
    # enforces storage type and signed range; source-owned spelling/value
    # agreement belongs to the parser validator and SourceSpan normalizer.
    for raw, decimal in (
        ("0_i64", "0"),
        ("+1_i64", "1"),
        ("-0_i64", "0"),
        ("-9223372036854775808_i64", "-9223372036854775808"),
        ("9223372036854775807_i64", "9223372036854775807"),
    ):
        candidate, member, source = fixture(raw, "Decimal", "Int64", decimal)
        validate_document(candidate, candidate["capture"], member, source, schema)
    for label, number_type, decimal in (
        ("Decimal _i64 wrong storage type", "UInt64", "1"),
        ("Decimal _i64 exceeds Int64", "Int64", "9223372036854775808"),
        ("Decimal _i64 below Int64", "Int64", "-9223372036854775809"),
    ):
        candidate, member, source = fixture("1_i64", "Decimal", number_type, decimal)
        expect_wire_error(
            label,
            lambda candidate=candidate, member=member, source=source: validate_document(
                candidate, candidate["capture"], member, source, schema
            ),
        )

    # DecimalUInt64 preserves UInt64 storage and accepts its exact upper bound.
    maximum = "18446744073709551615"
    candidate, member, source = fixture(f"{maximum}_u64", "DecimalUInt64", "UInt64", maximum)
    validate_document(candidate, candidate["capture"], member, source, schema)
    for label, number_type, decimal in (
        ("DecimalUInt64 wrong storage type", "Int64", "1"),
        ("DecimalUInt64 exceeds UInt64", "UInt64", "18446744073709551616"),
        ("DecimalUInt64 negative UInt64", "UInt64", "-1"),
    ):
        candidate, member, source = fixture("1_u64", "DecimalUInt64", number_type, decimal)
        expect_wire_error(
            label,
            lambda candidate=candidate, member=member, source=source: validate_document(
                candidate, candidate["capture"], member, source, schema
            ),
        )


def _published_row(position: int, member: dict[str, Any], raw: bytes) -> dict[str, Any]:
    return {
        "order": position,
        "path": member["path"],
        "source_sha256": member["sha256"],
        "capture_status": "Published",
        "artifact": f"member-{position:06d}.json",
        "artifact_bytes": len(raw),
        "artifact_sha256": digest(raw),
        "parse_status": "Complete",
        "projection_status": "Complete",
    }


def _run_fixture(schema: dict[str, Any]) -> tuple[dict[str, Any], dict[str, Any], list[tuple[dict[str, Any], bytes, bytes]]]:
    first, capture, first_member, first_source = setup_artifact(schema)
    second_source = b"2"
    second_member = {
        "order": 1,
        "path": "src/two.cr",
        "bytes": len(second_source),
        "sha256": digest(second_source),
    }
    second = copy.deepcopy(first)
    second["member"] = second_member
    second["source_unit"]["uri"] = f"source-closure://{capture['manifest_sha256']}/{second_member['path']}"
    second["tree"]["nodes"][0]["value"] = "2"
    second["tree"]["nodes"][0]["integer_literal"] = {
        "kind": "Decimal",
        "raw_spelling": "2",
        "value": {"type": "Int64", "decimal": "2"},
    }
    members = [first_member, second_member]
    artifacts = [
        (first_member, first_source, wire.canonical_json(first)),
        (second_member, second_source, wire.canonical_json(second)),
    ]
    verified_view = {
        **capture,
        "view": {
            "schema": "adamas-v2-static-literal-local-require-closure/v1",
            "members": members,
        },
    }
    rows = [_published_row(i, member, raw) for i, (member, _, raw) in enumerate(artifacts)]
    index = {
        "schema": wire.RUN_SCHEMA,
        "capture": capture,
        "status": "Complete",
        "member_count": len(members),
        "members": rows,
        "stop": None,
    }
    return verified_view, index, artifacts


def _write_run(root: Path, index: dict[str, Any], artifacts: list[tuple[dict[str, Any], bytes, bytes]]) -> tuple[Path, str]:
    run_dir = root / "run"
    run_dir.mkdir()
    for position, (_, _, raw) in enumerate(artifacts):
        (run_dir / f"member-{position:06d}.json").write_bytes(raw)
    index_raw = wire.canonical_json(index)
    (run_dir / "run-index.json").write_bytes(index_raw)
    return run_dir, digest(index_raw)


def test_run_directory_guards(schema: dict[str, Any]) -> None:
    with tempfile.TemporaryDirectory(prefix="candidate-tree-run-") as temporary:
        root = Path(temporary).resolve(strict=True)
        repo_root = root / "repo"
        (repo_root / "src").mkdir(parents=True)
        verified_view, index, artifacts = _run_fixture(schema)
        for member, source, _ in artifacts:
            (repo_root / member["path"]).write_bytes(source)

        run_dir, index_sha = _write_run(root, index, artifacts)
        result = wire.validate_run_directory(
            run_dir,
            expected_index_sha256=index_sha,
            verified_view=verified_view,
            schema=schema,
            repo_root=repo_root,
        )
        if result["status"] != "Complete":
            raise AssertionError("valid ordered two-member run was not accepted")

        stale_view = copy.deepcopy(verified_view)
        stale_view["schema_sha256"] = digest(
            (ROOT / "tools/candidate/source_closure_candidate_schema_v1.json").read_bytes()
        )
        expect_wire_error(
            "v1 schema-bound verified view under the current v4 reader",
            lambda: wire.validate_run_directory(
                run_dir,
                expected_index_sha256=index_sha,
                verified_view=stale_view,
                schema=schema,
                repo_root=repo_root,
            ),
        )

        run_dir.rename(root / "valid-run")
        reordered = copy.deepcopy(index)
        reordered["members"].reverse()
        reordered_dir, reordered_sha = _write_run(root, reordered, artifacts)
        expect_wire_error(
            "reordered member index",
            lambda: wire.validate_run_directory(
                reordered_dir, expected_index_sha256=reordered_sha, verified_view=verified_view,
                schema=schema, repo_root=repo_root,
            ),
        )

        reordered_dir.rename(root / "reordered-run")
        duplicated = copy.deepcopy(index)
        duplicated["members"][1] = copy.deepcopy(duplicated["members"][0])
        duplicate_dir, duplicate_sha = _write_run(root, duplicated, artifacts)
        expect_wire_error(
            "duplicated member row",
            lambda: wire.validate_run_directory(
                duplicate_dir, expected_index_sha256=duplicate_sha, verified_view=verified_view,
                schema=schema, repo_root=repo_root,
            ),
        )

        duplicate_dir.rename(root / "duplicate-run")
        missing_row = copy.deepcopy(index)
        missing_row["members"].pop()
        missing_row_dir, missing_row_sha = _write_run(root, missing_row, artifacts)
        expect_wire_error(
            "missing member row",
            lambda: wire.validate_run_directory(
                missing_row_dir, expected_index_sha256=missing_row_sha, verified_view=verified_view,
                schema=schema, repo_root=repo_root,
            ),
        )

        missing_row_dir.rename(root / "missing-row-run")
        missing_dir, missing_sha = _write_run(root, index, artifacts)
        (missing_dir / "member-000001.json").unlink()
        expect_wire_error(
            "missing member artifact",
            lambda: wire.validate_run_directory(
                missing_dir, expected_index_sha256=missing_sha, verified_view=verified_view,
                schema=schema, repo_root=repo_root,
            ),
        )

        missing_dir.rename(root / "missing-run")
        corrupt_dir, corrupt_sha = _write_run(root, index, artifacts)
        corrupt = bytearray((corrupt_dir / "member-000001.json").read_bytes())
        corrupt[-2] = ord("3") if corrupt[-2] != ord("3") else ord("4")
        (corrupt_dir / "member-000001.json").write_bytes(bytes(corrupt))
        expect_wire_error(
            "corrupted member artifact",
            lambda: wire.validate_run_directory(
                corrupt_dir, expected_index_sha256=corrupt_sha, verified_view=verified_view,
                schema=schema, repo_root=repo_root,
            ),
        )

        # A terminal budget refusal leaves later members explicitly unattempted
        # and is checked without opening any later artifact path.
        budget_index = copy.deepcopy(index)
        budget_index["status"] = "BudgetExceeded"
        budget_index["stop"] = {"order": 0, "path": artifacts[0][0]["path"], "reason": "member artifact cap"}
        budget_row = budget_index["members"][0]
        budget_row["capture_status"] = "BudgetExceeded"
        for field in ("artifact", "artifact_bytes", "artifact_sha256", "parse_status", "projection_status"):
            budget_row[field] = None
        unattempted_row = budget_index["members"][1]
        unattempted_row["capture_status"] = "NotAttempted"
        for field in ("artifact", "artifact_bytes", "artifact_sha256", "parse_status", "projection_status"):
            unattempted_row[field] = None
        budget_dir = root / "budget-run"
        budget_dir.mkdir()
        budget_raw = wire.canonical_json(budget_index)
        (budget_dir / "run-index.json").write_bytes(budget_raw)
        reads: list[str] = []
        original_read_regular_at = wire._read_regular_at

        def observe_read(parent_fd: int, name: str, cap: int, label: str) -> bytes:
            reads.append(name)
            return original_read_regular_at(parent_fd, name, cap, label)

        wire._read_regular_at = observe_read
        try:
            result = wire.validate_run_directory(
                budget_dir,
                expected_index_sha256=digest(budget_raw),
                verified_view=verified_view,
                schema=schema,
                repo_root=repo_root,
            )
        finally:
            wire._read_regular_at = original_read_regular_at
        if result["status"] != "BudgetExceeded" or reads != ["run-index.json"]:
            raise AssertionError(f"budget refusal read a later artifact or failed to stop: {reads}")


def _fifo_probe(module_path: Path, module_name: str, mode: str, fifo_path: Path, root: Path | None = None) -> None:
    # Run the potentially blocking open in a bounded child so a regression to
    # blocking FIFO semantics fails quickly rather than hanging the checker.
    if mode in {"schema", "source"} and root is None:
        raise AssertionError(f"{mode} FIFO probe requires an explicit root")
    if mode == "source" and fifo_path != root / "src" / "fifo.cr":
        raise AssertionError("source FIFO probe path is not bound beneath its root")
    config = json.dumps({
        "module_path": str(module_path), "module_name": module_name, "mode": mode,
        "fifo_path": str(fifo_path), "root": str(root) if root else None,
    })
    code = r'''import importlib.util, json, sys
c=json.loads(sys.argv[1]); s=importlib.util.spec_from_file_location(c["module_name"],c["module_path"])
m=importlib.util.module_from_spec(s); sys.modules[c["module_name"]]=m; s.loader.exec_module(m)
try:
 if c["mode"]=="schema": m.load_verified_schema(__import__("pathlib").Path(c["root"]),__import__("pathlib").Path(c["fifo_path"]))
 elif c["mode"]=="artifact": m._read_artifact(__import__("pathlib").Path(c["fifo_path"]),4096,"fifo artifact")
 elif c["mode"]=="source": m._read_source_beneath(__import__("pathlib").Path(c["root"]),"src/fifo.cr",4096)
 elif c["mode"]=="preparer": m.read_regular(__import__("pathlib").Path(c["fifo_path"]),4096)
 else: raise RuntimeError("unknown probe")
except (m.CandidateSchemaError if c["mode"]=="schema" else m.PreparationError if c["mode"]=="preparer" else m.CandidateWireError):
 sys.exit(0)
sys.exit(7)
'''
    try:
        completed = subprocess.run(
            [sys.executable, "-I", "-B", "-S", "-c", code, config],
            check=False,
            # The helper's contract is its exit code; nested output is not
            # evidence and is discarded so a failure cannot fill unbounded
            # in-memory PIPE buffers. The outer bounded runner captures this
            # checker’s own concise assertion message.
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=2.0,
        )
    except subprocess.TimeoutExpired as exc:
        raise AssertionError(f"{mode} reader blocked opening a FIFO") from exc
    if completed.returncode != 0:
        raise AssertionError(f"{mode} FIFO reader did not fail closed (exit={completed.returncode})")


def test_fifo_readers() -> None:
    if not hasattr(os, "mkfifo"):
        raise AssertionError("FIFO falsifiers require os.mkfifo")
    with tempfile.TemporaryDirectory(prefix="candidate-tree-fifo-") as temporary:
        root = Path(temporary).resolve(strict=True)
        schema_fifo = root / "schema.json"
        artifact_fifo = root / "artifact.json"
        preparer_fifo = root / "preparer.json"
        for fifo in (schema_fifo, artifact_fifo, preparer_fifo):
            os.mkfifo(fifo)
        _fifo_probe(SCHEMA_PATH, "candidate_fifo_schema", "schema", schema_fifo, root)
        _fifo_probe(WIRE_PATH, "candidate_fifo_wire", "artifact", artifact_fifo)
        _fifo_probe(PREPARER_PATH, "candidate_fifo_preparer", "preparer", preparer_fifo)
        source_root = root / "source-root"
        (source_root / "src").mkdir(parents=True)
        source_fifo = source_root / "src" / "fifo.cr"
        os.mkfifo(source_fifo)
        _fifo_probe(WIRE_PATH, "candidate_fifo_source", "source", source_fifo, source_root)


def test_preparer_rejects_symlink_ancestors() -> None:
    preparer = load_module(PREPARER_PATH, "candidate_tree_preparer_under_test")
    with tempfile.TemporaryDirectory(prefix="candidate-tree-preparer-") as temporary:
        root = Path(temporary).resolve(strict=True)
        real_parent = root / "real" / "nested"
        real_parent.mkdir(parents=True)
        source = real_parent / "input.json"
        source.write_bytes(b"{}")
        alias = root / "alias"
        alias.symlink_to(root / "real", target_is_directory=True)

        try:
            # The symlink is an earlier ancestor of the final parent path:
            # opening only `path.parent` with O_NOFOLLOW would still follow it.
            preparer.read_regular(alias / "nested" / "input.json", 1024)
        except preparer.PreparationError:
            pass
        else:
            raise AssertionError("module reader followed a symlink in a parent component")

        output_through_alias = alias / "nested" / "published.json"
        try:
            preparer.write_exclusive(output_through_alias, b"{}", 1024)
        except preparer.PreparationError:
            pass
        else:
            raise AssertionError("exclusive publisher followed a symlink in a parent component")
        if (real_parent / "published.json").exists():
            raise AssertionError("refused symlink-ancestor output left a published file")


def test_schema_integer_caps() -> None:
    original = (ROOT / "tools/candidate/source_closure_candidate_schema_v4.json").read_text(encoding="utf-8")
    document = json.loads(original)
    document["capture_limits"]["members"] = float(document["capture_limits"]["members"])
    with tempfile.TemporaryDirectory(prefix="candidate-tree-schema-") as temporary:
        path = Path(temporary).resolve(strict=True) / "schema.json"
        path.write_text(json.dumps(document), encoding="utf-8")
        try:
            schema_module.load_verified_schema(ROOT, path)
        except schema_module.CandidateSchemaError:
            return
    raise AssertionError("floating point capture limit was accepted as an integer cap")


def test_schema_v4_transition(schema: dict[str, Any]) -> None:
    for version in ("v1", "v2", "v3"):
        try:
            schema_module.load_verified_schema(ROOT, ROOT / f"tools/candidate/source_closure_candidate_schema_{version}.json")
        except schema_module.CandidateSchemaError:
            pass
        else:
            raise AssertionError(f"historical {version} schema map was accepted by the current v4 loader")

    previous = json.loads((ROOT / "tools/candidate/source_closure_candidate_schema_v3.json").read_text(encoding="utf-8"))
    current = json.loads((ROOT / "tools/candidate/source_closure_candidate_schema_v4.json").read_text(encoding="utf-8"))
    previous_kinds = previous["enum_domains"]["SyntaxNodeKind"]
    current_kinds = current["enum_domains"]["SyntaxNodeKind"]
    if current_kinds[: len(previous_kinds)] != previous_kinds:
        raise AssertionError("v4 SyntaxNodeKind must preserve every v3 ordinal")
    if current_kinds[len(previous_kinds):] != [
        "ProcLiteral", "ProcLiteralArrow", "ProcLiteralParameter", "ProcLiteralBody", "Break", "Next",
    ]:
        raise AssertionError("v4 SyntaxNodeKind must append the ProcLiteral and loop-transfer kinds in order")
    if current["coverage"]["enum_domains"] != current["enum_domains"]:
        raise AssertionError("v4 duplicated enum-domain copies disagree")

    # The wire reader must reject a caller-supplied historical map even when
    # the artifact itself carries the current v4 wire identity.
    document, capture, member, source = setup_method_keyword_separator(schema)
    expect_wire_error(
        "historical v3 schema map supplied to current v4 wire reader",
        lambda: validate_document(document, capture, member, source, previous),
    )

    def kinds(document: dict[str, Any]) -> list[str]:
        return document["enum_domains"]["SyntaxNodeKind"]

    def both_kinds(document: dict[str, Any]) -> list[str]:
        return document["coverage"]["enum_domains"]["SyntaxNodeKind"]

    mutations = (
        ("duplicate enum copy mismatch", lambda d: both_kinds(d).pop()),
        (
            "reordered duplicate enum copies",
            lambda d: (kinds(d).reverse(), both_kinds(d).reverse()),
        ),
        (
            "missing Next from both enum copies",
            lambda d: (kinds(d).pop(), both_kinds(d).pop()),
        ),
        (
            "duplicated Next in both enum copies",
            lambda d: (kinds(d).append("Next"), both_kinds(d).append("Next")),
        ),
        (
            "Break and Next order reversed",
            lambda d: (
                kinds(d).__setitem__(-2, "Next"),
                kinds(d).__setitem__(-1, "Break"),
                both_kinds(d).__setitem__(-2, "Next"),
                both_kinds(d).__setitem__(-1, "Break"),
            ),
        ),
    )
    for label, mutate in mutations:
        candidate = copy.deepcopy(current)
        mutate(candidate)
        with tempfile.TemporaryDirectory(prefix="candidate-tree-v4-schema-") as temporary:
            path = Path(temporary).resolve(strict=True) / "schema.json"
            path.write_text(json.dumps(candidate), encoding="utf-8")
            try:
                schema_module.load_verified_schema(ROOT, path)
            except schema_module.CandidateSchemaError:
                continue
        raise AssertionError(f"{label}: invalid v4 enum domains were accepted")


def main() -> None:
    schema = schema_module.load_verified_schema(ROOT)
    test_graph_guards(schema)
    test_method_keyword_separator_leaf(schema)
    test_integer_literal_storage_types(schema)
    test_run_directory_guards(schema)
    test_schema_integer_caps()
    test_schema_v4_transition(schema)
    test_loop_transfer_wire(schema)
    test_postfix_transfer_ownership(schema)
    test_loop_transfer_ancestry_depth(schema)
    test_fifo_readers()
    test_preparer_rejects_symlink_ancestors()
    print("candidate source-closure wire checks: PASS")


if __name__ == "__main__":
    main()
