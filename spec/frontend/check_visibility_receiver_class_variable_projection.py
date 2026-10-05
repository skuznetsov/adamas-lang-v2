#!/usr/bin/env python3
"""Check the captured ClassVariable receiver-method frontier and AST projection.

The 17-row result authenticates production status only for the corpus sources.
Selected AST comparison is limited to the seven measured rows whose Block shape
fits the shared projector. The exact issue_nonce witness remains status/tree
observed and is projection-guard-only because its Block contains two statements.
"""

from __future__ import annotations

import argparse
import copy
import hashlib
import importlib.util
import json
import sys
import tempfile
from pathlib import Path
from typing import Any


CORPUS_SHA256 = "bb8ec59fd83d776f91c7475295a7e986d1ab49dd3ae665c85be19431b64f0988"
PIN_RESULT_SHA256 = "6729bb799b35782019beff5176c5a52c1d8974fa3f2afdf1a832f3bde4dab7f8"
PIN_RECORD_SHA256 = "d2f51271e8a70f2747cc34d8e1f4d2b51514457eb2697c13a36ee07aad071622"
PIN_NODE_TOTAL = 106
FIXTURE_SHA256 = {
    "direct_class_self_call_block_control": "03c96e4ba7b77e6fc9dc2b56646973df9a85c78559c29b8c2900a34f73714436",
    "issue_nonce_exact_visible_receiver_call_block": "52e8266e2eba203e29806d3413f60d93a4678fc4d9b3eb68ee60aa7314390010",
    "issue_nonce_minimal_visible_receiver_call_block": "467f0539fdab02e9904edb9b73b0607c6f42bb061af138dbf2d3fcadad4ded27",
    "private_class_call_block_local_rhs_classvar_opassign": "e1b151fc5afc166c6e01713db6f802e98fed5f470d2adc05fd975cfa473bd798",
    "private_class_direct_method_classvar_opassign": "351536d7831d2b0240e3ca8df945a40117cdbd4f46ad609c91e25029bb2a0f01",
    "private_class_direct_method_local_rhs_classvar_opassign": "80cffd02463158287a62781f870c430346d8b60a3e458e989e64bf1f0e0e593a",
    "protected_class_nested_call_blocks_classvar_opassign": "ec9ba31ffdb4e86c25d9fd73776300cd14d4da8b28528ea1859d5dfb5e17fbf5",
    "protected_module_call_block_classvar_opassign": "05c0856a8bf2b022508abb7667a3d404c646fe9b9c7fff67144fde05e35999f8",
}
CANDIDATE_RESULT_SHA256 = "4291a79326cf20206fd3a48764a641e0e20d77d48c002debd9c351154a765173"
CANDIDATE_RECORD_SHA256 = "a64160cf1b4af90d5de58329da02233e43b1f9de8a0d19eb6967732843070e1e"
PIN_COMMIT = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
PIN_TREE = "730a7bb495489de56f9d9681e2f6fbcf86d64794"
PIN_COMPILER_SHA256 = "a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6"
PIN_PARSER_SHA256 = "547b3bf3e290716bd69938572bf02ad1534b4e2bd28701570fd0e547f5bde0b8"
PIN_AST_SHA256 = "4d66c0ea89fed790eae6955a810633c446ab9fc3a5e277785b6a83ee6582a912"
CANDIDATE_PROFILE = "visibility-receiver-class-variable-candidate-capture-v1"
CLOSURE = {
    "profile": "visibility-receiver-class-variable-source-v1",
    "manifest_sha256": "5ad7deccb38afc44451aea1f75cfe82fd7167e0d5c5f00e0c3edc0de5ad7b815",
    "closure_sha256": "0cecb4b926e41d3c28a7121c16b0d8eef36b0e478a54f50e2e402e9f183ef475",
    "source_unit_count": 59,
}
ISSUE_NONCE = "issue_nonce_exact_visible_receiver_call_block"
NODE_REF = "node_ref_full_source_status"

# These seven selected Pin fixtures are eligible for exact candidate/Pin AST
# comparison. The exact issue_nonce witness is deliberately excluded below.
ELIGIBLE_AST_IDS = {
    "issue_nonce_minimal_visible_receiver_call_block",
    "private_class_direct_method_classvar_opassign",
    "private_class_direct_method_local_rhs_classvar_opassign",
    "protected_module_call_block_classvar_opassign",
    "private_class_call_block_local_rhs_classvar_opassign",
    "protected_class_nested_call_blocks_classvar_opassign",
    "direct_class_self_call_block_control",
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
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        raise CheckError(f"cannot read JSON {path}: {error}") from error


def tree_node_count(node: Any) -> int:
    require(isinstance(node, dict), "Pin/candidate AST node is not an object")
    children = node.get("children")
    require(isinstance(children, list), "AST node children are not an array")
    return 1 + sum(tree_node_count(child["node"]) for child in children)


def raw_node_count(node: Any) -> int:
    require(isinstance(node, dict), "candidate raw node is not an object")
    children = node.get("children")
    require(isinstance(children, list), "candidate raw node children are not an array")
    return 1 + sum(raw_node_count(child) for child in children)


def walk_raw(node: dict[str, Any]):
    yield node
    for child in node.get("children", []):
        yield from walk_raw(child)


def selected_fixture_id_set(corpus: dict[str, Any]) -> set[str]:
    return {row["id"] for row in corpus["cases"] if row.get("ast_capture") is True}


def fixture_name(case_id: str) -> str:
    return case_id + ".json"


def load_projector(normalizer_path: Path):
    spec = importlib.util.spec_from_file_location("_visibility_classvar_source_span_normalizer", normalizer_path)
    if spec is None or spec.loader is None:
        raise CheckError(f"cannot load projector module {normalizer_path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    try:
        spec.loader.exec_module(module)
    except Exception as error:
        sys.modules.pop(spec.name, None)
        raise CheckError(f"cannot initialize projector module: {error}") from error
    return module


def candidate_wire(tree: dict[str, Any]) -> dict[str, Any]:
    return {
        "schema": 1,
        "candidate": "AdamasV2",
        "cases": [{"name": "source-span", "status": "Complete", "tree": tree}],
    }


def projection_error(
    module: Any,
    tree: dict[str, Any],
    fixture_path: Path,
    *,
    schema: str = "visibility-receiver-class-variable-v1",
    fixture_profile: str = "visibility-receiver-class-variable-full-ast-v1",
    expected_fragment: str,
) -> str:
    fixture = read_json(fixture_path)
    fixture["profile"] = fixture_profile
    with tempfile.TemporaryDirectory(prefix="visibility-classvar-check-") as tmp:
        tmp_path = Path(tmp)
        candidate_path = tmp_path / "candidate.json"
        local_fixture = tmp_path / "fixture.json"
        candidate_path.write_text(json.dumps(candidate_wire(tree)), encoding="utf-8")
        local_fixture.write_text(json.dumps(fixture), encoding="utf-8")
        try:
            module.compare_files(
                candidate_path,
                local_fixture,
                def_field_schema="call-block-full-ast-v1",
                ast_field_schema="generic-types-v2",
                visibility_receiver_class_variable_schema=(
                    schema if schema == "visibility-receiver-class-variable-v1" else None
                ),
                visibility_receiver_method_schema=(
                    schema if schema == "visibility-receiver-method-v1" else None
                ),
            )
        except module.ProjectionError as error:
            rendered = str(error)
            require(expected_fragment in rendered,
                    f"falsifier rejected for a different reason: expected {expected_fragment!r}, got {rendered!r}")
            return rendered
        raise CheckError(f"falsifier unexpectedly projected: {expected_fragment}")


def direct_projection_error(
    module: Any,
    tree: dict[str, Any],
    fixture_path: Path,
    *,
    source_override: bytes | None = None,
    expected_fragment: str,
) -> str:
    """Exercise the selected projector before fixture-Pin AST validation."""
    fixture = read_json(fixture_path)
    projector = module.SourceSpanProjector(
        source_override if source_override is not None else fixture["source"].encode("utf-8"),
        def_field_schema="call-block-full-ast-v1",
        ast_field_schema="generic-types-v2",
        visibility_receiver_class_variable_schema="visibility-receiver-class-variable-v1",
    )
    try:
        projector.project(tree["root"])
    except module.ProjectionError as error:
        rendered = str(error)
        require(expected_fragment in rendered,
                f"direct projection rejected for a different reason: expected {expected_fragment!r}, got {rendered!r}")
        return rendered
    raise CheckError(f"direct projection unexpectedly accepted: {expected_fragment}")


def find_one(nodes: list[dict[str, Any]], predicate, label: str) -> dict[str, Any]:
    matches = [node for root in nodes for node in walk_raw(root) if predicate(node)]
    require(len(matches) == 1, f"expected one {label}, found {len(matches)}")
    return matches[0]


def run_identity_attack(module_path: Path) -> None:
    spec = importlib.util.spec_from_file_location("_visibility_classvar_owner_projection", module_path)
    require(spec is not None and spec.loader is not None, "cannot load owner certificate module")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    method = {"ref": 7, "children": []}
    wrapper = {"ref": 3, "children": [method]}
    cert = module._VisibilityClassVariableOwnerCertificate(wrapper, method, 3, 7)
    require(cert.authenticates_method(method), "certificate rejected its exact wrapper/method objects")
    require(not cert.authenticates_method(dict(method)), "certificate accepted a cloned unrelated MethodDef")
    require(not cert.authenticates_method({"ref": 8, "children": []}), "certificate accepted a different method ref")
    wrapper["children"] = [dict(method)]
    require(not cert.authenticates_method(method), "certificate accepted a method detached from its wrapper")


def make_call_argument_attack(
    tree: dict[str, Any], source: bytes,
) -> tuple[dict[str, Any], bytes]:
    attacked = copy.deepcopy(tree)
    op_assign = find_one([attacked["root"]], lambda node: node.get("kind") == "OpAssign", "argument OpAssign")
    body = find_one([attacked["root"]], lambda node: node.get("kind") == "MethodBody", "argument MethodBody")
    old_start, old_end = op_assign["span"]
    require(source[old_start:old_end] == b"@@counter += 1_u64", "call-argument source base is not the measured direct statement")
    prefix = b"consume("
    suffix = b")"
    delta = len(prefix) + len(suffix)
    mutated_source = source[:old_start] + prefix + source[old_start:old_end] + suffix + source[old_end:]
    shifted_subtree = {id(node) for node in walk_raw(op_assign)}
    for node in walk_raw(attacked["root"]):
        for field in ("span", "name_span", "end_span"):
            anchor = node.get(field)
            if not isinstance(anchor, list):
                continue
            start, end = anchor
            if id(node) in shifted_subtree:
                node[field] = [start + len(prefix), end + len(prefix)]
            elif start >= old_end:
                node[field] = [start + delta, end + delta]
            elif end >= old_end:
                node[field] = [start, end + delta]
    next_ref = max(node.get("ref", -1) for node in walk_raw(attacked["root"])) + 1
    call = {
        "ref": next_ref,
        "kind": "Call",
        "name": "consume",
        "call_form": "ImplicitArguments",
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "span": [old_start, old_end + delta],
        "name_span": [old_start, old_start + len(b"consume")],
        "children": [op_assign],
    }
    body["children"] = [call]
    attacked["node_count"] = raw_node_count(attacked["root"])
    refs = [node.get("ref") for node in walk_raw(attacked["root"])]
    require(all(type(ref) is int for ref in refs) and len(refs) == len(set(refs)),
            "call-argument mutation produced invalid or duplicate AST refs")
    method = find_one([attacked["root"]], lambda node: node.get("kind") == "MethodDef", "argument MethodDef")
    root = attacked["root"]
    require(mutated_source[call["name_span"][0]:call["name_span"][1]] == b"consume" and
            mutated_source[call["span"][0]:call["span"][1]] == b"consume(@@counter += 1_u64)",
            "call-argument AST anchors do not own the mutated source expression")
    require(mutated_source[method["end_span"][0]:method["end_span"][1]] == b"end" and
            mutated_source[root["end_span"][0]:root["end_span"][1]] == b"end",
            "call-argument mutation left a method/class end anchor stale")
    return attacked, mutated_source


def make_private_sibling_attack(
    tree: dict[str, Any], source: bytes,
) -> tuple[dict[str, Any], bytes]:
    attacked = copy.deepcopy(tree)
    insertion = source.rfind(b"end\n")
    require(insertion >= 0, "cannot locate closing nominal end in source-backed sibling base")
    sibling_text = b"  private def plain : UInt64\n    @@counter += 1_u64\n  end\n"
    mutated_source = source[:insertion] + sibling_text + source[insertion:]
    root = attacked["root"]
    nominal_body = next(child for child in root["children"] if child.get("kind") == "NominalBody")
    first_wrapper = nominal_body["children"][0]
    sibling_wrapper = copy.deepcopy(first_wrapper)
    sibling_method = sibling_wrapper["children"][0]
    require([child.get("kind") for child in sibling_method["children"]] == [
        "MethodSelfReceiver", "MethodSignature", "MethodBody",
    ], "sibling source base is not the measured wrapped-self method")
    sibling_method["children"].pop(0)
    sibling_method["name"] = "plain"
    body = sibling_method["children"][1]
    body_start = mutated_source.index(b"@@counter", insertion)
    shift = body_start - body["span"][0]
    for node in walk_raw(sibling_wrapper):
        if "span" in node:
            node["span"] = [node["span"][0] + shift, node["span"][1] + shift]
        if "name_span" in node:
            node["name_span"] = [node["name_span"][0] + shift, node["name_span"][1] + shift]

    wrapper_start = mutated_source.index(b"private def plain", insertion)
    method_start = mutated_source.index(b"def plain", wrapper_start)
    method_name_start = mutated_source.index(b"plain", method_start)
    method_end_pattern = mutated_source.rfind(b"  end\nend\n")
    require(method_end_pattern >= insertion, "cannot locate receiver-free sibling end")
    method_end = method_end_pattern + len(b"  end")
    sibling_wrapper["span"] = [wrapper_start, method_end]
    sibling_method["span"] = [method_start, method_end]
    sibling_method["name_span"] = [method_name_start, method_name_start + len(b"plain")]
    sibling_method["end_span"] = [method_end - len(b"end"), method_end]

    next_ref = max(node.get("ref", -1) for node in walk_raw(root)) + 1
    for node in walk_raw(sibling_wrapper):
        node["ref"] = next_ref
        next_ref += 1
    nominal_body["children"].append(sibling_wrapper)
    nominal_body["span"][1] += len(sibling_text)
    root["span"][1] += len(sibling_text)
    root["end_span"] = [root["end_span"][0] + len(sibling_text), root["end_span"][1] + len(sibling_text)]
    attacked["node_count"] = raw_node_count(root)
    refs = [node.get("ref") for node in walk_raw(root)]
    require(all(type(ref) is int for ref in refs) and len(refs) == len(set(refs)),
            "private-sibling mutation produced invalid or duplicate AST refs")
    sibling_body = sibling_method["children"][1]
    sibling_op = find_one([sibling_body], lambda node: node.get("kind") == "OpAssign", "sibling OpAssign")
    require(mutated_source[sibling_method["name_span"][0]:sibling_method["name_span"][1]] == b"plain" and
            mutated_source[sibling_op["span"][0]:sibling_op["span"][1]] == b"@@counter += 1_u64" and
            mutated_source[sibling_method["end_span"][0]:sibling_method["end_span"][1]] == b"end" and
            mutated_source[root["end_span"][0]:root["end_span"][1]] == b"end",
            "private-sibling AST anchors do not own the inserted source tokens")
    return attacked, mutated_source


def run_projector_falsifiers(
    module: Any,
    projection_module_path: Path,
    fixture_paths: dict[str, Path],
    candidate_trees: dict[str, dict[str, Any]],
) -> int:
    # Legacy visibility-receiver-method-v1 must keep its direct ClassVariable
    # body denial even when given a Complete candidate tree from the new profile.
    source_id = "private_class_direct_method_classvar_opassign"
    tree = candidate_trees[source_id]
    projection_error(
        module, tree, fixture_paths[source_id],
        schema="visibility-receiver-method-v1",
        fixture_profile="visibility-receiver-method-full-ast-v1",
        expected_fragment="visibility-wrapped ClassVariable OpAssign is outside the admitted method-owner corridor",
    )

    # The new selector validates the wrapped receiver leaf before entering the
    # direct-ClassVariable body corridor.
    wrong_receiver = copy.deepcopy(tree)
    receiver = find_one([wrong_receiver["root"]], lambda node: node.get("kind") == "MethodSelfReceiver", "self receiver")
    receiver["value"] = "other"
    projection_error(
        module, wrong_receiver, fixture_paths[source_id],
        expected_fragment="visibility-wrapped receiver must be the exact self leaf",
    )

    # Removing the receiver takes the existing generic visibility path, which
    # preserves the ordinary-private ClassVariable body denial.
    receiver_free = copy.deepcopy(tree)
    method = find_one([receiver_free["root"]], lambda node: node.get("kind") == "MethodDef", "wrapped MethodDef")
    method["children"].pop(0)
    projection_error(
        module, receiver_free, fixture_paths[source_id],
        expected_fragment="visibility-wrapped ClassVariable OpAssign is outside the admitted method-owner corridor",
    )

    # Exactly one local RHS layer is permitted: Var = ClassVariable OpAssign.
    rhs_id = "private_class_direct_method_local_rhs_classvar_opassign"
    rhs_tree = copy.deepcopy(candidate_trees[rhs_id])
    op_assign = find_one([rhs_tree["root"]], lambda node: node.get("kind") == "OpAssign", "local-RHS OpAssign")
    op_assign["kind"] = "Assign"
    projection_error(
        module, rhs_tree, fixture_paths[rhs_id],
        expected_fragment="visible ClassVariable local RHS requires exactly one Var = ClassVariable OpAssign layer",
    )

    # The measured operator is += and its name_span must own the exact source token.
    wrong_operator_span = copy.deepcopy(tree)
    op_assign = find_one([wrong_operator_span["root"]], lambda node: node.get("kind") == "OpAssign", "direct OpAssign")
    op_assign["name_span"][0] += 1
    projection_error(
        module, wrong_operator_span, fixture_paths[source_id],
        expected_fragment="ClassVariable OpAssign operator is outside its target/value gap",
    )

    # Mutate the source token itself under the captured AST's exact operator
    # span. The AST continues to name +=, while the supplied bytes now contain -=.
    source = read_json(fixture_paths[source_id])["source"].encode("ascii")
    source_op = find_one([tree["root"]], lambda node: node.get("kind") == "OpAssign", "source-backed OpAssign")
    operator_start, operator_end = source_op["name_span"]
    require(source[operator_start:operator_end] == b"+=", "captured operator span does not own the original += token")
    mutated_source = source[:operator_start] + b"-=" + source[operator_end:]
    require(mutated_source[operator_start:operator_end] == b"-=", "operator source mutation did not replace the anchored token")
    require(sha256(mutated_source) != sha256(source), "operator source mutation left source bytes unchanged")
    direct_projection_error(
        module, tree, fixture_paths[source_id], source_override=mutated_source,
        expected_fragment="ClassVariable OpAssign operator anchor does not own its exact token",
    )

    wrong_operator = copy.deepcopy(tree)
    op_assign = find_one([wrong_operator["root"]], lambda node: node.get("kind") == "OpAssign", "direct OpAssign")
    op_assign["name"] = "-"
    projection_error(
        module, wrong_operator, fixture_paths[source_id],
        expected_fragment="visible ClassVariable OpAssign requires the measured += NumberLiteral form",
    )

    # A call argument is expression context, not a granted method-body statement.
    argument_tree, argument_source = make_call_argument_attack(tree, source)
    direct_projection_error(
        module, argument_tree, fixture_paths[source_id], source_override=argument_source,
        expected_fragment="ClassVariable statement context requires the exact active visible-self owner and admitted node kind",
    )

    # A source-backed ordinary private sibling next to a valid wrapped-self
    # method remains outside the admitted ClassVariable owner corridor. This
    # checks the ordinary-private denial, not full owner-certificate validation.
    sibling_tree, sibling_source = make_private_sibling_attack(tree, source)
    direct_projection_error(
        module, sibling_tree, fixture_paths[source_id], source_override=sibling_source,
        expected_fragment="visibility-wrapped ClassVariable OpAssign is outside the admitted method-owner corridor",
    )

    # Preserve the exact CallWithBlock shape guard: its Block must have one
    # direct body child. This check fires before _validate_block's later
    # one-statement body validator, so assert the generic exact-shape error.
    block_id = "protected_module_call_block_classvar_opassign"
    block_tree = copy.deepcopy(candidate_trees[block_id])
    block = find_one([block_tree["root"]], lambda node: node.get("kind") == "Block", "CallWithBlock Block")
    original = block["children"][0]
    block["children"] = [original, copy.deepcopy(original)]
    projection_error(
        module, block_tree, fixture_paths[block_id],
        expected_fragment="CallWithBlock requires the exact measured receiver Call and Block children",
    )
    run_identity_attack(projection_module_path)
    return 10


def verify(args: argparse.Namespace) -> tuple[int, int, int]:
    corpus_bytes = args.corpus.read_bytes()
    require(sha256(corpus_bytes) == CORPUS_SHA256, "Pin corpus digest differs from the approved 17-row capture")
    pin_bytes = args.pin_result.read_bytes()
    require(sha256(pin_bytes) == PIN_RESULT_SHA256, "Pin result digest differs from the approved capture")
    pin_record_bytes = args.pin_record.read_bytes()
    require(sha256(pin_record_bytes) == PIN_RECORD_SHA256, "Pin capture record digest differs from the approved capture")
    corpus = json.loads(corpus_bytes)
    pin = json.loads(pin_bytes)
    pin_record = json.loads(pin_record_bytes)
    candidate = read_json(args.candidate)
    candidate_bytes = args.candidate.read_bytes()
    require(sha256(candidate_bytes) == CANDIDATE_RESULT_SHA256,
            "candidate result digest differs from the approved capture")
    candidate_record_bytes = args.candidate_record.read_bytes()
    require(sha256(candidate_record_bytes) == CANDIDATE_RECORD_SHA256,
            "candidate capture record digest differs from the approved capture")
    candidate_record = json.loads(candidate_record_bytes)

    require(corpus.get("case_count") == 17 and len(corpus.get("cases", [])) == 17, "Pin corpus is not the exact 17-row set")
    require(corpus.get("ast_case_count") == 8 and corpus.get("aggregate_source_bytes") == 4040,
            "Pin corpus AST/source caps changed")
    require(pin.get("profile") == "visibility-receiver-classvar-pin-full-ast-v1", "unexpected Pin result profile")
    require(pin.get("parse_mode") == "Normal" and pin.get("pin_commit") == PIN_COMMIT and pin.get("pin_tree") == PIN_TREE,
            "Pin result commit/tree/mode differs from the approved oracle")
    require(pin.get("corpus_sha256") == CORPUS_SHA256 and pin.get("case_count") == 17 and
            pin.get("ast_selector_count") == 8 and len(pin.get("cases", [])) == 17,
            "Pin result identity or row counts differ from the approved capture")
    pin_lineage = pin_record.get("preflight", {}).get("pin", {})
    require(pin_record.get("profile") == "visibility-receiver-classvar-pin-capture-record-v1" and
            pin_record.get("state") == "completed" and pin_record.get("status") == "completed" and
            pin_record.get("result_sha256") == PIN_RESULT_SHA256 and
            pin_lineage.get("commit") == PIN_COMMIT and pin_lineage.get("tree") == PIN_TREE and
            pin_lineage.get("compiler", {}).get("sha256") == PIN_COMPILER_SHA256 and
            pin_lineage.get("parser_source", {}).get("sha256") == PIN_PARSER_SHA256 and
            pin_lineage.get("ast_source", {}).get("sha256") == PIN_AST_SHA256,
            "Pin record result or compiler/parser/AST lineage differs from the approved capture")
    candidate_pin_capture = candidate_record.get("preflight_after", {}).get("pin", {}).get("capture", {})
    candidate_source_closure = candidate_record.get("preflight_after", {}).get("source_closure", {})
    require(candidate_record.get("profile") == "visibility-receiver-class-variable-candidate-capture-record-v1" and
            candidate_record.get("state") == "completed" and candidate_record.get("status") == "completed" and
            candidate_record.get("exit_code") == 0 and
            candidate_record.get("result_sha256") == CANDIDATE_RESULT_SHA256 and
            candidate_pin_capture.get("record", {}).get("sha256") == PIN_RECORD_SHA256 and
            candidate_pin_capture.get("result", {}).get("sha256") == PIN_RESULT_SHA256 and
            candidate_pin_capture.get("accepted_rows") == 17 and
            candidate_pin_capture.get("status_rows") == 17 and
            candidate_pin_capture.get("selected_pin_ast_rows") == 8 and
            candidate_pin_capture.get("selected_pin_ast_nodes") == PIN_NODE_TOTAL and
            candidate_source_closure.get("manifest_sha256") == CLOSURE["manifest_sha256"] and
            candidate_source_closure.get("closure_sha256") == CLOSURE["closure_sha256"] and
            candidate_source_closure.get("member_count") == CLOSURE["source_unit_count"],
            "candidate record does not authenticate the approved result bytes")
    require(candidate.get("schema") == 1 and candidate.get("profile") == CANDIDATE_PROFILE and
            candidate.get("candidate") == "AdamasV2" and candidate.get("source_closure") == CLOSURE and
            candidate.get("corpus_sha256") == CORPUS_SHA256 and candidate.get("case_count") == 17 and
            candidate.get("ast_selector_count") == 8 and len(candidate.get("cases", [])) == 17,
            "candidate envelope/profile/source-closure identity or row counts changed")

    corpus_rows = corpus["cases"]
    pin_rows = pin["cases"]
    candidate_rows = candidate["cases"]
    case_ids = [row.get("id") for row in corpus_rows]
    require(len(set(case_ids)) == 17, "Pin corpus case ids are not unique")
    require([row.get("id") for row in pin_rows] == case_ids, "Pin result rows differ in order or identity from corpus")
    require([row.get("id") for row in candidate_rows] == case_ids, "candidate rows differ in order or identity from corpus")
    selected_ids = selected_fixture_id_set(corpus)
    require(len(selected_ids) == 8 and ISSUE_NONCE in selected_ids and ELIGIBLE_AST_IDS <= selected_ids,
            "Pin AST selector set changed")
    require(selected_ids - {ISSUE_NONCE} == ELIGIBLE_AST_IDS,
            "eligible AST comparison set changed")

    pin_by_id = {row["id"]: row for row in pin_rows}
    fixture_paths: dict[str, Path] = {}
    fixture_ast_nodes = 0
    for case in corpus_rows:
        case_id = case["id"]
        source = case.get("source")
        require(isinstance(source, str), f"{case_id}: corpus source is missing")
        source_bytes = source.encode("ascii")
        require(len(source_bytes) == case.get("source_bytes") and sha256(source_bytes) == case.get("source_sha256"),
                f"{case_id}: source bytes or digest differ from corpus")
        pin_row = pin_by_id[case_id]
        require(pin_row.get("source_sha256") == case["source_sha256"] and
                pin_row.get("source_bytes") == case["source_bytes"] and pin_row.get("pin_status") == "Accepted",
                f"{case_id}: upstream Pin source/status differs from corpus")
        if case_id == NODE_REF:
            require(source_bytes[770:772] == b"+=", "NodeRef operator anchor [770,772) no longer owns +=")
            require(case["source_bytes"] == 2435 and case["source_sha256"] == "82096e23a9b2ad396467ef1a5953e2e4d1f14ef6a36c19146f146b3d689b8fa8",
                    "NodeRef exact live source identity changed")
        if case_id in selected_ids:
            require(pin_row.get("pin_root_kind") == pin_row["pin_ast"].get("kind"),
                    f"{case_id}: Pin root kind is inconsistent")
            require(tree_node_count(pin_row["pin_ast"]) == pin_row.get("pin_node_count"),
                    f"{case_id}: Pin AST node count is inconsistent")
            require(pin_row["pin_node_count"] > 0, f"{case_id}: selected Pin AST is empty")
            fixture_path = args.fixture_dir / fixture_name(case_id)
            fixture_bytes = fixture_path.read_bytes()
            require(sha256(fixture_bytes) == FIXTURE_SHA256.get(case_id),
                    f"{case_id}: fixture file digest differs from its approved Pin artifact")
            fixture = read_json(fixture_path)
            fixture_source = fixture.get("source", "").encode("ascii")
            require(fixture.get("profile") == "visibility-receiver-class-variable-full-ast-v1" and
                    fixture.get("source_sha256") == case["source_sha256"] and
                    fixture_source == source_bytes and fixture.get("pin", {}).get("ast") == pin_row["pin_ast"] and
                    fixture.get("pin", {}).get("node_count") == pin_row["pin_node_count"] and
                    fixture.get("pin", {}).get("commit") == PIN_COMMIT and
                    fixture.get("pin", {}).get("tree") == PIN_TREE and
                    fixture.get("pin", {}).get("compiler_sha256") == PIN_COMPILER_SHA256 and
                    fixture.get("pin", {}).get("parse_mode") == "Normal" and
                    fixture.get("pin", {}).get("parse_status") == "accepted",
                    f"{case_id}: fixture does not exactly bind the approved Pin AST/source provenance")
            fixture_paths[case_id] = fixture_path
            fixture_ast_nodes += pin_row["pin_node_count"]
        else:
            require("pin_ast" not in pin_row, f"{case_id}: nonselected Pin row unexpectedly carries an AST")
    require(set(fixture_paths) == set(FIXTURE_SHA256) and fixture_ast_nodes == PIN_NODE_TOTAL,
            f"Pin fixture set or selected AST node total changed ({fixture_ast_nodes})")

    # Check the recorded parser frontier separately from selected AST parity.
    candidate_by_id = {row["id"]: row for row in candidate_rows}
    positive_ids = ELIGIBLE_AST_IDS | {NODE_REF}
    candidate_status_counts = {status: 0 for status in ("Complete", "Unsupported", "Rejected")}
    for case in corpus_rows:
        case_id = case["id"]
        row = candidate_by_id[case_id]
        require(set(row) == {"id", "source_sha256", "source_bytes", "candidate_status", "diagnostic", "candidate_ast"},
                f"{case_id}: candidate row wire keys changed")
        require(row.get("source_sha256") == case["source_sha256"] and row.get("source_bytes") == case["source_bytes"],
                f"{case_id}: candidate source identity differs from corpus")
        status = row.get("candidate_status")
        require(status in {"Complete", "Unsupported", "Rejected"}, f"{case_id}: invalid candidate status {status!r}")
        candidate_status_counts[status] += 1
        diagnostic = row.get("diagnostic")
        selected = case_id in selected_ids
        candidate_ast = row.get("candidate_ast")
        if status == "Complete":
            require(diagnostic is None, f"{case_id}: Complete row unexpectedly carries a diagnostic")
            require((candidate_ast is not None) == selected,
                    f"{case_id}: candidate AST selection differs from the frozen 8-row selector")
            if selected:
                require(isinstance(candidate_ast, dict) and candidate_ast.get("source_sha256") == case["source_sha256"] and
                        isinstance(candidate_ast.get("root"), dict) and
                        type(candidate_ast.get("node_count")) is int and
                        raw_node_count(candidate_ast["root"]) == candidate_ast.get("node_count"),
                        f"{case_id}: selected candidate AST has invalid source or node accounting")
        else:
            require(candidate_ast is None, f"{case_id}: non-Complete row carries a candidate AST")
            require(isinstance(diagnostic, dict) and set(diagnostic) == {"code", "message", "range"},
                    f"{case_id}: non-Complete row lacks the exact diagnostic shape")
            require(isinstance(diagnostic.get("code"), str) and isinstance(diagnostic.get("message"), str),
                    f"{case_id}: diagnostic code/message are not strings")
            span = diagnostic.get("range")
            require(isinstance(span, dict) and set(span) == {"start_byte", "end_byte"} and
                    type(span.get("start_byte")) is int and type(span.get("end_byte")) is int and
                    0 <= span["start_byte"] <= span["end_byte"] <= case["source_bytes"],
                    f"{case_id}: diagnostic span is outside its exact source bytes")
        if case_id in positive_ids:
            require(status == "Complete", f"{case_id}: required parser frontier did not reach Complete ({status})")
        elif case_id not in {ISSUE_NONCE}:
            # The argument, IVar, body-self, top-level, and wrong-receiver
            # fences remain status-only corpus boundaries; no new AST parity
            # claim is made for these nonselected rows.
            require(status != "Complete", f"{case_id}: protected unsupported owner/body boundary became Complete")
    require(candidate_status_counts == {"Complete": 9, "Unsupported": 8, "Rejected": 0},
            f"candidate status census changed: {candidate_status_counts}")

    normalizer = load_projector(args.normalizer)
    trees = {case_id: candidate_by_id[case_id]["candidate_ast"] for case_id in selected_ids
             if candidate_by_id[case_id]["candidate_status"] == "Complete"}
    pair_nodes = 0
    for case_id in sorted(ELIGIBLE_AST_IDS):
        require(case_id in trees, f"{case_id}: eligible selected candidate tree is unavailable")
        tree = trees[case_id]
        with tempfile.TemporaryDirectory(prefix="visibility-classvar-pair-") as tmp:
            candidate_path = Path(tmp) / "candidate.json"
            candidate_path.write_text(json.dumps(candidate_wire(tree)), encoding="utf-8")
            result = normalizer.compare_files(
                candidate_path,
                fixture_paths[case_id],
                def_field_schema="call-block-full-ast-v1",
                ast_field_schema="generic-types-v2",
                visibility_receiver_class_variable_schema="visibility-receiver-class-variable-v1",
            )
        pin_row = pin_by_id[case_id]
        pair_nodes += pin_row["pin_node_count"]
        require(result["projected_node_count"] == pin_row["pin_node_count"],
                f"{case_id}: projected AST node count differs from Pin")
    require(pair_nodes == 84, f"eligible comparison node total changed: {pair_nodes}")

    guard_only = candidate_by_id[ISSUE_NONCE]
    if guard_only["candidate_status"] == "Complete":
        exact_tree = guard_only["candidate_ast"]["root"]
        blocks = [node for node in walk_raw(exact_tree) if node.get("kind") == "Block"]
        require(len(blocks) == 1 and len(blocks[0].get("children", [])) == 2,
                "Complete issue_nonce witness lost its measured two-statement Block shape")
        require([child.get("kind") for child in blocks[0]["children"]] == ["If", "OpAssign"],
                "Complete issue_nonce witness did not retain its measured two-statement Block")
        direct_projection_error(
            normalizer, guard_only["candidate_ast"], fixture_paths[ISSUE_NONCE],
            expected_fragment="CallWithBlock requires the exact measured receiver Call and Block children",
        )

    attack_count = run_projector_falsifiers(
        normalizer,
        args.normalizer.with_name("visibility_receiver_method_projection.py"),
        fixture_paths,
        trees,
    )
    return pair_nodes, len(ELIGIBLE_AST_IDS), attack_count


def find_repo_root(start: Path) -> Path:
    for parent in (start, *start.parents):
        if (parent / "src" / "adamas_v2.cr").is_file():
            return parent
    raise CheckError("cannot locate AdamasV2 repository root")


def defaults() -> dict[str, Path]:
    root = find_repo_root(Path(__file__).resolve())
    prep = root / ".cache/oracle/verification/visibility-receiver-class-variable-design/preparation"
    return {
        "candidate": prep / "candidate-capture-v1/runs/visibility-receiver-classvar-candidate-20261005-01/candidate.result.json",
        "candidate_record": prep / "candidate-capture-v1/runs/visibility-receiver-classvar-candidate-20261005-01/record.json",
        "corpus": prep / "research/pin-corpus.proposed.json",
        "pin_result": prep / "pin-capture-v1/runs/visibility-receiver-classvar-pin-20261005-01/pin.result.json",
        "pin_record": prep / "pin-capture-v1/runs/visibility-receiver-classvar-pin-20261005-01/record.json",
        "fixture_dir": root / "spec/frontend/fixtures/parser_source_span_visibility_receiver_class_variable_v1",
        "normalizer": root / "tools/candidate/source_span_pin_normalizer.py",
    }


def main() -> int:
    paths = defaults()
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--candidate", type=Path, default=paths["candidate"])
    parser.add_argument("--candidate-record", type=Path, default=paths["candidate_record"])
    parser.add_argument("--corpus", type=Path, default=paths["corpus"])
    parser.add_argument("--pin-result", type=Path, default=paths["pin_result"])
    parser.add_argument("--pin-record", type=Path, default=paths["pin_record"])
    parser.add_argument("--fixture-dir", type=Path, default=paths["fixture_dir"])
    parser.add_argument("--normalizer", type=Path, default=paths["normalizer"])
    args = parser.parse_args()
    try:
        pair_nodes, pair_count, attack_count = verify(args)
    except (CheckError, OSError, KeyError, TypeError, ValueError) as error:
        print(f"visibility-receiver-ClassVariable projection check failed: {error}")
        return 1
    print(
        "visibility-receiver-ClassVariable projection check passed: "
        f"17 candidate statuses; NodeRef Complete; {pair_count} eligible Pin AST pairs / {pair_nodes} nodes; "
        f"{attack_count} projector falsifiers; exact issue_nonce witness remains guard-only"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
