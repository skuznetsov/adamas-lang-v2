#!/usr/bin/env python3
"""Strict, source-bound v4 transport probe for the selected Proc fixture.

This is a bounded wire-reader control for one compiled MemberSerializer result.
It does not establish source-closure membership, parser parity, type checking,
or normalization.
"""

from __future__ import annotations

import argparse
import copy
import hashlib
import importlib.util
import json
import sys
from pathlib import Path
from types import ModuleType
from typing import Any, Callable


ROOT = Path(__file__).resolve().parents[2]
SCHEMA_LOADER_REL = Path("tools/candidate/source_closure_candidate_schema.py")
SCHEMA_V3_REL = Path("tools/candidate/source_closure_candidate_schema_v3.json")
SCHEMA_V4_REL = Path("tools/candidate/source_closure_candidate_schema_v4.json")
WIRE_REL = Path("tools/candidate/source_closure_candidate_tree/wire.py")
PROC_HELPER_REL = Path("tools/candidate/source_closure_candidate_tree/proc_literal_wire.py")
SOURCE_REL = Path("spec/frontend/fixtures/parser_source_span_full_file/proc_literal_probe.cr")
SERIALIZER_ARTIFACT_REL = Path(
    ".cache/oracle/verification/owner-static-method/test-gate/runs/"
    "owner-static-proc-literal-v4-serializer-20261009-01/tmp/proc-literal-wire.json"
)

CAPTURE_IDENTITY = {
    "manifest_sha256": "a" * 64,
    "closure_sha256": "b" * 64,
    "head": "c" * 40,
    "pin": {"version": "1.21.1", "commit": "d" * 40, "tree": "e" * 40},
}
SYNTHETIC_MEMBER_PATH = "src/adamas_v2/frontend/proc_literal_wire_fixture.cr"
EXPECTED_PROC_SOURCES = (
    "->(value : Int32) { value }",
    "->(context : StatementContext, grant : IndexWriteStatementGrant?) { parse_atom_with_postfix(context, grant) }",
    "->(receiver : NodeRef, context : StatementContext, grant : IndexWriteStatementGrant?) { parse_receiver_postfix(receiver, context, grant) }",
)
EXPECTED_WIRE_REFUSALS = (
    "duplicate-json-key-with-valid-outer-hash",
    "wrong-outer-hash",
    "unknown-top-level-key",
    "unknown-node-key",
    "unknown-node-kind",
    "foreign-arena-reference",
    "out-of-range-reference",
    "proc-edge-order",
    "duplicate-parent-edge",
    "unreachable-allocation",
    "cycle-forward-edge",
    "wrong-current-wire-identifier",
    "caller-schema-map-digest",
    "wrong-current-map-identity",
    "arrow-span-is-not-source-token",
    "parameter-name-span-is-not-source-name",
    "nilable-parameter-type-is-not-path",
    "arrow-metadata",
    "caller-capture-identity",
    "member-identity",
    "source-bytes-do-not-match-member",
    "source-authenticated-arrow-mismatch",
    "artifact-cap",
)


class ProbeFailure(Exception):
    pass


def load_module(path: Path, name: str) -> ModuleType:
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise ProbeFailure(f"cannot load fixed module {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ProbeFailure(message)


def require_rejected(
    label: str,
    action: Callable[[], Any],
    error_type: type[BaseException],
    expected_fragment: str | None = None,
) -> None:
    try:
        action()
    except error_type as exc:
        if expected_fragment is not None and expected_fragment not in str(exc):
            raise ProbeFailure(
                f"{label}: wrong refusal ({type(exc).__name__}: {exc})"
            ) from exc
        return
    except Exception as exc:  # The boundary must refuse with its typed error.
        raise ProbeFailure(
            f"{label}: unexpected error ({type(exc).__name__}: {exc})"
        ) from exc
    raise ProbeFailure(f"{label}: malformed input was accepted")


def span_start(node: dict[str, Any]) -> int:
    return int(node["span"]["start_byte"])


def span_end(node: dict[str, Any]) -> int:
    return int(node["span"]["end_byte"])


def node_slot(node: dict[str, Any]) -> int:
    return int(node["ref"]["slot"])


def source_slice(source: bytes, span: dict[str, Any]) -> bytes:
    return source[int(span["start_byte"]):int(span["end_byte"])]


def source_path_name(
    path: dict[str, Any], by_slot: dict[int, dict[str, Any]], source: bytes
) -> str:
    """Reconstruct the selected one-segment Path from its owned leaf."""
    require(path["kind"] == "Path", "Proc parameter type is not a Path")
    require(path["name"] is None and path["name_span"] is None, "Path carries leaf-name metadata")
    require(path["path_is_absolute"] is False, "selected Proc type Path must be relative")
    children = path["children"]
    require(len(children) == 1, "selected Proc type Path must have one segment")

    segment = by_slot[int(children[0]["slot"])]
    require(segment["kind"] == "PathSegment", "Path child is not a PathSegment")
    require(not segment["children"], "PathSegment unexpectedly has children")
    name = segment["name"]
    require(type(name) is str and bool(name), "PathSegment has no exact name")
    path_span = path["span"]
    segment_span = segment["span"]
    require(
        path_span["revision_ref"] == segment_span["revision_ref"]
        and path_span["start_byte"] == segment_span["start_byte"]
        and path_span["end_byte"] == segment_span["end_byte"],
        "one-segment Path span does not match its PathSegment",
    )
    require(
        source_slice(source, segment_span) == name.encode("utf-8"),
        "PathSegment name does not match its source bytes",
    )
    return name


def check_compiled_proc_profile(document: dict[str, Any], source: bytes) -> dict[str, int]:
    require(
        document["parse"] == {"status": "Complete", "issue": None},
        "compiled serializer did not retain a Complete parse result",
    )
    require(
        document["projection"] == {"status": "Complete", "issue": None},
        "compiled serializer did not retain a Complete projection result",
    )
    tree = document["tree"]
    nodes = tree["nodes"]
    by_slot = {node_slot(node): node for node in nodes}
    proc_nodes = sorted(
        (node for node in nodes if node["kind"] == "ProcLiteral"),
        key=span_start,
    )
    arrow_nodes = [node for node in nodes if node["kind"] == "ProcLiteralArrow"]
    parameter_nodes = [node for node in nodes if node["kind"] == "ProcLiteralParameter"]
    body_nodes = [node for node in nodes if node["kind"] == "ProcLiteralBody"]
    require(len(proc_nodes) == 3, "expected exactly three ProcLiteral nodes")
    require(len(arrow_nodes) == 3, "expected exactly three ProcLiteralArrow nodes")
    require(len(parameter_nodes) == 6, "expected exactly six ProcLiteralParameter nodes")
    require(len(body_nodes) == 3, "expected exactly three ProcLiteralBody nodes")

    observed_sources = [source_slice(source, node["span"]).decode("utf-8") for node in proc_nodes]
    require(
        tuple(observed_sources) == EXPECTED_PROC_SOURCES,
        "serialized ProcLiteral source spans differ from the selected fixture",
    )

    expected_params = (("value",), ("context", "grant"), ("receiver", "context", "grant"))
    expected_types = (
        ("Int32",),
        ("StatementContext", "IndexWriteStatementGrant?"),
        ("NodeRef", "StatementContext", "IndexWriteStatementGrant?"),
    )
    expected_body_names = ("value", "parse_atom_with_postfix", "parse_receiver_postfix")
    expected_call_arguments = ((), ("context", "grant"), ("receiver", "context", "grant"))
    for proc, param_names, type_names, body_name, argument_names in zip(
        proc_nodes, expected_params, expected_types, expected_body_names, expected_call_arguments
    ):
        children = proc["children"]
        require(len(children) == len(param_names) + 2, "ProcLiteral child arity mismatch")
        arrow = by_slot[int(children[0]["slot"])]
        params = [by_slot[int(ref["slot"])] for ref in children[1:-1]]
        body = by_slot[int(children[-1]["slot"])]
        require(arrow["kind"] == "ProcLiteralArrow", "ProcLiteral does not start with Arrow")
        require(source_slice(source, arrow["span"]) == b"->", "Arrow span is not the exact token")
        require(body["kind"] == "ProcLiteralBody", "ProcLiteral does not end with Body")
        require(source_slice(source, body["span"]).startswith(b"{"), "Body span omits its opening brace")
        require(source_slice(source, body["span"]).endswith(b"}"), "Body span omits its closing brace")
        require(tuple(param["name"] for param in params) == param_names, "Proc parameter order mismatch")
        for param, expected_type in zip(params, type_names):
            require(param["kind"] == "ProcLiteralParameter", "unexpected Proc parameter node")
            require(len(param["children"]) == 1, "Proc parameter must have one type child")
            type_node = by_slot[int(param["children"][0]["slot"])]
            type_text = source_slice(source, type_node["span"]).decode("utf-8")
            require(type_text == expected_type, "Proc parameter type source differs from fixture")
            if expected_type.endswith("?"):
                require(type_node["kind"] == "NilableType", "nullable Proc type lost its NilableType node")
                require(len(type_node["children"]) == 1, "nullable Proc type must have one Path child")
                type_node = by_slot[int(type_node["children"][0]["slot"])]
                require(type_node["kind"] == "Path", "nullable Proc type child is not a Path")
                expected_path_name = expected_type[:-1]
            else:
                require(type_node["kind"] == "Path", "Proc parameter type is not the declared Path form")
                expected_path_name = expected_type
            require(
                source_path_name(type_node, by_slot, source) == expected_path_name,
                "Proc parameter type name mismatch",
            )
            require(source_slice(source, param["name_span"]).decode("utf-8") == param["name"], "parameter name span mismatch")
        body_children = body["children"]
        require(len(body_children) == 1, "selected Proc body is not a single expression")
        expression = by_slot[int(body_children[0]["slot"])]
        require(expression["kind"] in ("Var", "Call"), "selected Proc expression kind mismatch")
        if expression["kind"] == "Var":
            require(expression["name"] == body_name, "selected Proc variable body mismatch")
            require(not expression["children"], "selected Proc variable body has unexpected children")
        else:
            require(expression["name"] == body_name, "selected Proc call body mismatch")
            require(expression["call_form"] == "ParenthesizedDirect", "selected Proc call form mismatch")
            call_arguments = [by_slot[int(ref["slot"])] for ref in expression["children"]]
            require(
                tuple(argument["name"] for argument in call_arguments) == argument_names,
                "selected Proc call argument order mismatch",
            )
            require(
                all(argument["kind"] == "Var" and not argument["children"] for argument in call_arguments),
                "selected Proc call arguments are not leaf Vars",
            )

    return {
        "proc_literal": len(proc_nodes),
        "arrow": len(arrow_nodes),
        "parameter": len(parameter_nodes),
        "body": len(body_nodes),
    }


def helper_probe_nodes(source: bytes) -> tuple[list[dict[str, Any]], list[list[int]], list[list[int]]]:
    """Build the smallest source-bound helper fixture, not a wire artifact."""
    open_paren = source.index(b"(")
    close_paren = source.index(b")", open_paren)
    body_start = source.index(b"{", close_paren)
    body_end = source.index(b"}", body_start) + 1
    name_start = open_paren + 1
    name_end = source.index(b" ", name_start)
    type_start = source.index(b"Int32", name_end)
    type_end = type_start + len(b"Int32")
    expression_start = source.index(b"value", body_start)
    expression_end = expression_start + len(b"value")

    def point_span(start: int, end: int) -> dict[str, Any]:
        return {"start_byte": start, "end_byte": end}

    def node(kind: str, start: int, end: int, name: str | None = None,
             name_span: tuple[int, int] | None = None) -> dict[str, Any]:
        return {
            "kind": kind,
            "span": point_span(start, end),
            "name": name,
            "name_span": point_span(*name_span) if name_span is not None else None,
            "value": None,
            "call_form": None,
            "visibility": None,
            "end_span": None,
            "integer_literal": None,
            "header_span": None,
            "path_is_absolute": False,
            "is_struct": False,
            "is_abstract": False,
            "block_parameters": [],
        }

    nodes = [
        node("ProcLiteral", 0, len(source)),
        node("ProcLiteralArrow", 0, 2),
        node("ProcLiteralParameter", name_start, type_end, "value", (name_start, name_end)),
        node("Path", type_start, type_end, "Int32"),
        node("ProcLiteralBody", body_start, body_end),
        node("Var", expression_start, expression_end, "value"),
    ]
    child_slots = [[1, 2, 4], [], [3], [], [5], []]
    spans = [[0, len(source)], [0, 2], [name_start, type_end], [type_start, type_end], [body_start, body_end], [expression_start, expression_end]]
    return nodes, child_slots, spans


def check_helper_gap_controls(helper: ModuleType) -> int:
    passed = 0
    for gap in (b" ", b"\t"):
        source = b"->" + gap + b"(value : Int32) { value }"
        nodes, child_slots, spans = helper_probe_nodes(source)
        helper.validate_proc_literal_wire(nodes, child_slots, spans, source)
        passed += 1
    for gap in (b"\n", b" # comment\n"):
        source = b"->" + gap + b"(value : Int32) { value }"
        nodes, child_slots, spans = helper_probe_nodes(source)
        require_rejected(
            f"arrow-gap-{gap!r}",
            lambda: helper.validate_proc_literal_wire(nodes, child_slots, spans, source),
            helper.ProcLiteralWireError,
        )
        passed += 1
    return passed


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--artifact", required=True)
    parser.add_argument("--source", required=True)
    return parser.parse_args()


def run() -> dict[str, Any]:
    args = parse_args()
    require(args.artifact == SERIALIZER_ARTIFACT_REL.as_posix(), "unexpected serializer artifact path")
    require(args.source == SOURCE_REL.as_posix(), "unexpected Proc fixture path")
    require(ROOT.is_dir() and ROOT.resolve() == ROOT, "repository root is not canonical")

    schema_loader = load_module(ROOT / SCHEMA_LOADER_REL, "_proc_literal_v4_schema_loader")
    wire = load_module(ROOT / WIRE_REL, "_proc_literal_v4_wire")
    helper = load_module(ROOT / PROC_HELPER_REL, "_proc_literal_v4_helper")
    schema, schema_sha256 = schema_loader.load_verified_schema_binding(
        ROOT, ROOT / SCHEMA_V4_REL
    )
    capture_identity = {**CAPTURE_IDENTITY, "schema_sha256": schema_sha256}
    source = wire._read_artifact(
        ROOT / SOURCE_REL,
        cap=wire.MAX_SOURCE_BYTES_EACH,
        label="selected Proc fixture",
    )
    artifact = wire._read_artifact(
        ROOT / SERIALIZER_ARTIFACT_REL,
        cap=wire.MAX_ARTIFACT_BYTES_EACH,
        label="compiled Proc serializer output",
    )
    fixture_sha256 = hashlib.sha256(source).hexdigest()
    expected_member = {
        "order": 0,
        "path": SYNTHETIC_MEMBER_PATH,
        "bytes": len(source),
        "sha256": fixture_sha256,
    }
    document = wire.validate_artifact_bytes(
        artifact,
        expected_sha256=hashlib.sha256(artifact).hexdigest(),
        expected_member=expected_member,
        capture=capture_identity,
        schema=schema,
        source_bytes=source,
        cap=wire.MAX_ARTIFACT_BYTES_EACH,
    )
    counts = check_compiled_proc_profile(document, source)
    helper_controls = check_helper_gap_controls(helper)
    refusal_controls: list[str] = []
    schema_controls: list[str] = []

    def validate_document(
        changed: dict[str, Any],
        *,
        member: dict[str, Any] = expected_member,
        source_bytes: bytes = source,
        schema_value: dict[str, Any] = schema,
        capture_value: dict[str, Any] = capture_identity,
    ) -> dict[str, Any]:
        raw = wire.canonical_json(changed)
        return wire.validate_artifact_bytes(
            raw,
            expected_sha256=hashlib.sha256(raw).hexdigest(),
            expected_member=member,
            capture=capture_value,
            schema=schema_value,
            source_bytes=source_bytes,
            cap=wire.MAX_ARTIFACT_BYTES_EACH,
        )

    def refuse(label: str, action: Callable[[], Any], fragment: str | None = None) -> None:
        require_rejected(label, action, wire.CandidateWireError, fragment)
        refusal_controls.append(label)

    def reject_doc(label: str, mutate: Callable[[dict[str, Any]], None], fragment: str | None = None) -> None:
        changed = copy.deepcopy(document)
        mutate(changed)
        refuse(
            label,
            lambda: validate_document(changed),
            fragment,
        )

    # Strict raw JSON refusal: duplicate key is rejected even with its own digest.
    raw = wire.canonical_json(document)
    duplicate_needle = b'"schema":"adamas-v2-candidate-syntax-graph/v4"'
    require(duplicate_needle in raw, "canonical artifact lacks expected schema identifier")
    duplicated = raw.replace(
        duplicate_needle,
        duplicate_needle + b',"schema":"adamas-v2-candidate-syntax-graph/v4"',
        1,
    )
    refuse(
        "duplicate-json-key-with-valid-outer-hash",
        lambda: wire.validate_artifact_bytes(
            duplicated,
            expected_sha256=hashlib.sha256(duplicated).hexdigest(),
            expected_member=expected_member,
            capture=capture_identity,
            schema=schema,
            source_bytes=source,
            cap=wire.MAX_ARTIFACT_BYTES_EACH,
        ),
    )

    refuse(
        "wrong-outer-hash",
        lambda: wire.validate_artifact_bytes(
            artifact,
            expected_sha256="0" * 64,
            expected_member=expected_member,
            capture=capture_identity,
            schema=schema,
            source_bytes=source,
            cap=wire.MAX_ARTIFACT_BYTES_EACH,
        ),
    )

    reject_doc("unknown-top-level-key", lambda value: value.update({"unreviewed": True}))
    reject_doc(
        "unknown-node-key",
        lambda value: next(
            node for node in value["tree"]["nodes"] if node["kind"] == "ProcLiteral"
        ).update({"unreviewed": True}),
    )
    reject_doc(
        "unknown-node-kind",
        lambda value: next(
            node for node in value["tree"]["nodes"] if node["kind"] == "ProcLiteral"
        ).update({"kind": "ProcLiteralFuture"}),
    )
    reject_doc(
        "foreign-arena-reference",
        lambda value: next(
            node for node in value["tree"]["nodes"] if node["kind"] == "ProcLiteral"
        )["children"][0].update({"arena_ref": "a1"}),
    )
    reject_doc(
        "out-of-range-reference",
        lambda value: next(
            node for node in value["tree"]["nodes"] if node["kind"] == "ProcLiteral"
        )["children"][0].update({"slot": 999999}),
    )

    def reverse_proc_edges(value: dict[str, Any]) -> None:
        node = next(node for node in value["tree"]["nodes"] if node["kind"] == "ProcLiteral")
        node["children"][0], node["children"][-1] = node["children"][-1], node["children"][0]

    reject_doc("proc-edge-order", reverse_proc_edges)

    def duplicate_parent_edge(value: dict[str, Any]) -> None:
        nodes = value["tree"]["nodes"]
        proc = next(node for node in nodes if node["kind"] == "ProcLiteral")
        body = next(
            node
            for node in nodes
            if node["ref"]["slot"] == proc["children"][-1]["slot"]
        )
        body["children"].append(copy.deepcopy(proc["children"][0]))

    reject_doc("duplicate-parent-edge", duplicate_parent_edge, "more than one incoming child edge")

    def orphan_parameter_allocation(value: dict[str, Any]) -> None:
        proc = next(node for node in value["tree"]["nodes"] if node["kind"] == "ProcLiteral")
        proc["children"].pop(1)

    reject_doc("unreachable-allocation", orphan_parameter_allocation, "missing parent or orphan node")

    def cycle_forward_edge(value: dict[str, Any]) -> None:
        nodes = value["tree"]["nodes"]
        proc = next(node for node in nodes if node["kind"] == "ProcLiteral")
        body = next(
            node
            for node in nodes
            if node["ref"]["slot"] == proc["children"][-1]["slot"]
        )
        body["children"].append(copy.deepcopy(value["tree"]["root"]))

    reject_doc("cycle-forward-edge", cycle_forward_edge, "does not point to an earlier allocation")

    reject_doc(
        "wrong-current-wire-identifier",
        lambda value: value.update({"schema": "adamas-v2-candidate-syntax-graph/v3"}),
        "candidate wire identity is unsupported",
    )

    def forged_map_digest(value: dict[str, Any]) -> None:
        value["capture"]["schema_sha256"] = "0" * 64

    reject_doc(
        "caller-schema-map-digest",
        forged_map_digest,
        "capture schema-map digest differs from caller-bound input",
    )

    stale_schema_value = copy.deepcopy(schema)
    stale_schema_value["schema_id"] = "adamas-v2-candidate-syntax-graph/v3"
    refuse(
        "wrong-current-map-identity",
        lambda: validate_document(document, schema_value=stale_schema_value),
        "candidate schema map is not the current v4 identity",
    )

    def forged_arrow_span(value: dict[str, Any]) -> None:
        node = next(node for node in value["tree"]["nodes"] if node["kind"] == "ProcLiteralArrow")
        node["span"]["start_byte"] += 1

    reject_doc("arrow-span-is-not-source-token", forged_arrow_span)

    def forged_parameter_name_span(value: dict[str, Any]) -> None:
        node = next(
            node
            for node in value["tree"]["nodes"]
            if node["kind"] == "ProcLiteralParameter"
        )
        node["name_span"]["end_byte"] -= 1

    reject_doc(
        "parameter-name-span-is-not-source-name",
        forged_parameter_name_span,
        "does not match source bytes",
    )

    def forged_nilable_parameter_type(value: dict[str, Any]) -> None:
        nodes = value["tree"]["nodes"]
        nilable = next(node for node in nodes if node["kind"] == "NilableType")
        path = next(
            node
            for node in nodes
            if node["ref"]["slot"] == nilable["children"][0]["slot"]
        )
        path["kind"] = "StringLiteral"

    reject_doc(
        "nilable-parameter-type-is-not-path",
        forged_nilable_parameter_type,
        "nilable type is not one Path",
    )

    def forged_arrow_metadata(value: dict[str, Any]) -> None:
        node = next(node for node in value["tree"]["nodes"] if node["kind"] == "ProcLiteralArrow")
        node["name"] = "forged"

    reject_doc("arrow-metadata", forged_arrow_metadata)

    def forged_capture(value: dict[str, Any]) -> None:
        value["capture"]["head"] = "f" * 40

    reject_doc("caller-capture-identity", forged_capture)

    def forged_member(value: dict[str, Any]) -> None:
        value["member"]["path"] = "src/adamas_v2/frontend/other.cr"

    reject_doc("member-identity", forged_member)

    bad_source = source + b"x"
    refuse(
        "source-bytes-do-not-match-member",
        lambda: validate_document(document, source_bytes=bad_source),
        "authenticated member bytes differ",
    )

    source_with_bad_arrow = source.replace(b"->", b"=>", 1)
    changed_arrow_doc = copy.deepcopy(document)
    changed_arrow_member = dict(expected_member)
    changed_arrow_member["bytes"] = len(source_with_bad_arrow)
    changed_arrow_member["sha256"] = hashlib.sha256(source_with_bad_arrow).hexdigest()
    changed_arrow_doc["member"].update(changed_arrow_member)
    refuse(
        "source-authenticated-arrow-mismatch",
        lambda: validate_document(
            changed_arrow_doc,
            member=changed_arrow_member,
            source_bytes=source_with_bad_arrow,
        ),
        "ProcLiteral transport is invalid",
    )

    require_rejected(
        "archival-v3-map-is-not-a-current-v4-reader-profile",
        lambda: schema_loader.load_verified_schema_binding(ROOT, ROOT / SCHEMA_V3_REL),
        schema_loader.CandidateSchemaError,
    )
    schema_controls.append("archival-v3-map-is-not-a-current-v4-reader-profile")

    refuse(
        "artifact-cap",
        lambda: wire.validate_artifact_bytes(
            artifact,
            expected_sha256=hashlib.sha256(artifact).hexdigest(),
            expected_member=expected_member,
            capture=capture_identity,
            schema=schema,
            source_bytes=source,
            cap=max(0, len(artifact) - 1),
        ),
    )
    require(
        tuple(refusal_controls) == EXPECTED_WIRE_REFUSALS,
        "strict wire refusal-control roster changed unexpectedly",
    )
    require(
        tuple(schema_controls) == ("archival-v3-map-is-not-a-current-v4-reader-profile",),
        "schema-loader refusal-control roster changed unexpectedly",
    )
    return {
        "status": "accepted",
        "scope": "selected compiled ProcLiteral v4 transport and source-binding controls",
        "artifact_sha256": hashlib.sha256(artifact).hexdigest(),
        "source_sha256": fixture_sha256,
        "schema_sha256": schema_sha256,
        "synthetic_member_path": SYNTHETIC_MEMBER_PATH,
        "proc_family_counts": counts,
        "helper_arrow_gap_controls": helper_controls,
        "strict_refusal_controls": len(refusal_controls),
        "strict_refusal_labels": refusal_controls,
        "schema_loader_refusal_controls": len(schema_controls),
        "schema_loader_refusal_labels": schema_controls,
        "total_positive_and_refusal_controls": 1 + helper_controls + len(refusal_controls) + len(schema_controls),
    }


def main() -> int:
    try:
        result = run()
    except (ProbeFailure, OSError, ValueError, KeyError, TypeError) as exc:
        print(f"proc-literal v4 wire check failed: {type(exc).__name__}: {exc}", file=sys.stderr)
        return 1
    except Exception as exc:
        print(f"proc-literal v4 wire check failed unexpectedly: {type(exc).__name__}: {exc}", file=sys.stderr)
        return 1
    print(json.dumps(result, sort_keys=True, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
