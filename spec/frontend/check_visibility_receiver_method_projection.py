#!/usr/bin/env python3
"""Authenticate visibility/self-method pin fixtures and later candidate projections.

The default run is Python-only and fixture-local. Supplying a real candidate
wire enables exact projection, old-selector preservation, and source-rebased
owner-gap falsifiers. This checker never launches Crystal.
"""

from __future__ import annotations

import argparse
import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import sys
import tempfile
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
FIXTURE_DIR = ROOT / "spec/frontend/fixtures/parser_source_span_visibility_receiver_method_v1"
PROVENANCE = ROOT / "spec/frontend/fixtures/visibility_receiver_method_full_ast_provenance.json"
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
PROFILE = "visibility-receiver-method-full-ast-v1"
SELECTOR = "visibility-receiver-method-v1"
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"
PIN_COMMIT = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
PIN_TREE = "730a7bb495489de56f9d9681e2f6fbcf86d64794"
PIN_COMPILER_SHA256 = "a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6"
PIN_CORPUS_SHA256 = "2922308fe8a5ce112c698dded553fdb59a96bc3620c42ed6640dbd0530e78646"
PIN_RECORD_SHA256 = "365454706d8d743103f548430b2e4880d041bb5501d2f27e3ec99388ac5377a9"
PIN_STDOUT_SHA256 = "9528fd8517640c81e764e6683f9ddd69b9544274d52434eb3007ee33c8b4f23a"
PROVENANCE_SHA256 = "f8660b119c531068819730e1c8d15d488b1fcbfe6347356c411d817767ad1b0f"

# (source SHA-256, byte count, pin node count, root kind, fixture SHA-256)
FIXTURE_BINDINGS: dict[str, tuple[str, int, int, str, str]] = {
    "private_class_self_typed_parameter": (
        "f302c063c54dddd1f4c96b64f195a5d10b3d74672089eaa8f25cf09d4e72be46", 78, 9,
        "Crystal::ClassDef", "d3544ce753830aa03c67fe9bdb05b577e44ae4b9a061cc827df14865cd01cf58",
    ),
    "protected_class_self_empty_parentheses": (
        "fae183d482f23fc89f9b051f32e1c6cdef5c00e499eae4b51cc94d59fbcfd6ae", 65, 7,
        "Crystal::ClassDef", "759b29032dc11960aaba7d7452e409a0a1d814f1a32d4b85fc81cc9333191c05",
    ),
    "private_module_self_no_parameters": (
        "b3bd6756fe0cd595379ab99faa297f528599b9b217fe39132d4bdb91cfa57240", 63, 7,
        "Crystal::ModuleDef", "90279da852f14f16dc8887fe0b8b7c3809ac22d3f58779fce49fa0b62621aeab",
    ),
    "protected_module_self_multiline_parameter": (
        "8f15ffde1095df403d1df32489c5a1d4adedc3a83222d563b1b13a10a2265f0b", 88, 9,
        "Crystal::ModuleDef", "e3dde1604c1ef03001e26915e2a49ef06d9e03e0711e8ca1d5c283b94a645449",
    ),
    "private_class_self_result": (
        "315c32454230e6ae3effabb26069469b3acbe6e1dfb4157785d3c0ae9346aebf", 56, 7,
        "Crystal::ClassDef", "22e9c8a5c7f7b00487f5f963946261e2f85523ab9ab6f8e3ac3c3bbe61bfd588",
    ),
    "private_class_plain_method_control": (
        "a45c60b4d345da45ca8eeeeada383e2ba5b0cdbf567d636a6b2faa1c083094ed", 73, 8,
        "Crystal::ClassDef", "bd358fc6d91fd164d053daebd6599c3b989d296f77a9b7b20039783d9e10f762",
    ),
    "direct_class_self_method_control": (
        "8c7e088e80094fe42d2e165dc410b049eb79ae0e1c53b6f7ee39f0babb71110e", 70, 8,
        "Crystal::ClassDef", "df27110164cdbc0f009ea4affe004fdaf2ba7d841ebb1f66fc8acd240cbdb8b3",
    ),
    "direct_module_self_method_control": (
        "6b6788f5ce5f5ce06d7a36463fa3ec6642fcb25d70e0d9ea500820e74a6118d4", 54, 6,
        "Crystal::ModuleDef", "9ffd6548b23001cef112d23b189a43c3eca3e48c61da720b8d72dddd537e732e",
    ),
    "protected_nested_module_self_method": (
        "0f45db28d4ad337212d1aebd1b276e60d1a5d8411bbe6f17c9d0eca73d835166", 92, 9,
        "Crystal::ClassDef", "9a43731cb5b26ec328991f10dd4612761181097b28743b7383b105e5e5ed29a2",
    ),
}
TARGETS = {
    "private_class_self_typed_parameter",
    "protected_class_self_empty_parentheses",
    "private_module_self_no_parameters",
    "protected_module_self_multiline_parameter",
    "private_class_self_result",
    "protected_nested_module_self_method",
}
LEGACY_CONTROLS = {
    "private_class_plain_method_control",
    "direct_class_self_method_control",
    "direct_module_self_method_control",
}
RECEIVER_METHODS = TARGETS | {
    "direct_class_self_method_control",
    "direct_module_self_method_control",
}


class CheckError(RuntimeError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckError(message)


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def load_json(path: Path) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        raise CheckError(f"cannot read JSON {path}: {error}") from error


def load_normalizer() -> Any:
    spec = importlib.util.spec_from_file_location("visibility_receiver_method_normalizer", NORMALIZER_PATH)
    require(spec is not None and spec.loader is not None, "cannot load SourceSpan normalizer")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(spec.name, None)
        raise
    return module


def pin_ast_nodes(root: Any) -> list[dict[str, Any]]:
    require(isinstance(root, dict), "pin AST root is not an object")
    nodes: list[dict[str, Any]] = []
    pending = [root]
    while pending:
        node = pending.pop()
        require(isinstance(node, dict), "pin AST child is not an object")
        nodes.append(node)
        children = node.get("children")
        require(isinstance(children, list), "pin AST children are not ordered")
        child_nodes = []
        for child in children:
            require(isinstance(child, dict) and set(child) == {"edge", "node"}, "pin AST edge wrapper changed")
            child_nodes.append(child["node"])
        pending.extend(reversed(child_nodes))
    return nodes


def visibility_def(root: dict[str, Any]) -> tuple[dict[str, Any], dict[str, Any]]:
    pending = [root]
    while pending:
        node = pending.pop()
        children = node.get("children", [])
        if node.get("kind") == "Crystal::VisibilityModifier":
            require(len(children) == 1 and children[0].get("edge") == "exp", "visibility AST child edge changed")
            method = children[0]["node"]
            if method.get("kind") == "Crystal::Def":
                return node, method
        pending.extend(child["node"] for child in reversed(children))
    raise CheckError("selected pin AST has no visibility-wrapped Def")


def authenticate_pin_ast_shape(case_id: str, fixture: dict[str, Any], expected_root: str, expected_nodes: int) -> None:
    pin = fixture["pin"]
    ast = pin["ast"]
    nodes = pin_ast_nodes(ast)
    require(len(nodes) == expected_nodes == pin["node_count"], f"pin node count changed: {case_id}")
    require([node.get("id") for node in nodes] == list(range(expected_nodes)), f"pin preorder IDs changed: {case_id}")
    require(ast.get("kind") == expected_root == pin["root_kind"], f"pin root kind changed: {case_id}")
    wrappers = [node for node in nodes if node.get("kind") == "Crystal::VisibilityModifier"]
    methods = [node for node in nodes if node.get("kind") == "Crystal::Def"]
    require(len(methods) == 1, f"pin method count changed: {case_id}")
    method = methods[0]
    if case_id in TARGETS or case_id == "private_class_plain_method_control":
        require(len(wrappers) == 1, f"pin visibility wrapper count changed: {case_id}")
        wrapper, wrapped_method = visibility_def(ast)
        require(wrapped_method is method, f"pin visibility owner changed: {case_id}")
        require(wrapper.get("fields", {}).get("modifier") in {"Private", "Protected"}, f"pin modifier changed: {case_id}")
    else:
        require(not wrappers, f"direct receiver control acquired a visibility wrapper: {case_id}")
    require(method.get("fields", {}).get("visibility") == "Public", f"pin Def visibility changed: {case_id}")
    method_children = method.get("children", [])
    if case_id in RECEIVER_METHODS:
        require(method_children and method_children[0].get("edge") == "receiver", f"pin receiver edge changed: {case_id}")
        receiver = method_children[0]["node"]
        require(receiver.get("kind") == "Crystal::Var" and receiver.get("fields", {}).get("name") == "self", f"pin self receiver changed: {case_id}")
    else:
        require(
            case_id == "private_class_plain_method_control"
            and method.get("fields", {}).get("has_receiver") is False
            and (not method_children or method_children[0].get("edge") != "receiver"),
            f"plain visibility control unexpectedly acquired a receiver: {case_id}",
        )


def load_fixtures(normalizer: Any) -> dict[str, dict[str, Any]]:
    require(FIXTURE_DIR.is_dir() and not FIXTURE_DIR.is_symlink(), "fixture directory is missing or symlinked")
    paths = sorted(FIXTURE_DIR.glob("*.json"))
    require({path.stem for path in paths} == set(FIXTURE_BINDINGS), "fixture inventory differs from the fixed nine-row set")
    require(PROVENANCE.is_file() and not PROVENANCE.is_symlink(), "provenance file is missing or symlinked")
    require(sha256_bytes(PROVENANCE.read_bytes()) == PROVENANCE_SHA256, "provenance bytes changed")
    provenance = load_json(PROVENANCE)
    require(
        provenance.get("profile") == PROFILE
        and provenance.get("fixture_count") == 9
        and provenance.get("pin_node_count") == 70
        and provenance.get("source_bytes") == 639,
        "provenance aggregate contract changed",
    )
    require(
        provenance.get("capture", {}).get("record_sha256") == PIN_RECORD_SHA256
        and provenance.get("capture", {}).get("stdout_sha256") == PIN_STDOUT_SHA256
        and provenance.get("corpus", {}).get("sha256") == PIN_CORPUS_SHA256,
        "provenance no longer names the authenticated pin capture/corpus",
    )
    fixture_inventory = {item["case_id"]: item for item in provenance.get("fixtures", [])}
    require(set(fixture_inventory) == set(FIXTURE_BINDINGS), "provenance fixture roster changed")

    fixtures: dict[str, dict[str, Any]] = {}
    total_nodes = 0
    total_source_bytes = 0
    for case_id, (source_sha, source_bytes, node_count, root_kind, fixture_sha) in FIXTURE_BINDINGS.items():
        path = FIXTURE_DIR / f"{case_id}.json"
        require(path.is_file() and not path.is_symlink(), f"fixture is missing or symlinked: {case_id}")
        fixture_bytes = path.read_bytes()
        require(sha256_bytes(fixture_bytes) == fixture_sha, f"fixture bytes changed: {case_id}")
        fixture = load_json(path)
        source = fixture.get("source")
        require(
            set(fixture) == {"schema", "profile", "source_sha256", "source", "pin"}
            and fixture.get("schema") == 1
            and fixture.get("profile") == PROFILE
            and isinstance(source, str),
            f"fixture envelope changed: {case_id}",
        )
        encoded = source.encode("ascii")
        require(len(encoded) == source_bytes and sha256_bytes(encoded) == source_sha, f"source identity changed: {case_id}")
        require(fixture.get("source_sha256") == source_sha, f"fixture source digest changed: {case_id}")
        pin = fixture.get("pin")
        require(
            isinstance(pin, dict)
            and set(pin) == {"commit", "tree", "compiler_sha256", "parse_mode", "parse_status", "root_kind", "node_count", "ast"}
            and pin.get("commit") == PIN_COMMIT
            and pin.get("tree") == PIN_TREE
            and pin.get("compiler_sha256") == PIN_COMPILER_SHA256
            and pin.get("parse_mode") == "Normal"
            and pin.get("parse_status") == "accepted"
            and pin.get("root_kind") == root_kind
            and pin.get("node_count") == node_count,
            f"pin identity/count changed: {case_id}",
        )
        authenticate_pin_ast_shape(case_id, fixture, root_kind, node_count)
        item = fixture_inventory[case_id]
        require(
            item.get("fixture_sha256") == fixture_sha
            and item.get("source_sha256") == source_sha
            and item.get("source_bytes") == source_bytes
            and item.get("pin_node_count") == node_count
            and item.get("root_kind") == root_kind,
            f"provenance row changed: {case_id}",
        )
        normalizer.validate_fixture_profile(
            PROFILE,
            def_field_schema=DEF_SCHEMA,
            ast_field_schema=AST_SCHEMA,
            property_schema=None,
            visibility_receiver_method_schema=SELECTOR,
        )
        total_nodes += node_count
        total_source_bytes += source_bytes
        fixtures[case_id] = fixture
    require(total_nodes == 70 and total_source_bytes == 639, "fixture aggregate changed")
    return fixtures


def authenticate_pin_capture(fixtures: dict[str, dict[str, Any]], capture_path: Path, corpus_path: Path) -> None:
    require(sha256_bytes(corpus_path.read_bytes()) == PIN_CORPUS_SHA256, "pin corpus bytes differ from authenticated capture")
    require(sha256_bytes(capture_path.read_bytes()) == PIN_STDOUT_SHA256, "pin capture stdout hash differs from authenticated capture")
    raw = load_json(capture_path)
    corpus = load_json(corpus_path)
    require(raw.get("pin_commit") == PIN_COMMIT and raw.get("pin_tree") == PIN_TREE, "pin compiler identity changed")
    corpus_by_id = {row["id"]: row for row in corpus["cases"]}
    raw_by_id = {row["id"]: row for row in raw["cases"]}
    require(set(FIXTURE_BINDINGS) <= set(corpus_by_id) and set(FIXTURE_BINDINGS) <= set(raw_by_id), "pin source roster changed")
    for case_id, fixture in fixtures.items():
        corpus_row = corpus_by_id[case_id]
        raw_row = raw_by_id[case_id]
        require(corpus_row["source"] == fixture["source"], f"corpus source changed: {case_id}")
        require(raw_row["source"] == fixture["source"], f"capture source changed: {case_id}")
        require(raw_row["pin_status"] == "Accepted", f"pin status changed: {case_id}")
        require(raw_row["pin_ast"] == fixture["pin"]["ast"], f"fixture AST differs from raw capture: {case_id}")
        require(raw_row["pin_node_count"] == fixture["pin"]["node_count"], f"capture node count changed: {case_id}")


def _single_candidate(candidate: dict[str, Any], row: dict[str, Any]) -> dict[str, Any]:
    result = copy.deepcopy(candidate)
    isolated = copy.deepcopy(row)
    isolated["name"] = "source-span"
    isolated.pop("id", None)
    result["cases"] = [isolated]
    return result


def _case_id(row: dict[str, Any]) -> str | None:
    value = row.get("id", row.get("name"))
    return value if isinstance(value, str) else None


def _fixture_for_old_selector(fixture: dict[str, Any]) -> dict[str, Any]:
    result = copy.deepcopy(fixture)
    result["profile"] = "source-span"
    return result


def _invoke_compare(
    normalizer: Any,
    candidate: dict[str, Any],
    fixture: dict[str, Any],
    *,
    selector: bool,
) -> dict[str, Any]:
    with tempfile.TemporaryDirectory(prefix="visibility-receiver-method-") as directory:
        candidate_path = Path(directory) / "candidate.json"
        fixture_path = Path(directory) / "fixture.json"
        candidate_path.write_text(json.dumps(candidate), encoding="utf-8")
        fixture_path.write_text(json.dumps(fixture), encoding="utf-8")
        kwargs = {"def_field_schema": DEF_SCHEMA, "ast_field_schema": AST_SCHEMA}
        if selector:
            kwargs["visibility_receiver_method_schema"] = SELECTOR
        return normalizer.compare_files(candidate_path, fixture_path, **kwargs)


def _shift_node_spans(node: dict[str, Any], threshold: int, delta: int) -> None:
    for key in ("span", "name_span", "end_span"):
        value = node.get(key)
        if isinstance(value, list) and len(value) == 2:
            node[key] = [part + delta if part >= threshold else part for part in value]
    for child in node.get("children", []):
        _shift_node_spans(child, threshold, delta)


def _expect_projection_error(
    normalizer: Any,
    candidate: dict[str, Any],
    fixture: dict[str, Any],
    expected_fragment: str,
    label: str,
) -> None:
    try:
        _invoke_compare(normalizer, candidate, fixture, selector=True)
    except normalizer.ProjectionError as error:
        require(expected_fragment in str(error), f"{label} reached {str(error)!r}, expected {expected_fragment!r}")
        return
    raise CheckError(f"{label} unexpectedly projected")


def _source_gap_mutant(
    candidate: dict[str, Any], fixture: dict[str, Any], *, replacement: bytes, delta: int,
) -> tuple[dict[str, Any], dict[str, Any]]:
    mutant_wire = copy.deepcopy(candidate)
    mutant_fixture = copy.deepcopy(fixture)
    row = mutant_wire["cases"][0]
    tree_root = row["tree"]["root"]
    wrapper, _method = _candidate_visibility_def(tree_root)
    wrapper_start, _ = wrapper["span"]
    visibility = wrapper.get("visibility")
    keyword = {"Private": b"private", "Protected": b"protected"}[visibility]
    gap_start = wrapper_start + len(keyword)
    old_gap_end = gap_start + 1
    source = fixture["source"].encode("ascii")
    require(source[gap_start:old_gap_end] == b" ", "chosen source-authentic donor no longer has the measured single-space gap")
    mutant_source = source[:gap_start] + replacement + source[old_gap_end:]
    _shift_node_spans(tree_root, old_gap_end, delta)
    mutant_fixture["source"] = mutant_source.decode("ascii")
    source_digest = sha256_bytes(mutant_source)
    mutant_fixture["source_sha256"] = source_digest
    row["tree"]["source_sha256"] = source_digest
    return mutant_wire, mutant_fixture


def _class_variable_op_assign_mutant(
    candidate: dict[str, Any], fixture: dict[str, Any],
) -> tuple[dict[str, Any], dict[str, Any]]:
    """Rebase a donor body to a synthetic direct ClassVariable OpAssign."""
    mutant_wire = copy.deepcopy(candidate)
    mutant_fixture = copy.deepcopy(fixture)
    row = mutant_wire["cases"][0]
    tree_root = row["tree"]["root"]
    _wrapper, method = _candidate_visibility_def(tree_root)
    body = method["children"][2]
    authored = body["children"][0]
    if authored["kind"] == "Expressions":
        require(len(authored["children"]) == 1, "class-variable guard donor must own one authored expression")
        original = authored["children"][0]
    else:
        original = authored
    old_start, old_end = original["span"]
    source = fixture["source"].encode("ascii")
    require(source[old_start:old_end] == b"value", "class-variable guard donor source changed")
    replacement = b"@@counter += 1"
    delta = len(replacement) - (old_end - old_start)
    mutant_source = source[:old_start] + replacement + source[old_end:]
    _shift_node_spans(tree_root, old_end, delta)

    variable = b"@@counter"
    operator = b"+="
    target_start = old_start
    target_end = target_start + len(variable)
    operator_start = target_end + 1
    value_start = operator_start + len(operator) + 1
    value_end = value_start + 1

    def node(ref: int, kind: str, start: int, end: int, children: list[dict[str, Any]] | None = None, **extra: Any) -> dict[str, Any]:
        return {
            "ref": ref, "kind": kind, "span": [start, end],
            "path_is_absolute": False, "is_struct": False, "is_abstract": False,
            "children": children or [], **extra,
        }

    target = node(0, "ClassVariable", target_start, target_end, name="@@counter", name_span=[target_start, target_end])
    value = node(
        0, "NumberLiteral", value_start, value_end, value="1",
        integer_literal={"kind": "Decimal", "raw_spelling": "1", "value": 1},
    )
    assignment = node(
        0, "OpAssign", target_start, value_end, [target, value],
        name="+", name_span=[operator_start, operator_start + len(operator)],
    )
    expressions = node(0, "Expressions", target_start, value_end, [assignment])
    body["children"] = [expressions]

    digest = sha256_bytes(mutant_source)
    mutant_fixture["source"] = mutant_source.decode("ascii")
    mutant_fixture["source_sha256"] = digest
    row["tree"]["source_sha256"] = digest

    next_ref = 0

    def renumber_postorder(current: dict[str, Any]) -> None:
        nonlocal next_ref
        for child in current.get("children", []):
            renumber_postorder(child)
        current["ref"] = next_ref
        next_ref += 1

    renumber_postorder(tree_root)
    row["tree"]["node_count"] = next_ref
    observed_refs: list[int] = []
    pending_nodes = [tree_root]
    while pending_nodes:
        current = pending_nodes.pop()
        observed_refs.append(current["ref"])
        pending_nodes.extend(current.get("children", []))
    require(
        row["tree"]["node_count"] == len(observed_refs)
        and set(observed_refs) == set(range(next_ref)),
        "ClassVariable OpAssign body mutant must preserve contiguous candidate refs and node_count",
    )
    return mutant_wire, mutant_fixture


def check_synthetic_classvar_fast_path_guard(normalizer: Any) -> None:
    """Pin the helper's body-owner denial before its normal method fallback."""
    source = b"class Box\n  private def self.tick() : Int32\n    @@count += 1\n  end\nend\n"
    modifier_start = source.index(b"private")
    method_start = source.index(b"def", modifier_start)
    receiver_start = source.index(b"self", method_start)
    receiver_end = receiver_start + len(b"self")
    name_start = source.index(b"tick", receiver_end)
    name_end = name_start + len(b"tick")
    assignment_start = source.index(b"@@count")
    target_end = assignment_start + len(b"@@count")
    operator_start = source.index(b"+=", target_end)
    value_start = source.index(b"1", operator_start)
    value_end = value_start + 1
    method_end_start = source.index(b"end\n", value_end)
    method_end = method_end_start + len(b"end")

    def node(ref: int, kind: str, span: tuple[int, int], children: list[dict[str, Any]] | None = None, **extra: Any) -> dict[str, Any]:
        return {
            "ref": ref, "kind": kind, "span": list(span),
            "path_is_absolute": False, "is_struct": False, "is_abstract": False,
            "children": children or [], **extra,
        }

    class_var = node(
        7, "ClassVariable", (assignment_start, target_end),
        name="@@count", name_span=[assignment_start, target_end],
    )
    number = node(8, "NumberLiteral", (value_start, value_end), value="1")
    op_assign = node(
        6, "OpAssign", (assignment_start, value_end), [class_var, number],
        name="+", name_span=[operator_start, operator_start + 2],
    )
    expressions = node(5, "Expressions", (assignment_start, value_end), [op_assign])
    body = node(4, "MethodBody", (assignment_start, value_end), [expressions])
    signature = node(3, "MethodSignature", (receiver_end, assignment_start))
    receiver = node(2, "MethodSelfReceiver", (receiver_start, receiver_end), value="self")
    method = node(
        1, "MethodDef", (method_start, method_end), [receiver, signature, body],
        name="tick", name_span=[name_start, name_end], end_span=[method_end_start, method_end],
    )
    wrapper = node(
        0, "VisibilityModifier", (modifier_start, method_end), [method], visibility="Private",
    )
    projector = normalizer.SourceSpanProjector(
        source,
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
        visibility_receiver_method_schema=SELECTOR,
    )
    try:
        projector.emit(wrapper, context="nominal")
    except normalizer.ProjectionError as error:
        require(
            "visibility-wrapped ClassVariable OpAssign is outside the admitted method-owner corridor" in str(error),
            f"synthetic ClassVariable OpAssign probe reached unrelated guard: {error}",
        )
        return
    raise CheckError("synthetic visibility-wrapped ClassVariable OpAssign bypassed its body-owner denial")


def _candidate_visibility_def(root: dict[str, Any]) -> tuple[dict[str, Any], dict[str, Any]]:
    pending = [root]
    while pending:
        node = pending.pop()
        children = node.get("children", [])
        if node.get("kind") == "VisibilityModifier":
            if len(children) == 1 and children[0].get("kind") == "MethodDef":
                return node, children[0]
        pending.extend(reversed(children))
    raise CheckError("candidate donor has no direct visibility-wrapped MethodDef")


def check_candidate(normalizer: Any, fixtures: dict[str, dict[str, Any]], candidate_path: Path) -> tuple[int, int]:
    candidate = load_json(candidate_path)
    require(candidate.get("schema") == 1 and candidate.get("candidate") == "AdamasV2", "candidate wire envelope changed")
    rows = candidate.get("cases")
    require(isinstance(rows, list) and len(rows) == len(FIXTURE_BINDINGS), "candidate wire must contain exactly nine rows")
    require([_case_id(row) for row in rows] == list(FIXTURE_BINDINGS), "candidate wire row order/IDs changed")
    candidate_rows = dict(zip(FIXTURE_BINDINGS, rows, strict=True))
    for case_id, fixture in fixtures.items():
        row = candidate_rows[case_id]
        require(row.get("status") == "Complete" and isinstance(row.get("tree"), dict), f"candidate is not Complete: {case_id}")
        require(row["tree"].get("source_sha256") == fixture["source_sha256"], f"candidate source identity changed: {case_id}")
        isolated = _single_candidate(candidate, row)
        _invoke_compare(normalizer, isolated, fixture, selector=True)

    # The three already-supported direct/ordinary forms must remain byte-exact
    # when the new selector is omitted. A wrapped receiver must still fail on
    # the historical guard in that omitted-selector context.
    for case_id, fixture in fixtures.items():
        old_fixture = _fixture_for_old_selector(fixture)
        isolated = _single_candidate(candidate, candidate_rows[case_id])
        if case_id in LEGACY_CONTROLS:
            _invoke_compare(normalizer, isolated, old_fixture, selector=False)
        else:
            try:
                _invoke_compare(normalizer, isolated, old_fixture, selector=False)
            except normalizer.ProjectionError as error:
                require(
                    "visibility-wrapped receiver MethodDef is outside this exact SourceSpan grammar" in str(error),
                    f"omitted-selector target {case_id} reached unrelated error: {error}",
                )
            else:
                raise CheckError(f"omitted-selector target unexpectedly projected: {case_id}")

    donor_id = "private_class_self_typed_parameter"
    donor_fixture = fixtures[donor_id]
    donor_wire = _single_candidate(candidate, candidate_rows[donor_id])
    lf_wire, lf_fixture = _source_gap_mutant(donor_wire, donor_fixture, replacement=b"\n ", delta=1)
    _expect_projection_error(
        normalizer, lf_wire, lf_fixture,
        "visibility modifier and def must contain only horizontal whitespace",
        "LF modifier-to-def gap mutant",
    )
    empty_wire, empty_fixture = _source_gap_mutant(donor_wire, donor_fixture, replacement=b"", delta=-1)
    _expect_projection_error(
        normalizer, empty_wire, empty_fixture,
        "visibility modifier must own its exact source token",
        "zero-gap privatedef mutant",
    )

    classvar_wire, classvar_fixture = _class_variable_op_assign_mutant(donor_wire, donor_fixture)
    _expect_projection_error(
        normalizer, classvar_wire, classvar_fixture,
        "visibility-wrapped ClassVariable OpAssign is outside the admitted method-owner corridor",
        "visibility-wrapped ClassVariable OpAssign body mutant",
    )

    empty_self_result_id = "private_class_self_result"
    empty_self_result_fixture = fixtures[empty_self_result_id]
    relocated_point_wire = _single_candidate(candidate, candidate_rows[empty_self_result_id])
    _wrapper, empty_self_result_method = _candidate_visibility_def(
        relocated_point_wire["cases"][0]["tree"]["root"]
    )
    body = empty_self_result_method["children"][2]
    closing_start, closing_end = empty_self_result_method["end_span"]
    body_start, body_end = body["span"]
    require(
        body_start == body_end == closing_start
        and empty_self_result_fixture["source"].encode("ascii")[closing_start:closing_end] == b"end",
        "captured empty Self-result body no longer begins at its authored closing end token",
    )
    relocated_point = closing_start - 1
    require(
        empty_self_result_method["children"][1]["span"][1] <= relocated_point < closing_start
        and relocated_point < len(empty_self_result_fixture["source"].encode("ascii")),
        "relocated empty-body point is not a valid in-method source boundary",
    )
    body["span"] = [relocated_point, relocated_point]
    _expect_projection_error(
        normalizer, relocated_point_wire, empty_self_result_fixture,
        "visibility receiver Self-result empty MethodBody point must coincide with its authored closing end token",
        "relocated empty Self-result body-point mutant",
    )

    wrong_visibility = copy.deepcopy(donor_wire)
    wrapper, _method = _candidate_visibility_def(wrong_visibility["cases"][0]["tree"]["root"])
    wrapper["visibility"] = "Protected"
    _expect_projection_error(
        normalizer, wrong_visibility, donor_fixture,
        "visibility modifier must own its exact source token",
        "source/metadata visibility mismatch",
    )

    root_owner = copy.deepcopy(donor_wire)
    root_wrapper, _method = _candidate_visibility_def(root_owner["cases"][0]["tree"]["root"])
    root_owner["cases"][0]["tree"]["root"] = root_wrapper
    _expect_projection_error(
        normalizer, root_owner, donor_fixture,
        "visibility receiver MethodDef requires a direct nominal declaration owner",
        "root-owner transplant",
    )
    return sum(FIXTURE_BINDINGS[name][2] for name in FIXTURE_BINDINGS), len(rows)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--candidate-wire", type=Path)
    parser.add_argument("--pin-capture", type=Path)
    parser.add_argument("--pin-corpus", type=Path)
    args = parser.parse_args()
    try:
        normalizer = load_normalizer()
        fixtures = load_fixtures(normalizer)
        if args.pin_capture is not None or args.pin_corpus is not None:
            require(args.pin_capture is not None and args.pin_corpus is not None, "--pin-capture and --pin-corpus must be supplied together")
            authenticate_pin_capture(fixtures, args.pin_capture, args.pin_corpus)
        if args.candidate_wire is None:
            check_synthetic_classvar_fast_path_guard(normalizer)
            print(
                "visibility receiver-method fixture preflight passed: "
                "9 exact fixtures; 70 pin nodes; 639 source bytes; "
                "1 synthetic ClassVariable OpAssign fast-path guard; candidate projection unmeasured"
            )
            return 0
        node_count, row_count = check_candidate(normalizer, fixtures, args.candidate_wire)
    except (CheckError, ValueError, KeyError, TypeError) as error:
        print(f"visibility receiver-method projection check failed: {error}")
        return 1
    print(
        "visibility receiver-method projection passed: "
        f"{row_count} candidate rows; {node_count} pin nodes; "
        "9 exact projection pairs; 3 omitted-selector controls; 6 old-guard denials; "
        "6 source/owner/body falsifiers"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
