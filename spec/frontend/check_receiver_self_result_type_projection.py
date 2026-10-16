#!/usr/bin/env python3
"""Compare receiver-qualified ``: self`` candidate wire artifacts with pinned full ASTs.

The checker accepts capture and candidate paths explicitly. ``prepare`` only
authenticates Pin evidence and emits compiler inputs; ``verify`` compares the
supplied candidate wire artifacts with the pinned ASTs. It does not establish
that a candidate executable produced those wires. Candidate execution
provenance must be supported separately by the associated supervised receipts.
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
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
VISIBILITY_PROJECTION_PATH = ROOT / "tools/candidate/visibility_receiver_method_projection.py"
SERIALIZER_PATH = ROOT / "tools/candidate/source_span_candidate_wire.cr"
ORACLE_MANIFEST = ROOT / "tools/oracle/oracle-manifest.json"
CONTROL_ROOT = ROOT / "spec/frontend/fixtures/parser_source_span_visibility_receiver_method_v1"
PROFILE = "visibility-receiver-method-full-ast-v1"
SELECTOR = "visibility-receiver-method-v1"
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"
PIN_COMMIT = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
PIN_TREE = "730a7bb495489de56f9d9681e2f6fbcf86d64794"
PIN_COMPILER_SHA256 = "0fbbf5525be2735361d085caddab74fb4bf81d64f76eb99d9d137ff106dcb3b8"
PIN_RESULTS_SHA256 = "a20d9102de7f8868cc9035aa4bd33d1dc386030a17fe94304e053a0c1137aa71"
ORACLE_MANIFEST_SHA256 = "d281592abd3e7f88874602cff71cbdbd8bb1c93046584aab6e9a7f881911bd97"

# source hash, source bytes, AST nodes, root kind, raw Pin-output hash,
# canonical AST hash
PIN_CASES: dict[str, tuple[str, int, int, str, str, str]] = {
    "direct-one-param": (
        "1ea4440c5b8b3b91c2bd5d8779e51a6b519831aacf2151b4e745200947a4bf58", 78, 8,
        "Crystal::ClassDef", "146576c6714db80afffb367f91ff3fcb5b97ec199aa5661a1caeb50ad2614495",
        "017336870dccd2336267b97903732d09209926666dd0dadbdc87bc8e3f647b1d",
    ),
    "direct-four-param": (
        "aee48987bc367d7d0e32d2d0bdf43092f8b3b6f226764adc1cd825b07d767652", 145, 14,
        "Crystal::ClassDef", "1a484b6d53321463715479917ffd2ae07bf5bb2de08886b123234f58595e80c3",
        "051b9fc2a30a589ace3076d87eadb75c1ee89f495a3439e370494e1b46d53fd0",
    ),
    "private-one-param": (
        "719b99da57904769a7b7be0ec5a0ee328e6c7c5d60e224610b8ff21fa8a80876", 84, 9,
        "Crystal::ClassDef", "57c9e51c8dc619873a9a6629a6aa9322afec1a05bbed33be4dd1246213ffce03",
        "e4e44f02e69967af52cadc0613fbfb34ec274ae5362e21b2c23185a65fc3a204",
    ),
    "protected-one-param": (
        "ad8494c3a159bdc1dd63e4da6063d2e3bbd3d37d1de9bad1f5e98bd7cea1f845", 88, 9,
        "Crystal::ClassDef", "1459d5794c510bbd1126e33fb4d50f723bb73ad030fe69eaf9fb135df9187067",
        "7fdad696b9467178e5e74159f13d93846f3f7be2f6b50b5ed963b576c5d913a1",
    ),
}

# Checked-in full-AST controls: a receiver-free ordinary method, a zero-parameter
# receiver method, and the previously-supported zero-parameter receiver : self.
CONTROLS: dict[str, tuple[str, str, int, str]] = {
    "private_class_plain_method_control": (
        "bd358fc6d91fd164d053daebd6599c3b989d296f77a9b7b20039783d9e10f762",
        "a45c60b4d345da45ca8eeeeada383e2ba5b0cdbf567d636a6b2faa1c083094ed", 8,
        "Crystal::ClassDef",
    ),
    "direct_module_self_method_control": (
        "9ffd6548b23001cef112d23b189a43c3eca3e48c61da720b8d72dddd537e732e",
        "6b6788f5ce5f5ce06d7a36463fa3ec6642fcb25d70e0d9ea500820e74a6118d4", 6,
        "Crystal::ModuleDef",
    ),
    "private_class_self_result": (
        "22e9c8a5c7f7b00487f5f963946261e2f85523ab9ab6f8e3ac3c3bbe61bfd588",
        "315c32454230e6ae3effabb26069469b3acbe6e1dfb4157785d3c0ae9346aebf", 7,
        "Crystal::ClassDef",
    ),
}


class CheckError(RuntimeError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckError(message)


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def read_json(path: Path) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        raise CheckError(f"cannot read JSON {path}: {error}") from error


def file_bytes(path: Path) -> bytes:
    require(path.is_file() and not path.is_symlink(), f"input must be a regular non-symlink file: {path}")
    return path.read_bytes()


def load_normalizer() -> Any:
    spec = importlib.util.spec_from_file_location("receiver_self_result_normalizer", NORMALIZER_PATH)
    require(spec is not None and spec.loader is not None, "cannot load the SourceSpan normalizer")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def pin_nodes(root: dict[str, Any]) -> list[dict[str, Any]]:
    nodes: list[dict[str, Any]] = []
    pending = [root]
    while pending:
        node = pending.pop()
        require(isinstance(node, dict), "Pin AST contains a non-object node")
        nodes.append(node)
        children = node.get("children")
        require(isinstance(children, list), "Pin AST node children are not ordered")
        for child in reversed(children):
            require(isinstance(child, dict) and set(child) == {"edge", "node"}, "Pin AST edge wrapper changed")
            pending.append(child["node"])
    return nodes


def authenticate_capture(capture_root: Path) -> dict[str, dict[str, Any]]:
    require(capture_root.is_dir() and not capture_root.is_symlink(), "Pin capture root is missing or symlinked")
    manifest_path = capture_root / "pin-results.json"
    manifest_bytes = file_bytes(manifest_path)
    require(sha256(manifest_bytes) == PIN_RESULTS_SHA256, "Pin result manifest bytes changed")
    manifest = read_json(manifest_path)
    require(manifest.get("schema") == 1, "Pin result manifest schema changed")
    rows = {row.get("fixture"): row for row in manifest.get("results", [])}
    require(set(rows) == set(PIN_CASES), "Pin result roster changed")
    cases: dict[str, dict[str, Any]] = {}
    for case_id, (source_hash, source_len, nodes_expected, root_kind, output_hash, ast_hash) in PIN_CASES.items():
        source_path = capture_root / "fixtures" / f"{case_id}.cr"
        output_path = capture_root / "outputs" / f"pin-{case_id}.json"
        source = file_bytes(source_path)
        output_bytes = file_bytes(output_path)
        require(len(source) == source_len and sha256(source) == source_hash, f"Pin source identity changed: {case_id}")
        require(sha256(output_bytes) == output_hash, f"raw Pin AST output changed: {case_id}")
        capture = read_json(output_path)
        require(
            capture.get("schema") == 1
            and capture.get("profile") == "source-span-full-file-pin-ast-v1"
            and capture.get("source_sha256") == source_hash
            and capture.get("source_bytes") == source_len
            and capture.get("root_kind") == root_kind
            and capture.get("node_count") == nodes_expected,
            f"Pin AST envelope changed: {case_id}",
        )
        pin = capture.get("pin", {})
        require(
            pin.get("version") == "1.21.1"
            and pin.get("commit") == PIN_COMMIT
            and pin.get("tree") == PIN_TREE
            and pin.get("parse_mode") == "Normal"
            and pin.get("eof_checked") is True,
            f"Pin identity or parse completeness changed: {case_id}",
        )
        ast = capture.get("ast")
        require(isinstance(ast, dict) and ast.get("kind") == root_kind, f"Pin AST root changed: {case_id}")
        preorder = pin_nodes(ast)
        require(len(preorder) == nodes_expected, f"Pin AST node count changed: {case_id}")
        require([node.get("id") for node in preorder] == list(range(nodes_expected)), f"Pin preorder IDs changed: {case_id}")
        canonical = json.dumps(ast, sort_keys=True, separators=(",", ":")).encode("utf-8")
        require(sha256(canonical) == ast_hash, f"canonical Pin AST digest changed: {case_id}")

        row = rows[case_id]
        require(
            row.get("source_sha256") == source_hash
            and row.get("ast_output_sha256") == output_hash
            and row.get("root_kind") == root_kind
            and row.get("node_count") == nodes_expected
            and row.get("exit_code") == 0
            and row.get("child_reaped") is True
            and row.get("group_absent_at_return") is True
            and row.get("streams_complete") is True
            and row.get("pin", {}).get("version") == "1.21.1"
            and row.get("pin", {}).get("commit") == PIN_COMMIT
            and row.get("pin", {}).get("tree") == PIN_TREE
            and row.get("pin", {}).get("eof_checked") is True,
            f"Pin result receipt summary changed: {case_id}",
        )
        step_dir = capture_root / "steps" / f"pin-{case_id}"
        receipt_path = step_dir / "step-result.json"
        receipt = read_json(receipt_path)
        require(
            receipt.get("schema") == "adamas-supervised-direct-child/v2"
            and receipt.get("status") == "complete"
            and receipt.get("exit_code") == 0
            and receipt.get("child_reaped") is True
            and receipt.get("group_absent_at_return") is True
            and receipt.get("streams_complete") is True
            and receipt.get("timed_out") is False
            and receipt.get("output_cap_exceeded") is False
            and receipt.get("reader_errors") == [],
            f"Pin process lifecycle receipt is incomplete: {case_id}",
        )
        for stream_name in ("stdout", "stderr"):
            stream_record = receipt[stream_name]
            stream_path = step_dir / stream_record["path"]
            stream_bytes = file_bytes(stream_path)
            require(
                stream_record.get("eof_observed") is True
                and stream_record.get("stored_bytes") == len(stream_bytes)
                and stream_record.get("stored_sha256") == sha256(stream_bytes),
                f"Pin {stream_name} receipt does not authenticate its stream: {case_id}",
            )
            if stream_name == "stdout":
                require(stream_bytes == output_bytes, f"Pin stdout differs from AST artifact: {case_id}")
            else:
                require(not stream_bytes, f"Pin stderr is not empty: {case_id}")
        owner = receipt.get("environment_owner", {})
        require(owner.get("execution_root") == str(capture_root), f"Pin execution root changed: {case_id}")
        expected_device = capture_root.stat().st_dev
        require(
            all(item.get("device") == expected_device for item in owner.get("identities", [])),
            f"Pin run environment was not on the capture device: {case_id}",
        )
        fixture = {
            "schema": 1,
            "profile": PROFILE,
            "source": source.decode("utf-8"),
            "source_sha256": source_hash,
            "pin": {
                "commit": PIN_COMMIT,
                "parse_mode": "Normal",
                "ast": ast,
                "node_count": nodes_expected,
            },
        }
        cases[case_id] = {"fixture": fixture, "source": source, "node_count": nodes_expected, "origin": "fresh-pin"}
    return cases


def authenticate_controls() -> dict[str, dict[str, Any]]:
    controls: dict[str, dict[str, Any]] = {}
    for case_id, (fixture_hash, source_hash, count, root_kind) in CONTROLS.items():
        path = CONTROL_ROOT / f"{case_id}.json"
        data = file_bytes(path)
        require(sha256(data) == fixture_hash, f"checked-in Pin control changed: {case_id}")
        fixture = read_json(path)
        source = fixture.get("source", "").encode("utf-8")
        pin = fixture.get("pin", {})
        require(
            fixture.get("schema") == 1
            and fixture.get("profile") == PROFILE
            and fixture.get("source_sha256") == source_hash
            and sha256(source) == source_hash
            and pin.get("commit") == PIN_COMMIT
            and pin.get("tree") == PIN_TREE
            and pin.get("parse_mode") == "Normal"
            and pin.get("parse_status") == "accepted"
            and pin.get("root_kind") == root_kind
            and pin.get("node_count") == count,
            f"checked-in Pin control identity changed: {case_id}",
        )
        controls[case_id] = {"fixture": fixture, "source": source, "node_count": count, "origin": "checked-in-pin-control"}
    return controls


def snapshot_inputs(capture_root: Path, crystal: Path) -> dict[str, Any]:
    paths = [ROOT / "src/adamas_v2.cr"]
    paths.extend(sorted((ROOT / "src/adamas_v2").rglob("*.cr")))
    paths.extend([
        SERIALIZER_PATH,
        NORMALIZER_PATH,
        VISIBILITY_PROJECTION_PATH,
        Path(__file__).resolve(),
        ORACLE_MANIFEST,
    ])
    paths.extend(CONTROL_ROOT / f"{case_id}.json" for case_id in CONTROLS)
    paths.extend([capture_root / "pin-results.json"])
    for case_id in PIN_CASES:
        paths.extend([
            capture_root / "fixtures" / f"{case_id}.cr",
            capture_root / "outputs" / f"pin-{case_id}.json",
            capture_root / "steps" / f"pin-{case_id}" / "step-result.json",
            capture_root / "steps" / f"pin-{case_id}" / "stdout.bin",
            capture_root / "steps" / f"pin-{case_id}" / "stderr.bin",
        ])
    paths.append(crystal)
    entries: dict[str, dict[str, Any]] = {}
    for path in sorted(set(paths), key=lambda item: str(item)):
        data = file_bytes(path)
        if path.is_relative_to(ROOT):
            key = "repo:" + str(path.relative_to(ROOT))
        elif path == crystal:
            key = "pinned-crystal"
        else:
            key = "pin-evidence:" + str(path.relative_to(capture_root))
        entries[key] = {"bytes": len(data), "sha256": sha256(data)}
    return entries


def physical_external(root: Path, label: str) -> None:
    require(root.is_dir() and not root.is_symlink(), f"{label} must be an existing non-symlink directory")
    require(root.stat().st_dev != ROOT.stat().st_dev, f"{label} must be on a physical device outside the repository")


def candidate_input(source: bytes) -> dict[str, Any]:
    return {"source": source.decode("utf-8"), "source_sha256": sha256(source)}


def prepare(args: argparse.Namespace) -> int:
    capture_root = args.capture_root.resolve(strict=True)
    evidence_root = args.evidence_root.resolve(strict=True)
    crystal = args.crystal.resolve(strict=True)
    physical_external(capture_root, "Pin capture root")
    physical_external(evidence_root, "candidate evidence root")
    require(crystal.is_file() and not crystal.is_symlink(), "pinned Crystal path must be a regular non-symlink file")
    require(sha256(file_bytes(crystal)) == PIN_COMPILER_SHA256, "pinned Crystal executable digest changed")
    manifest = file_bytes(ORACLE_MANIFEST)
    require(sha256(manifest) == ORACLE_MANIFEST_SHA256, "oracle manifest bytes changed")
    oracle = read_json(ORACLE_MANIFEST)
    require(oracle.get("toolchain", {}).get("llvm_version") == "22.1.8", "oracle manifest no longer pins LLVM 22.1.8")
    require(oracle.get("toolchain", {}).get("llvm_dylib_sha256") == "3254f266415c302894d3efb930e52337c4250026f8e21940cf3954563f60f977", "oracle LLVM shared-library identity changed")
    cases = authenticate_capture(capture_root)
    cases.update(authenticate_controls())
    input_dir = evidence_root / "candidate-inputs"
    reports = evidence_root / "reports"
    temp = evidence_root / "tmp"
    for directory in (input_dir, reports, temp):
        directory.mkdir(mode=0o700, exist_ok=True)
        require(not directory.is_symlink() and directory.stat().st_dev == evidence_root.stat().st_dev, "candidate work directory changed device or became a symlink")
    for case_id, row in cases.items():
        (input_dir / f"{case_id}.json").write_text(
            json.dumps(candidate_input(row["source"]), sort_keys=True, indent=2) + "\n", encoding="utf-8"
        )
    snapshot = snapshot_inputs(capture_root, crystal)
    snapshot_document = {
        "schema": 1,
        "phase": "pre-candidate",
        "capture_root_device": capture_root.stat().st_dev,
        "evidence_root_device": evidence_root.stat().st_dev,
        "oracle_manifest_sha256": ORACLE_MANIFEST_SHA256,
        "pinned_crystal_sha256": PIN_COMPILER_SHA256,
        "source_tool_and_pin_evidence_inputs": snapshot,
    }
    (reports / "input-manifest-before.json").write_text(
        json.dumps(snapshot_document, sort_keys=True, indent=2) + "\n", encoding="utf-8"
    )
    print(
        "preflight passed: 4 fresh Pin artifacts and receipts authenticated; "
        "3 checked-in full-AST controls authenticated; candidate parity not measured"
    )
    return 0


def find_nodes(root: dict[str, Any], kind: str) -> list[dict[str, Any]]:
    matches: list[dict[str, Any]] = []
    pending = [root]
    while pending:
        node = pending.pop()
        if node.get("kind") == kind:
            matches.append(node)
        pending.extend(reversed(node.get("children", [])))
    return matches


def candidate_row(wire: dict[str, Any]) -> dict[str, Any]:
    require(wire.get("schema") == 1 and wire.get("candidate") == "AdamasV2", "candidate wire envelope changed")
    rows = wire.get("cases")
    require(isinstance(rows, list) and len(rows) == 1 and rows[0].get("name") == "source-span", "wire must have exactly one SourceSpan row")
    row = rows[0]
    require(row.get("status") == "Complete" and isinstance(row.get("tree"), dict), "candidate parser did not produce a Complete tree")
    return row


def compare(
    normalizer: Any,
    wire: dict[str, Any],
    fixture: dict[str, Any],
    temp_root: Path,
    *,
    selector: bool = True,
) -> dict[str, Any]:
    with tempfile.TemporaryDirectory(prefix="receiver-self-result-", dir=temp_root) as directory:
        base = Path(directory)
        candidate_path = base / "candidate.json"
        fixture_path = base / "fixture.json"
        candidate_path.write_text(json.dumps(wire), encoding="utf-8")
        fixture_path.write_text(json.dumps(fixture), encoding="utf-8")
        options: dict[str, Any] = {"def_field_schema": DEF_SCHEMA, "ast_field_schema": AST_SCHEMA}
        if selector:
            options["visibility_receiver_method_schema"] = SELECTOR
        return normalizer.compare_files(candidate_path, fixture_path, **options)


def expect_rejected(
    normalizer: Any,
    wire: dict[str, Any],
    fixture: dict[str, Any],
    temp_root: Path,
    *,
    label: str,
    expected: str,
    selector: bool = True,
) -> None:
    try:
        compare(normalizer, wire, fixture, temp_root, selector=selector)
    except normalizer.ProjectionError as error:
        require(expected in str(error), f"{label} reached {str(error)!r}, expected {expected!r}")
        return
    raise CheckError(f"{label} unexpectedly projected")


def check_mutants(
    normalizer: Any,
    wires: dict[str, dict[str, Any]],
    cases: dict[str, dict[str, Any]],
    temp_root: Path,
) -> int:
    direct = cases["direct-one-param"]["fixture"]
    base = wires["direct-one-param"]
    root = candidate_row(base)["tree"]["root"]

    bad_receiver = copy.deepcopy(base)
    receiver = find_nodes(candidate_row(bad_receiver)["tree"]["root"], "MethodSelfReceiver")
    require(len(receiver) == 1, "direct positive no longer contains one receiver")
    receiver[0]["value"] = "this"
    expect_rejected(normalizer, bad_receiver, direct, temp_root, label="wrong receiver leaf", expected="MethodSelfReceiver is only admitted as an exact self receiver leaf")

    bad_result_span = copy.deepcopy(base)
    result = find_nodes(candidate_row(bad_result_span)["tree"]["root"], "SelfType")
    require(len(result) == 1 and result[0]["span"][1] > result[0]["span"][0], "direct positive Self result shape changed")
    result[0]["span"][1] -= 1
    expect_rejected(normalizer, bad_result_span, direct, temp_root, label="short Self result span", expected="receiver MethodDef result must end at its signature boundary")

    bad_self_parameter = copy.deepcopy(base)
    params = find_nodes(candidate_row(bad_self_parameter)["tree"]["root"], "MethodParameter")
    require(len(params) == 1 and len(params[0]["children"]) == 1, "direct one-parameter fixture shape changed")
    params[0]["children"][0]["kind"] = "SelfType"
    params[0]["children"][0]["value"] = "self"
    expect_rejected(normalizer, bad_self_parameter, direct, temp_root, label="Self-typed receiver parameter", expected="receiver parameters require one typed ordinary Path/Nilable restriction")

    bad_default = copy.deepcopy(base)
    params = find_nodes(candidate_row(bad_default)["tree"]["root"], "MethodParameter")
    params[0]["children"].append({
        "ref": 999, "kind": "ParameterDefault", "span": params[0]["span"],
        "path_is_absolute": False, "is_struct": False, "is_abstract": False, "children": [],
    })
    expect_rejected(normalizer, bad_default, direct, temp_root, label="defaulted receiver parameter", expected="receiver parameters require one typed ordinary Path/Nilable restriction")

    # The existing colon-only receiver route remains zero-parameter. A small
    # malformed-tree mutant adds one signature parameter to that route; the
    # source-anchored method-header guard must refuse it before projection.
    colon_control = wires["direct_module_self_method_control"]
    colon_fixture = cases["direct_module_self_method_control"]["fixture"]
    bad_colon_parameters = copy.deepcopy(colon_control)
    method = find_nodes(candidate_row(bad_colon_parameters)["tree"]["root"], "MethodDef")
    require(len(method) == 1, "zero-parameter receiver control method shape changed")
    signature = find_nodes(method[0], "MethodSignature")
    require(len(signature) == 1 and signature[0]["span"][0] < len(colon_fixture["source"]), "colon-only receiver signature shape changed")
    result_type = signature[0]["children"][0]
    start, end = result_type["span"]
    signature[0]["children"].insert(0, {
        "ref": 999, "kind": "MethodParameter", "span": [start, end], "name": "arg", "name_span": [start, start + 1],
        "path_is_absolute": False, "is_struct": False, "is_abstract": False,
        "children": [copy.deepcopy(result_type)],
    })
    expect_rejected(normalizer, bad_colon_parameters, colon_fixture, temp_root, label="colon-only receiver result with parameters", expected="method parameter follows its result Path")

    private = cases["private-one-param"]["fixture"]
    private_wire = wires["private-one-param"]
    bad_owner = copy.deepcopy(private_wire)
    visibility = find_nodes(candidate_row(bad_owner)["tree"]["root"], "VisibilityModifier")
    require(len(visibility) == 1, "private receiver case no longer has one visibility wrapper")
    candidate_row(bad_owner)["tree"]["root"] = visibility[0]
    expect_rejected(normalizer, bad_owner, private, temp_root, label="ownerless visibility-wrapped Self result", expected="visibility receiver MethodDef requires a direct nominal declaration owner")

    protected = cases["protected-one-param"]["fixture"]
    bad_visibility = copy.deepcopy(wires["protected-one-param"])
    wrappers = find_nodes(candidate_row(bad_visibility)["tree"]["root"], "VisibilityModifier")
    require(len(wrappers) == 1, "protected receiver case no longer has one visibility wrapper")
    wrappers[0]["visibility"] = "Private"
    expect_rejected(normalizer, bad_visibility, protected, temp_root, label="visibility source mismatch", expected="visibility modifier must own its exact source token")
    return 7


def verify(args: argparse.Namespace) -> int:
    capture_root = args.capture_root.resolve(strict=True)
    evidence_root = args.evidence_root.resolve(strict=True)
    crystal = args.crystal.resolve(strict=True)
    physical_external(capture_root, "Pin capture root")
    physical_external(evidence_root, "candidate evidence root")
    require(sha256(file_bytes(crystal)) == PIN_COMPILER_SHA256, "pinned Crystal executable digest changed")
    before_path = evidence_root / "reports" / "input-manifest-before.json"
    before = read_json(before_path)
    require(before.get("phase") == "pre-candidate", "missing pre-candidate source snapshot")
    current = snapshot_inputs(capture_root, crystal)
    require(current == before.get("source_tool_and_pin_evidence_inputs"), "source/tool/Pin inputs changed after the pre-run snapshot")

    cases = authenticate_capture(capture_root)
    cases.update(authenticate_controls())
    wire_root = evidence_root / "candidate-wires"
    wires: dict[str, dict[str, Any]] = {}
    node_count = 0
    for case_id, case in cases.items():
        wire_path = wire_root / f"{case_id}.json"
        wire_bytes = file_bytes(wire_path)
        wire = read_json(wire_path)
        row = candidate_row(wire)
        require(row["tree"].get("source_sha256") == sha256(case["source"]), f"candidate source identity changed: {case_id}")
        result = compare(load_normalizer(), wire, case["fixture"], evidence_root / "tmp")
        require(result.get("projected_node_count") == case["node_count"], f"full AST node count changed: {case_id}")
        wires[case_id] = wire
        node_count += result["projected_node_count"]

    # The two controls retain their historical no-selector routes. The
    # zero-parameter receiver Self control still requires the explicit slice.
    normalizer = load_normalizer()
    for case_id in ("private_class_plain_method_control", "direct_module_self_method_control"):
        legacy_fixture = copy.deepcopy(cases[case_id]["fixture"])
        legacy_fixture["profile"] = "source-span"
        result = compare(normalizer, wires[case_id], legacy_fixture, evidence_root / "tmp", selector=False)
        require(result.get("projected_node_count") == cases[case_id]["node_count"], f"legacy control changed: {case_id}")
    legacy_zero_self = copy.deepcopy(cases["private_class_self_result"]["fixture"])
    legacy_zero_self["profile"] = "source-span"
    try:
        compare(normalizer, wires["private_class_self_result"], legacy_zero_self, evidence_root / "tmp", selector=False)
    except normalizer.ProjectionError as error:
        require("visibility-wrapped receiver MethodDef is outside this exact SourceSpan grammar" in str(error), "zero-parameter receiver Self control hit an unexpected omitted-selector guard")
    else:
        raise CheckError("zero-parameter receiver Self control bypassed the explicit selector")

    mutants = check_mutants(normalizer, wires, cases, evidence_root / "tmp")
    after_path = evidence_root / "reports" / "input-manifest-after.json"
    after = {
        "schema": 1,
        "phase": "post-candidate",
        "source_tool_and_pin_evidence_inputs": snapshot_inputs(capture_root, crystal),
    }
    require(after["source_tool_and_pin_evidence_inputs"] == before["source_tool_and_pin_evidence_inputs"], "source/tool inputs changed during candidate verification")
    after_path.write_text(json.dumps(after, sort_keys=True, indent=2) + "\n", encoding="utf-8")
    report = {
        "schema": 1,
        "claim": "full-ast-artifact-parity",
        "candidate_execution_provenance": "not established by this checker; authenticate separately from supervised receipts",
        "pin_fresh_capture_cases": len(PIN_CASES),
        "checked_in_full_ast_controls": len(CONTROLS),
        "full_ast_comparisons": len(cases),
        "pin_nodes_compared": node_count,
        "legacy_selector_controls": 3,
        "retained_guard_mutants_rejected": mutants,
        "pin_compiler_sha256": PIN_COMPILER_SHA256,
        "oracle_manifest_sha256": ORACLE_MANIFEST_SHA256,
        "source_inputs_unchanged": True,
    }
    report_path = evidence_root / "reports" / "verification.json"
    report_path.write_text(json.dumps(report, sort_keys=True, indent=2) + "\n", encoding="utf-8")
    print(
        f"receiver Self-result full-AST artifact parity passed: {len(PIN_CASES)} fresh Pin pairs; "
        f"{len(CONTROLS)} checked-in full-AST controls; {node_count} Pin nodes; "
        f"3 legacy-selector controls; {mutants} retained-guard mutants rejected; "
        "candidate execution provenance is external to this checker"
    )
    return 0


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=("prepare", "verify"))
    parser.add_argument("--capture-root", type=Path, required=True)
    parser.add_argument("--evidence-root", type=Path, required=True)
    parser.add_argument("--crystal", type=Path, required=True)
    args = parser.parse_args()
    try:
        return prepare(args) if args.mode == "prepare" else verify(args)
    except (CheckError, OSError, ValueError, KeyError, TypeError) as error:
        print(f"receiver Self-result projection check failed: {error}")
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
