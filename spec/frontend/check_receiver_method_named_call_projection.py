#!/usr/bin/env python3
"""Check named-call projection through direct and visibility-wrapped methods.

The capture-root mode consumes only supervised candidate/Pin evidence. The
remaining checks exercise narrow selector and owner-boundary counterexamples;
they never launch the Crystal parser or alter captured artifacts.
"""
from __future__ import annotations

import argparse
import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import sys
from types import SimpleNamespace
from typing import Any, Callable, NamedTuple


ROOT = Path(__file__).resolve().parents[2]
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
PROFILE = "source-span"
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"
NAMED_SCHEMA = "named-call-arguments-v1"
VISIBILITY_SCHEMA = "visibility-receiver-method-v1"
PIN_COMMIT = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
PIN_TREE = "730a7bb495489de56f9d9681e2f6fbcf86d64794"
CANDIDATE_SHA256 = "ca5d69e8e80746482e9025430635e359aaba9e0cd89ef73e12fe25fe2435826c"

BUNDLE_SHA256 = "5001df90ab82608d6739579e7856420339876acb116c5220a60ef2a78573f2b3"
CANDIDATE_MANIFEST_SHA256 = "529d332cb4eeaf7f832e0182c3d37dfec9b08c9fb08210d811a8a03019650074"
CANDIDATE_MATRIX_SHA256 = "e2e6bed7312630a80e58b1ff0087768e50b3e47160953cc64a37b9bffb7b7203"
CAPTURE_MATRIX_SHA256 = "43c8d8bd0bfb91becb304cee03d55a398f853baf756275dcdaa6532103335186"
OWNER_MANIFEST_SHA256 = "93be0ac5662a4c8c86a73b154477f0920cb0ba2ef0d454a64a014323537d9af6"
OWNER_MATRIX_SHA256 = "fb3d682dda11089551b92873d32f3fbcb582f7ee1d81f83d0fb59430f92754ba"
SAME_LINE_MATRIX_SHA256 = "0f1a588f400caf429b31878575a10644d9c28d7b3ebe0117cd604fe74623af3e"

COMPLETE_IDS = {
    "named_call_arguments_direct",
    "named_call_arguments_receiver",
    "receiver_direct_class_trivia_self",
    "receiver_module_make_self",
    "receiver_struct_make_self",
    "receiver_private_make_self",
    "receiver_protected_make_self",
    "receiver_private_receiver_free",
    "receiver_protected_receiver_free",
    "receiver_same_line_self_probe",
}
UNSUPPORTED_IDS = {
    "named_call_arguments_constant_key",
    "named_call_arguments_string_key",
    "named_call_arguments_command_style",
}
VISIBLE_IDS = {
    "receiver_private_make_self",
    "receiver_protected_make_self",
    "receiver_private_receiver_free",
    "receiver_protected_receiver_free",
}


class CheckError(RuntimeError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckError(message)


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def file_sha256(path: Path) -> str:
    return sha256(path.read_bytes())


def read_json(path: Path) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        raise CheckError(f"cannot read JSON {path}: {error}") from error


def load_normalizer() -> Any:
    spec = importlib.util.spec_from_file_location("receiver_named_call_normalizer", NORMALIZER_PATH)
    require(spec is not None and spec.loader is not None, "cannot load SourceSpan normalizer")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def checked_path(root: Path, value: str) -> Path:
    raw = Path(value)
    path = (raw if raw.is_absolute() else root / raw).resolve(strict=True)
    require(path.is_relative_to(root), f"capture path escaped its root: {path}")
    return path


def check_hash(root: Path, value: str, expected: str, label: str) -> Path:
    path = checked_path(root, value)
    require(file_sha256(path) == expected, f"{label} hash changed: {path}")
    return path


def candidate_case(path: Path, label: str) -> tuple[dict[str, Any], dict[str, Any]]:
    envelope = read_json(path)
    require(
        type(envelope) is dict and envelope.get("schema") == 1 and envelope.get("candidate") == "AdamasV2",
        f"{label}: candidate wire envelope changed",
    )
    cases = envelope.get("cases")
    require(type(cases) is list and len(cases) == 1, f"{label}: expected one source-span case")
    case = cases[0]
    require(case.get("name") == PROFILE and case.get("status") == "Complete", f"{label}: candidate is not Complete")
    tree = case.get("tree")
    require(type(tree) is dict and type(tree.get("root")) is dict, f"{label}: candidate root is absent")
    return envelope, tree


def pin_fixture(root: Path, row: dict[str, Any]) -> tuple[Path, dict[str, Any], bytes]:
    fixture_path = checked_path(root, row["path"])
    require(file_sha256(fixture_path) == row["sha256"], f"{row['case_id']}: Pin wrapper hash changed")
    fixture = read_json(fixture_path)
    require(fixture.get("profile") == PROFILE and fixture.get("schema") == 1, f"{row['case_id']}: fixture route changed")
    source = fixture.get("source")
    require(type(source) is str, f"{row['case_id']}: fixture source is not text")
    source_bytes = source.encode("utf-8")
    require(
        len(source_bytes) == row["source_bytes"] and sha256(source_bytes) == row["source_sha256"]
        and fixture.get("source_sha256") == row["source_sha256"],
        f"{row['case_id']}: source bytes or digest changed",
    )
    return fixture_path, fixture, source_bytes


def check_pin_capture(root: Path, row: dict[str, Any], fixture: dict[str, Any], source: bytes) -> None:
    raw_path_key = "raw_pin_path" if "raw_pin_path" in row else "pin_raw_output_path"
    raw_hash_key = "raw_pin_sha256" if "raw_pin_sha256" in row else "pin_raw_output_sha256"
    raw_path = checked_path(root, row[raw_path_key])
    raw_bytes = raw_path.read_bytes()
    require(sha256(raw_bytes) == row[raw_hash_key], f"{row['case_id']}: raw Pin stdout hash changed")
    raw = json.loads(raw_bytes)
    pin = fixture["pin"]
    require(raw == pin["raw_capture_envelope"], f"{row['case_id']}: fixture no longer carries the complete raw Pin envelope")
    require(raw.get("ast") == pin.get("ast"), f"{row['case_id']}: Pin AST was altered while packaging")
    require(raw.get("source_sha256") == row["source_sha256"] and raw.get("source_bytes") == len(source),
            f"{row['case_id']}: raw Pin source binding changed")
    require(raw.get("node_count") == pin.get("node_count") and raw.get("root_kind") == pin.get("root_kind"),
            f"{row['case_id']}: packaged Pin root metadata is not raw-derived")
    lineage = raw.get("pin")
    require(type(lineage) is dict, f"{row['case_id']}: raw Pin lineage is absent")
    require(
        lineage.get("commit") == PIN_COMMIT and lineage.get("tree") == PIN_TREE
        and lineage.get("parse_mode") == "Normal" and lineage.get("eof_checked") is True,
        f"{row['case_id']}: Pin lineage or EOF evidence changed",
    )
    receipt_path_key = "raw_pin_receipt_path" if "raw_pin_receipt_path" in row else "pin_receipt"
    receipt_hash_key = "raw_pin_receipt_sha256" if "raw_pin_receipt_sha256" in row else "pin_receipt_sha256"
    check_hash(root, row[receipt_path_key], row[receipt_hash_key], f"{row['case_id']} Pin receipt")


def compare_one(normalizer: Any, candidate_path: Path, fixture_path: Path, *, visible: bool) -> dict[str, Any]:
    options = {
        "profile": PROFILE,
        "def_field_schema": DEF_SCHEMA,
        "ast_field_schema": AST_SCHEMA,
        "named_call_arguments_schema": NAMED_SCHEMA,
    }
    if visible:
        options["visibility_receiver_method_schema"] = VISIBILITY_SCHEMA
    return normalizer.compare_files(candidate_path, fixture_path, **options)


def walk(root: dict[str, Any]) -> list[dict[str, Any]]:
    nodes: list[dict[str, Any]] = []
    pending = [root]
    while pending:
        node = pending.pop()
        require(type(node) is dict, "candidate tree contains a non-object node")
        nodes.append(node)
        children = node.get("children")
        require(type(children) is list, "candidate children are not ordered lists")
        pending.extend(reversed(children))
    return nodes


def find_node(root: dict[str, Any], kind: str) -> dict[str, Any]:
    matches = [node for node in walk(root) if node.get("kind") == kind]
    require(len(matches) == 1, f"expected one {kind}, found {len(matches)}")
    return matches[0]


def find_parent(root: dict[str, Any], target: dict[str, Any]) -> tuple[dict[str, Any], int]:
    for node in walk(root):
        for index, child in enumerate(node["children"]):
            if child is target:
                return node, index
    raise CheckError("target node has no parent")


def expect_rejected(label: str, action: Callable[[], Any], fragment: str | None = None) -> None:
    try:
        action()
    except ValueError as error:
        if fragment is not None:
            require(fragment in str(error), f"{label}: rejection had an unexpected reason: {error}")
        return
    raise CheckError(f"{label}: forged or incompatible input was accepted")


def named_module(normalizer: Any) -> Any:
    return normalizer._named_call_arguments_projection_module()


def exact_options(source: bytes, *, visible: bool = False) -> dict[str, Any]:
    options = {
        "profile": PROFILE,
        "def_field_schema": DEF_SCHEMA,
        "ast_field_schema": AST_SCHEMA,
        "named_call_arguments_schema": NAMED_SCHEMA,
    }
    if visible:
        options["visibility_receiver_method_schema"] = VISIBILITY_SCHEMA
    return options


def authenticated_graph(source_root: dict[str, Any], *, neutral_blocks: bool) -> Any:
    class Ref(NamedTuple):
        arena_ref: str
        slot: int

    raw_nodes = walk(source_root)
    refs = [Ref("a0", index) for index in range(len(raw_nodes))]
    slots = {id(node): index for index, node in enumerate(raw_nodes)}
    nodes: dict[Any, dict[str, Any]] = {}
    for ref, raw in zip(refs, raw_nodes, strict=True):
        node = {key: copy.deepcopy(value) for key, value in raw.items() if key != "children"}
        start, end = raw["span"]
        node["span"] = {"revision_ref": "r0", "start_byte": start, "end_byte": end}
        node["children"] = [
            {"arena_ref": "a0", "slot": slots[id(child)]} for child in raw["children"]
        ]
        if node.get("kind") == "NamedArgument":
            start, end = node["name_span"]
            node["name_span"] = {"revision_ref": "r0", "start_byte": start, "end_byte": end}
            if neutral_blocks:
                node["block_parameters"] = []
        nodes[ref] = node
    return SimpleNamespace(by_slot=refs, nodes=nodes)


def check_capture_matrix(root: Path, normalizer: Any) -> dict[str, tuple[dict[str, Any], bytes, Path]]:
    bundle_path = check_hash(root, "reports/pin-fixture-bundle-manifest-v2.json", BUNDLE_SHA256, "Pin bundle manifest")
    candidate_manifest_path = check_hash(root, "reports/candidate-wire-matrix-manifest.json", CANDIDATE_MANIFEST_SHA256, "candidate matrix manifest")
    check_hash(root, "reports/candidate-wire-matrix.json", CANDIDATE_MATRIX_SHA256, "candidate matrix")
    check_hash(root, "reports/capture-matrix-raw.json", CAPTURE_MATRIX_SHA256, "raw capture matrix")
    owner_manifest_path = check_hash(root, "reports/owner-controls-capture-manifest-v2.json", OWNER_MANIFEST_SHA256, "owner-control manifest")
    check_hash(root, "reports/candidate-wire-owner-controls-matrix.json", OWNER_MATRIX_SHA256, "owner-control matrix")
    check_hash(root, "reports/candidate-wire-same-line-probe.json", SAME_LINE_MATRIX_SHA256, "same-line candidate matrix")

    bundle = read_json(bundle_path)
    candidate_manifest = read_json(candidate_manifest_path)
    owner_manifest = read_json(owner_manifest_path)
    binary = checked_path(root, candidate_manifest["candidate_binary"]["path"])
    require(file_sha256(binary) == CANDIDATE_SHA256 == candidate_manifest["candidate_binary"]["sha256"], "candidate binary hash changed")
    require(candidate_manifest["profile"] == PROFILE and candidate_manifest["def_field_schema"] == DEF_SCHEMA
            and candidate_manifest["ast_field_schema"] == AST_SCHEMA, "candidate capture profile changed")

    candidate_matrix = read_json(checked_path(root, candidate_manifest["matrix_path"]))
    core_cases = {case["name"]: case for case in candidate_matrix["cases"]}
    require(set(core_cases) == COMPLETE_IDS - {"receiver_private_receiver_free", "receiver_protected_receiver_free", "receiver_same_line_self_probe"} | UNSUPPORTED_IDS,
            "main capture matrix row set changed")
    require(
        {name for name, case in core_cases.items() if case.get("status") == "Unsupported"} == UNSUPPORTED_IDS
        and all("tree" not in core_cases[name] for name in UNSUPPORTED_IDS),
        "natural Unsupported controls changed or acquired synthesized trees",
    )
    require(
        {row["row_id"] for row in candidate_manifest["rows"]} == set(core_cases),
        "candidate matrix manifest row set differs from captured matrix",
    )
    for row in candidate_manifest["rows"]:
        require(core_cases[row["row_id"]]["status"] == row["status"], f"{row['row_id']}: candidate status changed")
        if row["status"] == "Unsupported":
            require(row.get("candidate_output_path") is None and row.get("candidate_output_sha256") is None,
                    f"{row['row_id']}: unsupported control has a tree output")

    owner_matrix = read_json(checked_path(root, owner_manifest["matrix_path"]))
    owner_cases = {case["name"]: case for case in owner_matrix["cases"]}
    require(set(owner_cases) == {"receiver_private_receiver_free", "receiver_protected_receiver_free"},
            "receiver-free visibility control set changed")
    owner_rows = {row["row_id"]: row for row in owner_manifest["rows"]}
    require(set(owner_rows) == set(owner_cases), "receiver-free owner manifest row set changed")

    probe = bundle["probe_rows"]
    require(len(probe) == 1 and probe[0]["case_id"] == "receiver_same_line_self_probe", "same-line probe identity changed")
    require(set(row["case_id"] for row in bundle["complete_rows"]) == COMPLETE_IDS - {"receiver_same_line_self_probe"},
            "Pin fixture bundle row set changed")
    require(
        bundle.get("capture_matrix_sha256") == CAPTURE_MATRIX_SHA256
        and bundle.get("owner_controls_matrix_sha256") == OWNER_MATRIX_SHA256,
        "Pin bundle matrix bindings changed",
    )

    evidence: dict[str, tuple[dict[str, Any], bytes, Path]] = {}
    bundle_rows = [*bundle["complete_rows"], *probe]
    for row in bundle_rows:
        case_id = row["case_id"]
        _, fixture, source = pin_fixture(root, row)
        check_pin_capture(root, row, fixture, source)
        candidate_path = checked_path(root, row["candidate_output"])
        require(file_sha256(candidate_path) == row["candidate_output_sha256"], f"{case_id}: candidate output hash changed")
        envelope, tree = candidate_case(candidate_path, case_id)
        require(tree.get("source_sha256") == row["source_sha256"], f"{case_id}: candidate source binding changed")

        if case_id in core_cases:
            expected_case = core_cases[case_id]
            require(expected_case.get("status") == "Complete" and expected_case.get("tree") == tree,
                    f"{case_id}: captured candidate differs from matrix tree")
            manifest_row = next(item for item in candidate_manifest["rows"] if item["row_id"] == case_id)
            require(manifest_row["candidate_output_sha256"] == row["candidate_output_sha256"],
                    f"{case_id}: candidate output digest differs across manifests")
            receipt = checked_path(root, manifest_row["candidate_receipt"])
            require(file_sha256(receipt) == manifest_row["candidate_receipt_sha256"], f"{case_id}: candidate receipt hash changed")
        elif case_id in owner_cases:
            owner_row = owner_rows[case_id]
            require(owner_cases[case_id].get("status") == "Complete" and owner_cases[case_id].get("tree") == tree,
                    f"{case_id}: receiver-free candidate differs from matrix tree")
            require(owner_row["candidate_output_sha256"] == row["candidate_output_sha256"],
                    f"{case_id}: owner-control output digest differs across manifests")
            check_hash(root, owner_row["candidate_receipt"], owner_row["candidate_receipt_sha256"], f"{case_id} candidate receipt")
        else:
            require(case_id == "receiver_same_line_self_probe", f"unexpected Complete fixture row: {case_id}")
            probe_envelope = read_json(checked_path(root, candidate_manifest["probe_path"]))
            require(probe_envelope == envelope, "same-line probe candidate envelope differs from its matrix")
            require(file_sha256(checked_path(root, candidate_manifest["probe_path"])) == SAME_LINE_MATRIX_SHA256,
                    "same-line probe candidate envelope hash changed")
        visible = case_id in VISIBLE_IDS
        result = compare_one(normalizer, candidate_path, checked_path(root, row["path"]), visible=visible)
        repeated = compare_one(normalizer, candidate_path, checked_path(root, row["path"]), visible=visible)
        require(result == repeated, f"{case_id}: repeated full projection is nondeterministic")
        require(result["candidate_refs_seen"] == tree["node_count"], f"{case_id}: candidate ref accounting changed")
        require(result["projected_node_count"] == fixture["pin"]["node_count"], f"{case_id}: Pin AST node count changed")
        evidence[case_id] = (tree["root"], source, candidate_path)

    require(set(evidence) == COMPLETE_IDS, "not every supported full-AST row was projected")
    return evidence


def check_selector_routes(normalizer: Any, evidence: dict[str, tuple[dict[str, Any], bytes, Path]], root: Path) -> None:
    module = named_module(normalizer)
    validate = module.validate_legacy_named_call_arguments_selector
    common = {"profile": PROFILE, "def_field_schema": DEF_SCHEMA, "ast_field_schema": AST_SCHEMA}
    require(validate(NAMED_SCHEMA, **common, other_selectors={}), "isolated named-call selector was not admitted")
    require(validate(NAMED_SCHEMA, **common, other_selectors={"visibility_receiver_method_schema": VISIBILITY_SCHEMA}),
            "exact named-call/visibility tuple was not admitted")
    for label, selector, other in (
        ("named schema version", "named-call-arguments-v2", {}),
        ("extra owner selector", NAMED_SCHEMA, {"property_schema": "property-nominal-v1"}),
        ("wrong visibility version", NAMED_SCHEMA, {"visibility_receiver_method_schema": "visibility-receiver-method-v2"}),
    ):
        expect_rejected(label, lambda s=selector, o=other: validate(s, **common, other_selectors=o))
    expect_rejected("wrong profile", lambda: validate(NAMED_SCHEMA, **{**common, "profile": "source-span-v2"}, other_selectors={}))

    direct_source = evidence["receiver_direct_class_trivia_self"][1]
    normalizer.SourceSpanProjector(direct_source, **exact_options(direct_source))
    private_source = evidence["receiver_private_make_self"][1]
    private_options = exact_options(private_source, visible=True)
    projector = normalizer.SourceSpanProjector(private_source, **private_options)
    visibility = sys.modules.get("_adamas_source_span_visibility_receiver_method_projection")
    require(visibility is not None, "visibility owner helper was not loaded by public projection")
    wrapper = find_node(evidence["receiver_private_make_self"][0], "VisibilityModifier")
    visibility.validate_visible_receiver_method_owner(projector, wrapper, "nominal", selector=VISIBILITY_SCHEMA)

    expect_rejected(
        "projector extra selector",
        lambda: normalizer.SourceSpanProjector(
            private_source, **{**private_options, "property_schema": "property-nominal-v1"},
        ),
    )
    forged_projector = normalizer.SourceSpanProjector(private_source, **private_options)
    forged_projector.property_schema = "property-nominal-v1"
    expect_rejected(
        "reciprocal visibility selector composition",
        lambda: visibility.validate_visible_receiver_method_owner(
            forged_projector, wrapper, "nominal", selector=VISIBILITY_SCHEMA,
        ),
    )
    candidate = evidence["receiver_private_make_self"][2]
    fixture = checked_path(root, next(row["path"] for row in read_json(root / "reports/pin-fixture-bundle-manifest-v2.json")["complete_rows"]
                                      if row["case_id"] == "receiver_private_make_self"))
    expect_rejected(
        "public compare_files extra selector",
        lambda: normalizer.compare_files(
            candidate, fixture, **{**private_options, "property_schema": "property-nominal-v1"},
        ),
    )
    expect_rejected(
        "public compare_files wrong named version",
        lambda: normalizer.compare_files(candidate, fixture, **{**private_options, "named_call_arguments_schema": "named-call-arguments-v2"}),
    )


def check_owner_falsifiers(normalizer: Any, evidence: dict[str, tuple[dict[str, Any], bytes, Path]]) -> None:
    named = named_module(normalizer)
    build_raw = named.build_raw_named_call_plan
    direct_root, direct_source, _ = evidence["receiver_direct_class_trivia_self"]
    original = copy.deepcopy(direct_root)
    plan = build_raw(direct_source, direct_root)
    require(plan.occurrence_count > 0 and direct_root == original, "raw named-call bridge changed its input or lost source occurrences")

    omitted = copy.deepcopy(direct_root)
    named_nodes = [node for node in walk(omitted) if node.get("kind") == "NamedArgument"]
    require(named_nodes and all("block_parameters" not in node for node in named_nodes),
            "capture no longer exercises the legacy absent-neutral bridge")
    require(build_raw(direct_source, omitted).occurrence_count == plan.occurrence_count,
            "legacy missing-neutral metadata is no longer normalized by the shallow bridge")
    malformed = copy.deepcopy(direct_root)
    find_node(malformed, "NamedArgument")["block_parameters"] = None
    expect_rejected("explicit malformed neutral metadata", lambda: build_raw(direct_source, malformed))

    graph = authenticated_graph(direct_root, neutral_blocks=True)
    require(named.build_authenticated_named_call_plan(direct_source, graph).occurrence_count == plan.occurrence_count,
            "authenticated graph control with explicit neutral metadata was rejected")
    strict_missing = authenticated_graph(direct_root, neutral_blocks=False)
    expect_rejected("authenticated graph missing neutral metadata",
                    lambda: named.build_authenticated_named_call_plan(direct_source, strict_missing))

    no_receiver = copy.deepcopy(direct_root)
    method = find_node(no_receiver, "MethodDef")
    method["children"].pop(0)
    expect_rejected("dropped self receiver", lambda: build_raw(direct_source, no_receiver))

    retagged = copy.deepcopy(direct_root)
    find_node(retagged, "MethodSelfReceiver")["value"] = "result"
    expect_rejected("retagged self receiver", lambda: build_raw(direct_source, retagged))

    wrong_slots = copy.deepcopy(direct_root)
    method = find_node(wrong_slots, "MethodDef")
    method["children"][1], method["children"][2] = method["children"][2], method["children"][1]
    expect_rejected("swapped signature/body slots", lambda: build_raw(direct_source, wrong_slots))

    proc_boundary = copy.deepcopy(direct_root)
    call = find_node(proc_boundary, "Call")
    parent, slot = find_parent(proc_boundary, call)
    proc = {
        "ref": max(node.get("ref", -1) for node in walk(proc_boundary)) + 1,
        "kind": "ProcLiteral",
        "span": list(call["span"]),
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": [call],
        "block_parameters": [],
    }
    parent["children"][slot] = proc
    expect_rejected("Proc ownership boundary", lambda: build_raw(direct_source, proc),
                    "source-owned named call crosses a non-expression ownership boundary")

    for case_id in ("receiver_private_make_self", "receiver_protected_make_self",
                    "receiver_private_receiver_free", "receiver_protected_receiver_free"):
        source_root, source, _ = evidence[case_id]
        pruned = copy.deepcopy(source_root)
        wrapper = find_node(pruned, "VisibilityModifier")
        method = wrapper["children"][0]
        parent, slot = find_parent(pruned, wrapper)
        parent["children"][slot] = method
        expect_rejected(f"pruned visibility wrapper: {case_id}", lambda r=pruned, s=source: build_raw(s, r),
                        "named call MethodDef is missing its source-owned visibility wrapper")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--capture-root", type=Path, required=True)
    args = parser.parse_args()
    try:
        root = args.capture_root.resolve(strict=True)
        require(root.is_dir(), "capture root is not a directory")
        normalizer = load_normalizer()
        evidence = check_capture_matrix(root, normalizer)
        check_selector_routes(normalizer, evidence, root)
        check_owner_falsifiers(normalizer, evidence)
    except (CheckError, OSError, ValueError) as error:
        print(f"receiver-method named-call projection check failed: {error}")
        return 1
    print("receiver-method named-call projection: PASS (10 full Pin AST projections, 3 Unsupported controls, selector and owner falsifiers)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
