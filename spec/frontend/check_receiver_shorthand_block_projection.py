#!/usr/bin/env python3
"""Check receiver-shorthand Pin projections and source-ordered allocation guards."""
from __future__ import annotations

import argparse
import copy
import hashlib
import importlib.util
import json
import sys
from collections import Counter
from pathlib import Path
from typing import Any

ROOT = next(p for p in Path(__file__).resolve().parents if (p / "src/adamas_v2/frontend").is_dir())
NORMALIZER = ROOT / "tools/candidate/source_span_pin_normalizer.py"
BINDING_PLAN = ROOT / "tools/candidate/source_span_shorthand_binding_plan.py"
SOURCE_CLOSURE_VALIDATOR = ROOT / "tools/candidate/compare_source_closure.py"
PIN_FIXTURE_DEFAULT = ROOT / "spec/frontend/fixtures/receiver_shorthand_block_pin_ast_v1.json"
SOURCE_MANIFEST_DEFAULT = ROOT / ".cache/oracle/verification/visibility-receiver-class-variable-design/preparation/receiver-shorthand-source-closure-green/source-closure-manifest-v2.json"
PIN_FIXTURE_SHA256 = "a446b480dd4878286decf32a788b425b8bf7268bf7eb93b2aa30df8213ce7cd8"
SOURCE_MANIFEST_SHA256 = "e0011912581d94e84f12599a8ea3651dd3efd3d732d792b887b3d621feb67549"
PROJECTION_PROFILE = "receiver-shorthand-block-projection-v1"
PIN_PROFILE = "receiver-shorthand-block-pin-ast-fixture-v1"
CANDIDATE_PROFILE = "receiver-shorthand-block-candidate-capture-v1"
SOURCE_CLOSURE_PROFILE = "receiver-shorthand-source-v1"

ELIGIBLE_IDS = {
    "resolver-expression-typed-owner",
    "typed-ivar-parameter-before-shorthand",
    "chained-shorthand-body",
    "shorthand-body-call-arguments",
    "outer-call-chain-after-shorthand",
    "two-shorthand-blocks-after-typed-ivar-rewrite",
    "special-as-question",
    "special-nil-question",
    "two-shorthand-blocks-after-keyword-ivar-rewrite",
    "parameter-default-then-cross-owner-shorthands",
    "two-invalid-ivar-parameters-before-shorthand",
}
COMPLETE_CONTROLS = {"do-end-control", "method-default-without-shorthand-control"}
UNSUPPORTED_CONTROLS = {"shorthand-in-method-default-guard", "nested-shorthand-guard"}
GUARD_ONLY_IDS = {
    "special-is-a-question",
    "special-as",
    "special-responds-to-question",
    "explicit-block-argument-control",
    "command-call-context-control",
    "amp-space-dot-control",
    "amp-linebreak-dot-control",
}
RECEIVER_CALL_FORMS = {"Receiver", "ReceiverParenthesized", "ReceiverParenthesizedShorthand"}


def require(condition: bool, message: str) -> None:
    if not condition:
        raise RuntimeError(message)


def sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def canonical_sha(value: Any) -> str:
    encoded = json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    return sha(encoded)


def load_json(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def import_file(path: Path, name: str) -> Any:
    spec = importlib.util.spec_from_file_location(name, path)
    require(spec is not None and spec.loader is not None, f"cannot import {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def rows(document: dict[str, Any], field: str) -> dict[str, dict[str, Any]]:
    values = document.get(field)
    require(isinstance(values, list), f"{field} must be a list")
    indexed = {row.get("id"): row for row in values if isinstance(row, dict)}
    require(len(indexed) == len(values) and None not in indexed, f"{field} IDs must be present and unique")
    return indexed


def candidate_walk(root: dict[str, Any]):
    yield root
    for child in root.get("children", []):
        yield from candidate_walk(child)


def pin_walk(root: dict[str, Any]):
    yield root
    for child in root.get("children", []):
        yield from pin_walk(child["node"])


def validate_candidate_tree(
    source: bytes, root: dict[str, Any], expected_blocks: int, label: str
) -> dict[str, Any]:
    nodes = list(candidate_walk(root))
    refs = [node.get("ref") for node in nodes]
    require(all(type(ref) is int and ref >= 0 for ref in refs), f"{label}: invalid candidate ref")
    require(len(refs) == len(set(refs)), f"{label}: duplicate candidate ref")
    require(sorted(refs) == list(range(len(refs))), f"{label}: candidate refs are not dense")
    for node in nodes:
        span = node.get("span")
        require(
            isinstance(span, list)
            and len(span) == 2
            and all(type(offset) is int for offset in span)
            and 0 <= span[0] <= span[1] <= len(source),
            f"{label}: invalid source span for {node.get('kind')}",
        )

    by_ref = {node["ref"]: node for node in nodes}
    parent: dict[int, int] = {}
    for node in nodes:
        for child in node.get("children", []):
            ref = child.get("ref")
            require(ref in by_ref, f"{label}: child ref does not resolve")
            require(ref not in parent, f"{label}: candidate node has multiple parents")
            parent[ref] = node["ref"]

    blocks = [node for node in nodes if node.get("kind") == "ShorthandBlock"]
    points = [node for node in nodes if node.get("kind") == "ImplicitBlockReceiver"]
    owners = [
        node for node in nodes
        if node.get("kind") == "Call" and node.get("call_form") == "ReceiverParenthesizedShorthand"
    ]
    require(len(blocks) == len(points) == len(owners) == expected_blocks,
            f"{label}: expected {expected_blocks} direct block/point/owner triples")
    markers: list[int] = []
    cursor = 0
    while True:
        marker = source.find(b"&.", cursor)
        if marker < 0:
            break
        markers.append(marker)
        cursor = marker + 2
    require(markers == [block["span"][0] for block in sorted(blocks, key=lambda n: n["span"][0])],
            f"{label}: candidate blocks do not correspond one-for-one to source '&.' markers")

    for block, marker in zip(sorted(blocks, key=lambda n: n["span"][0]), markers, strict=True):
        require(set(block) == {"ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children"},
                f"{label}: ShorthandBlock has metadata beyond its bounded shape")
        require(block["children"] and len(block["children"]) == 1, f"{label}: block must have one body")
        body = block["children"][0]
        require(block["span"][0] == marker and block["span"][1] == body["span"][1],
                f"{label}: block span is not source-owned")
        require(body["span"][0] == marker + 1, f"{label}: shorthand body must start at the authored dot")

        owner_candidates = [owner for owner in owners if block["ref"] in [child["ref"] for child in owner["children"]]]
        require(len(owner_candidates) == 1, f"{label}: block lacks exactly one owner")
        owner = owner_candidates[0]
        require(parent.get(block["ref"]) == owner["ref"], f"{label}: owner is not the direct block parent")
        require(len(owner["children"]) == 2 and owner["children"][1]["ref"] == block["ref"],
                f"{label}: shorthand owner must contain exactly [receiver, block]")
        name_span = owner.get("name_span")
        require(
            isinstance(name_span, list)
            and len(name_span) == 2
            and source[name_span[0]:name_span[1]].decode("utf-8") == owner.get("name"),
            f"{label}: outer receiver Call name is not source-owned",
        )
        require(owner["span"][0] <= marker and owner["span"][1] == block["span"][1] + 1,
                f"{label}: owner span does not include the parenthesized block argument")
        require(source[block["span"][1]:owner["span"][1]] == b")",
                f"{label}: owner does not end at its source-owned closing parenthesis")

        block_points = [node for node in points if node["span"] == [marker + 1, marker + 1]]
        require(len(block_points) == 1, f"{label}: expected one zero-width point at the authored dot")
        point = block_points[0]
        require(point["ref"] in {n["ref"] for n in candidate_walk(body)},
                f"{label}: implicit receiver escaped the shorthand body")
        require(set(point) == {"ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children"}
                and point["children"] == [], f"{label}: implicit receiver must be a metadata-free leaf")
        # The synthetic receiver must remain the first-child spine leaf of the
        # body expression, never an ordinary argument or generated Var.
        spine = body
        while spine.get("ref") != point["ref"]:
            children = spine.get("children", [])
            require(children, f"{label}: implicit receiver is not on the body's first-child receiver spine")
            kind = spine.get("kind")
            if kind == "Call":
                require(spine.get("call_form") in RECEIVER_CALL_FORMS,
                        f"{label}: ordinary/direct Call is not a receiver-spine suffix")
            else:
                require(kind in {"NilPredicate", "NilableCast"},
                        f"{label}: {kind} is outside the measured shorthand receiver spine")
            spine = children[0]
        require(spine.get("kind") == "ImplicitBlockReceiver",
                f"{label}: receiver-spine leaf is not an ImplicitBlockReceiver")

    require(
        not any(node.get("kind") == "Var" and isinstance(node.get("name"), str)
                and node["name"].startswith("__arg") for node in nodes),
        f"{label}: Pin-generated __argN was forged as an authored Var",
    )
    return by_ref


def validate_resolver_row(row: dict[str, Any], source_bytes: int) -> None:
    status = row.get("candidate_status")
    require(status in {"Complete", "Unsupported"},
            "real resolver must be Complete or remain tree-free Unsupported")
    require(row.get("candidate_ast") is None,
            "real resolver is status-only, not a selected full-source AST")
    diagnostic = row.get("diagnostic")
    if status == "Complete":
        require(diagnostic is None, "Complete resolver row must not carry a diagnostic")
        return

    require(isinstance(diagnostic, dict), "Unsupported resolver row lacks a diagnostic")
    require(diagnostic.get("code") == "UnsupportedSyntax",
            "Unsupported resolver row must use the typed UnsupportedSyntax diagnostic")
    start, end = validate_issue_range(diagnostic, source_bytes, "real resolver")
    require(start > 791 and start < end,
            "real resolver remains blocked before or at the admitted '&' marker")


def validate_issue_range(diagnostic: dict[str, Any], source_bytes: int, label: str) -> tuple[int, int]:
    source_range = diagnostic.get("range")
    require(isinstance(source_range, list) and len(source_range) == 2,
            f"{label}: diagnostic range must be a two-integer array")
    start, end = source_range
    require(type(start) is int and type(end) is int and 0 <= start <= end <= source_bytes,
            f"{label}: diagnostic range is outside the source byte bounds")
    return start, end


def verify_issue_range_guard() -> None:
    validate_issue_range({"range": [1, 2]}, 3, "valid range control")
    malformed = (
        {"range": {"start_byte": 1, "end_byte": 2}},
        {"range": [1]},
        {"range": [1, 2, 3]},
        {"range": [True, 2]},
        {"range": [-1, 0]},
        {"range": [2, 1]},
        {"range": [0, 4]},
    )
    for forged in malformed:
        try:
            validate_issue_range(forged, 3, "forged range")
        except RuntimeError:
            continue
        raise RuntimeError(f"malformed diagnostic range was accepted: {forged['range']!r}")


def validate_candidate_closure(closure: Any, expected: dict[str, Any]) -> None:
    expected_keys = {
        "profile",
        "manifest_file_sha256",
        "manifest_sha256",
        "closure_sha256",
        "source_unit_count",
        "source_bytes",
        "manifest_head",
    }
    require(isinstance(closure, dict) and set(closure) == expected_keys,
            "candidate source-closure keys differ from the frozen capture schema")
    require(all(closure.get(key) == value and value is not None for key, value in expected.items()),
            "candidate result does not bind the current source-closure manifest")
    require(type(closure.get("source_unit_count")) is int and closure["source_unit_count"] > 0
            and type(closure.get("source_bytes")) is int and closure["source_bytes"] > 0,
            "candidate result source-closure counts are invalid")


def verify_candidate_closure_guard(expected: dict[str, Any]) -> None:
    validate_candidate_closure(dict(expected), expected)
    for label, mutate in (
        ("extra key", lambda value: value.update(source_root="unbound")),
        ("missing manifest_head", lambda value: value.pop("manifest_head")),
        ("wrong manifest head", lambda value: value.update(manifest_head="0" * 40)),
    ):
        forged = dict(expected)
        mutate(forged)
        try:
            validate_candidate_closure(forged, expected)
        except RuntimeError:
            continue
        raise RuntimeError(f"forged candidate source closure ({label}) was accepted")


def verify_resolver_diagnostic_guard() -> None:
    valid_unsupported = {
        "candidate_status": "Unsupported",
        "candidate_ast": None,
        "diagnostic": {
            "code": "UnsupportedSyntax",
            "range": [792, 793],
        },
    }
    validate_resolver_row(valid_unsupported, 1000)

    for start in (790, 791):
        forged = {
            "candidate_status": "Unsupported",
            "candidate_ast": None,
            "diagnostic": {
                "code": "UnsupportedSyntax",
                "range": [start, start + 1],
            },
        }
        try:
            validate_resolver_row(forged, 1000)
        except RuntimeError:
            continue
        raise RuntimeError(f"forged resolver diagnostic at byte {start} was accepted")

    rejected = {
        "candidate_status": "Rejected",
        "candidate_ast": None,
        "diagnostic": {
            "code": "UnsupportedSyntax",
            "range": [900, 901],
        },
    }
    try:
        validate_resolver_row(rejected, 1000)
    except RuntimeError:
        return
    raise RuntimeError("Rejected resolver status was accepted as a measured guard boundary")


def expect_binding_error(binding: Any, source: bytes, root: dict[str, Any], code: str, label: str) -> None:
    try:
        binding.build_binding_plan(source, root)
    except binding.BindingPlanError as error:
        require(error.code == code, f"{label}: expected {code}, got {error.code}: {error}")
    else:
        raise RuntimeError(f"{label}: forged binding plan was accepted")


def clone_subtree_with_fresh_refs(node: dict[str, Any], next_ref: list[int]) -> dict[str, Any]:
    cloned = copy.deepcopy(node)
    def replace(raw: dict[str, Any]) -> None:
        raw["ref"] = next_ref[0]
        next_ref[0] += 1
        for child in raw.get("children", []):
            replace(child)
    replace(cloned)
    return cloned


def run_binding_attacks(binding: Any, pin_rows: dict[str, dict[str, Any]], current_rows: dict[str, dict[str, Any]]) -> None:
    multi_id = "two-invalid-ivar-parameters-before-shorthand"
    source = pin_rows[multi_id]["source"].encode("utf-8")
    root = current_rows[multi_id]["candidate_ast"]["root"]
    plan = binding.build_binding_plan(source, root)
    identities = [(event.offset, event.end, event.kind, event.ref) for event in plan.events]
    require(len(identities) == 3, "allocator row must have two invalid IVar names and one shorthand event")
    require([event.internal_name for event in plan.events] == ["__arg0", "__arg1", "__arg2"],
            "allocation event names are not source-ordered")
    try:
        binding.build_binding_plan(source, root, event_ledger=identities[:-1])
    except binding.BindingPlanError as error:
        require(error.code == "allocation_ledger_mismatch", f"dropped event got {error.code}")
    else:
        raise RuntimeError("dropped allocator event was accepted")
    swapped = list(identities)
    swapped[0], swapped[1] = swapped[1], swapped[0]
    try:
        binding.build_binding_plan(source, root, event_ledger=swapped)
    except binding.BindingPlanError as error:
        require(error.code == "allocation_ledger_mismatch", f"swapped event got {error.code}")
    else:
        raise RuntimeError("swapped allocator events were accepted")

    nonconsuming_id = "typed-ivar-parameter-before-shorthand"
    source = pin_rows[nonconsuming_id]["source"].encode("utf-8")
    root = current_rows[nonconsuming_id]["candidate_ast"]["root"]
    plan = binding.build_binding_plan(source, root)
    params = [node for node in candidate_walk(root) if node.get("kind") == "InstanceVariableParameter"]
    require(len(params) == 1, "@values control must have one authenticated IVar parameter")
    param = params[0]
    require(plan.parameter_name(param) == "values", "non-consuming @values must retain its authored binding")
    nonconsuming_identities = [
        (event.offset, event.end, event.kind, event.ref) for event in plan.events
    ]
    wrong = nonconsuming_identities + [
        (param["span"][0], param["name_span"][1], "ivar-parameter", param["ref"])
    ]
    try:
        binding.build_binding_plan(source, root, event_ledger=wrong)
    except binding.BindingPlanError as error:
        require(error.code == "wrong_event_node", f"non-consuming @values event got {error.code}")
    else:
        raise RuntimeError("non-consuming @values was accepted as an allocator event")

    altered_name = copy.deepcopy(param)
    altered_name["name"] = "changed"
    try:
        plan.parameter_name(altered_name)
    except binding.BindingPlanError as error:
        require(error.code == "wrong_event_node", f"mutated IVar lookup got {error.code}")
    else:
        raise RuntimeError("mutated IVar lookup name was accepted")

    changed_parameter_source = source.replace(b"@values", b"@broken", 1)
    expect_binding_error(binding, changed_parameter_source, root,
                         "invalid_parameter_anchor", "mutated authored IVar parameter bytes")

    class_variable_source = b"@@case"
    class_variable_forgery = {
        "ref": 0,
        "kind": "InstanceVariableParameter",
        "span": [0, 6],
        "name_span": [0, 6],
        "name": "@case",
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": [],
    }
    expect_binding_error(binding, class_variable_source, class_variable_forgery,
                         "invalid_parameter_anchor", "class-variable disguised as IVar parameter")

    wrong_source = bytearray(source)
    marker = wrong_source.find(b"&.")
    require(marker >= 0, "marker attack source lacks '&.'")
    wrong_source[marker] = ord("x")
    expect_binding_error(binding, bytes(wrong_source), root, "invalid_marker_anchor", "mutated marker bytes")

    wrong_block = copy.deepcopy(root)
    block = next(node for node in candidate_walk(wrong_block) if node.get("kind") == "ShorthandBlock")
    block["span"][0] += 1
    expect_binding_error(binding, source, wrong_block, "invalid_marker_anchor", "mutated block source anchor")

    wrong_point = copy.deepcopy(root)
    point = next(node for node in candidate_walk(wrong_point) if node.get("kind") == "ImplicitBlockReceiver")
    point["span"][0] += 1
    point["span"][1] += 1
    expect_binding_error(binding, source, wrong_point, "invalid_marker_anchor", "mutated receiver dot point")

    forged_var = copy.deepcopy(root)
    point = next(node for node in candidate_walk(forged_var) if node.get("kind") == "ImplicitBlockReceiver")
    point["kind"] = "Var"
    point["name"] = "__arg0"
    expect_binding_error(binding, source, forged_var, "receiver_owner_shape", "ordinary Var replacing implicit receiver")

    wrong_owner = copy.deepcopy(root)
    owner = next(node for node in candidate_walk(wrong_owner)
                 if node.get("kind") == "Call" and node.get("call_form") == "ReceiverParenthesizedShorthand")
    owner["call_form"] = "ReceiverParenthesized"
    expect_binding_error(binding, source, wrong_owner, "shorthand_owner_shape", "wrong call form")

    # A second fresh-ref owner over the same authored marker attacks event
    # uniqueness without sharing candidate identities.
    one_block_source = pin_rows["chained-shorthand-body"]["source"].encode("utf-8")
    one_block_root = current_rows["chained-shorthand-body"]["candidate_ast"]["root"]
    all_nodes = list(candidate_walk(one_block_root))
    next_ref = [max(node["ref"] for node in all_nodes) + 1]
    original_owner = next(node for node in all_nodes
                          if node.get("kind") == "Call" and node.get("call_form") == "ReceiverParenthesizedShorthand")
    duplicate_owner = clone_subtree_with_fresh_refs(original_owner, next_ref)
    duplicate_root = {
        "ref": next_ref[0],
        "kind": "Expressions",
        "span": [0, len(one_block_source)],
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": [one_block_root, duplicate_owner],
    }
    expect_binding_error(binding, one_block_source, duplicate_root,
                         "duplicate_event_anchor", "duplicate source-authentic owner event")


def run_projection_attacks(
    normalizer: Any,
    pin_rows: dict[str, dict[str, Any]],
    current_rows: dict[str, dict[str, Any]],
) -> None:
    case_id = "special-nil-question"
    row = current_rows[case_id]
    require(row.get("candidate_status") == "Complete",
            f"{case_id}: measured dedicated-suffix control must remain Complete")
    candidate_ast = row.get("candidate_ast")
    require(isinstance(candidate_ast, dict), f"{case_id}: measured candidate tree is missing")
    source = pin_rows[case_id]["source"].encode("utf-8")
    source_root = copy.deepcopy(candidate_ast["root"])
    root = copy.deepcopy(source_root)
    dedicated = [node for node in candidate_walk(root) if node.get("kind") == "NilPredicate"]
    require(len(dedicated) == 1, f"{case_id}: expected one parsed NilPredicate node")
    token_start = source.find(b"nil?")
    require(token_start >= 0 and source.find(b"nil?", token_start + 1) < 0,
            f"{case_id}: source must contain one dedicated nil? token")

    # Preserve the candidate node's ref, span, receiver, and source bytes while
    # changing only its representation to the forbidden ordinary Call shape.
    # This reaches the integrated projector's dedicated-node ownership check.
    forged = dedicated[0]
    forged["kind"] = "Call"
    forged["name"] = "nil?"
    forged["name_span"] = [token_start, token_start + len(b"nil?")]
    forged["call_form"] = "Receiver"
    try:
        normalizer.project_candidate_tree(
            source,
            root,
            shorthand_block_schema=PROJECTION_PROFILE,
            def_field_schema="call-block-full-ast-v1",
            ast_field_schema="generic-types-v2",
        )
    except normalizer.ProjectionError as error:
        require(
            str(error) == "shorthand body suffix must preserve Crystal's dedicated node for this receiver spelling",
            f"{case_id}: counterfeit ordinary Call failed for an unrelated reason: {error}",
        )
    else:
        raise RuntimeError(f"{case_id}: source-authentic ordinary Call counterfeit was accepted")

    def expect_projection_error(label: str, operation, expected: str) -> None:
        try:
            operation()
        except normalizer.ProjectionError as error:
            require(str(error) == expected,
                    f"{case_id}: {label} failed for an unrelated reason: {error}")
        else:
            raise RuntimeError(f"{case_id}: {label} was accepted without its explicit selector/owner")

    default_projector = normalizer.SourceSpanProjector(
        source,
        def_field_schema="call-block-full-ast-v1",
        ast_field_schema="generic-types-v2",
    )
    expect_projection_error(
        "default generic projector selector",
        lambda: default_projector.project(copy.deepcopy(source_root)),
        "ReceiverParenthesizedShorthand requires its explicit authenticated owner selector",
    )
    expect_projection_error(
        "unknown projection selector",
        lambda: normalizer.project_candidate_tree(
            source,
            copy.deepcopy(source_root),
            shorthand_block_schema="receiver-shorthand-block-projection-v0",
            def_field_schema="call-block-full-ast-v1",
            ast_field_schema="generic-types-v2",
        ),
        "unknown shorthand-block projection schema: receiver-shorthand-block-projection-v0",
    )
    expect_projection_error(
        "mixed owner selectors",
        lambda: normalizer.SourceSpanProjector(
            source,
            def_field_schema="call-block-full-ast-v1",
            ast_field_schema="generic-types-v2",
            shorthand_block_schema=PROJECTION_PROFILE,
            visibility_receiver_method_schema="visibility-receiver-method-v1",
        ),
        "receiver-shorthand-block-projection-v1 requires call-block-full-ast-v1 Def and "
        "generic-types-v2 AST schemas without other owner selectors",
    )

    forged_var_root = copy.deepcopy(source_root)
    implicit_receivers = [node for node in candidate_walk(forged_var_root)
                          if node.get("kind") == "ImplicitBlockReceiver"]
    require(len(implicit_receivers) == 1, f"{case_id}: expected one implicit receiver to attack")
    forged_var = implicit_receivers[0]
    forged_var["kind"] = "Var"
    forged_var["name"] = "__arg0"
    expect_projection_error(
        "ordinary Var counterfeit for the authored implicit receiver point",
        lambda: normalizer.project_candidate_tree(
            source,
            forged_var_root,
            shorthand_block_schema=PROJECTION_PROFILE,
            def_field_schema="call-block-full-ast-v1",
            ast_field_schema="generic-types-v2",
        ),
        "shorthand body receiver spine reached unsupported Var; only receiver calls and measured suffixes are admitted",
    )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pin-fixture", type=Path, default=PIN_FIXTURE_DEFAULT)
    parser.add_argument("--candidate-result", type=Path, required=True)
    parser.add_argument("--source-manifest", type=Path, default=SOURCE_MANIFEST_DEFAULT)
    args = parser.parse_args()

    pin_bytes = args.pin_fixture.read_bytes()
    require(sha(pin_bytes) == PIN_FIXTURE_SHA256, "Pin fixture bytes changed")
    pin_doc = json.loads(pin_bytes)
    require(pin_doc.get("profile") == PIN_PROFILE, "Pin fixture profile mismatch")
    require(pin_doc.get("projection_profile") == PROJECTION_PROFILE, "Pin fixture projection profile mismatch")
    require(pin_doc.get("status") == "archived measured Pin AST baseline; candidate comparisons are scoped to listed positive rows",
            "Pin fixture claim boundary changed")
    require(pin_doc.get("counts") == {
        "rows": 23,
        "selected_pin_asts": 20,
        "all_pin_nodes": 306,
        "eligible_positive_pairs": 11,
        "eligible_pin_nodes": 205,
        "base_positive_rows": 9,
        "allocator_positive_rows": 2,
    }, "Pin fixture census changed")
    pin_rows = rows(pin_doc, "rows")
    require(set(pin_rows) and len(pin_rows) == 23, "Pin fixture must have 23 unique rows")
    require(set(pin_doc.get("eligible_ids", [])) == ELIGIBLE_IDS, "eligible exact-projection rows changed")

    candidate_doc = load_json(args.candidate_result)
    require(candidate_doc.get("schema") == 1, "candidate capture schema mismatch")
    require(candidate_doc.get("candidate") == "AdamasV2", "candidate identity mismatch")
    require(candidate_doc.get("profile") == CANDIDATE_PROFILE, "candidate capture profile mismatch")
    require(isinstance(candidate_doc.get("corpus_sha256"), str)
            and len(candidate_doc["corpus_sha256"]) == 64
            and all(character in "0123456789abcdef" for character in candidate_doc["corpus_sha256"]),
            "candidate result lacks its combined-corpus digest")
    require(candidate_doc.get("case_count") == 23 and candidate_doc.get("ast_selector_count") == 22,
            "candidate result row/selectors census mismatch")
    closure = candidate_doc.get("source_closure")
    manifest_bytes = args.source_manifest.read_bytes()
    require(sha(manifest_bytes) == SOURCE_MANIFEST_SHA256,
            "source manifest physical digest differs from the frozen v2 closure")
    manifest = json.loads(manifest_bytes)
    source_closure_validator = import_file(SOURCE_CLOSURE_VALIDATOR, "receiver_shorthand_source_closure_validator")
    source_closure_validator.validate_manifest_document(manifest, profile=SOURCE_CLOSURE_PROFILE)
    source_closure_validator.verify_current_inputs(manifest, ROOT, profile=SOURCE_CLOSURE_PROFILE)
    manifest_closure = manifest.get("closure")
    counts = manifest_closure.get("counts") if isinstance(manifest_closure, dict) else None
    git_identity = manifest.get("git")
    require(manifest.get("profile") == SOURCE_CLOSURE_PROFILE,
            "source manifest profile mismatch")
    require(manifest.get("schema") == 2, "source manifest schema mismatch")
    require(manifest.get("limits") == {
        "adapter_timeout_seconds": 120,
        "captured_output_bytes": 1_048_576,
        "kind_sample_each": 32,
        "members": 61,
        "source_bytes_each": 65_536,
        "source_bytes_total": 692_224,
    }, "source manifest limits differ from the frozen receiver-shorthand profile")
    require(counts == {
        "external_edges": 7,
        "external_names": 5,
        "local_edges": 65,
        "members": 61,
        "source_bytes": 658_545,
    },
       "source manifest require-graph counts differ from the frozen receiver-shorthand profile")
    require(isinstance(manifest_closure, dict) and isinstance(counts, dict) and isinstance(git_identity, dict),
            "source manifest lacks its closure census or Git identity")
    manifest_without_digest = {key: value for key, value in manifest.items() if key != "manifest_sha256"}
    require(manifest.get("manifest_sha256") == canonical_sha(manifest_without_digest),
            "source manifest logical digest mismatch")
    require(manifest.get("closure_sha256") == canonical_sha(manifest_closure),
            "source manifest closure digest mismatch")
    require(type(counts.get("members")) is int and counts["members"] > 0
            and type(counts.get("source_bytes")) is int and counts["source_bytes"] > 0,
            "source manifest closure counts are invalid")
    require(isinstance(git_identity.get("repo_root"), str) and git_identity["repo_root"]
            and isinstance(git_identity.get("head"), str) and git_identity["head"],
            "source manifest Git identity is invalid")
    expected_closure = {
        "profile": manifest["profile"],
        "manifest_file_sha256": sha(manifest_bytes),
        "manifest_sha256": manifest.get("manifest_sha256"),
        "closure_sha256": manifest.get("closure_sha256"),
        "source_unit_count": counts.get("members"),
        "source_bytes": counts.get("source_bytes"),
        "manifest_head": git_identity.get("head"),
    }
    validate_candidate_closure(closure, expected_closure)
    verify_candidate_closure_guard(expected_closure)
    current_rows = rows(candidate_doc, "cases")
    require(set(current_rows) == set(pin_rows), "candidate and Pin row IDs differ")

    sources: dict[str, bytes] = {}
    status_counts: Counter[str] = Counter()
    for case_id, pin_row in pin_rows.items():
        source = pin_row["source"].encode("utf-8")
        require(len(source) == pin_row["source_bytes"], f"{case_id}: Pin source byte count mismatch")
        require(sha(source) == pin_row["source_sha256"], f"{case_id}: Pin source hash mismatch")
        sources[case_id] = source
        row = current_rows[case_id]
        require(row.get("source_sha256") == pin_row["source_sha256"], f"{case_id}: candidate source hash mismatch")
        require(row.get("source_bytes") == pin_row["source_bytes"], f"{case_id}: candidate source byte count mismatch")
        status = row.get("candidate_status")
        require(status in {"Complete", "Unsupported", "Rejected"}, f"{case_id}: unknown candidate status")
        status_counts[status] += 1
        ast = row.get("candidate_ast")
        if status == "Complete" and pin_row.get("pin_ast_selector") is True:
            require(isinstance(ast, dict), f"{case_id}: selected Complete row lacks a candidate tree")
            require(ast.get("source_sha256") == pin_row["source_sha256"], f"{case_id}: AST source hash mismatch")
            require(ast.get("node_count") == len(list(candidate_walk(ast["root"]))), f"{case_id}: AST node count mismatch")
        elif status == "Complete":
            require(ast is None, f"{case_id}: status-only source unexpectedly publishes a full candidate tree")
        else:
            require(ast is None, f"{case_id}: non-Complete row publishes a tree")
            diagnostic = row.get("diagnostic")
            require(isinstance(diagnostic, dict), f"{case_id}: non-Complete row lacks a diagnostic")
            validate_issue_range(diagnostic, pin_row["source_bytes"], case_id)

    require(len(current_rows) == 23 and sum(status_counts.values()) == 23, "candidate capture has an invalid census")
    for case_id in ELIGIBLE_IDS | COMPLETE_CONTROLS:
        require(current_rows[case_id]["candidate_status"] == "Complete", f"{case_id}: expected Complete candidate status")
    for case_id in UNSUPPORTED_CONTROLS:
        require(current_rows[case_id]["candidate_status"] == "Unsupported", f"{case_id}: expected tree-free Unsupported status")
    for case_id in GUARD_ONLY_IDS:
        require(current_rows[case_id]["candidate_status"] == "Unsupported",
                f"{case_id}: guard-only syntax must remain tree-free Unsupported")

    resolver = current_rows["resolver-production-source"]
    validate_resolver_row(resolver, len(sources["resolver-production-source"]))
    verify_issue_range_guard()
    verify_resolver_diagnostic_guard()

    normalizer = import_file(NORMALIZER, "receiver_shorthand_source_span_normalizer")
    binding = import_file(BINDING_PLAN, "receiver_shorthand_binding_plan")
    for case_id in sorted(ELIGIBLE_IDS):
        pin_row = pin_rows[case_id]
        row = current_rows[case_id]
        source = sources[case_id]
        root = row["candidate_ast"]["root"]
        expected_blocks = source.count(b"&.")
        validate_candidate_tree(source, root, expected_blocks, case_id)
        projected = normalizer.project_candidate_tree(
            source,
            root,
            shorthand_block_schema=PROJECTION_PROFILE,
            def_field_schema="call-block-full-ast-v1",
            ast_field_schema="generic-types-v2",
        )
        difference = normalizer.first_difference(projected["ast"], pin_row["pin_ast"])
        require(difference is None, f"{case_id}: full AST differs from Pin: {difference}")
        require(projected["projected_node_count"] == pin_row["pin_node_count"],
                f"{case_id}: projected Pin node count mismatch")
        require(projected["candidate_refs_seen"] == row["candidate_ast"]["node_count"],
                f"{case_id}: projector candidate ref census mismatch")
        plan = binding.build_binding_plan(source, root)
        require(len(plan.shorthand_names_by_ref) == expected_blocks, f"{case_id}: shorthand allocator event count mismatch")
        require(all(name.startswith("__arg") for name in plan.shorthand_names_by_ref.values()),
                f"{case_id}: shorthand event lacks a Pin temporary name")
        for point in [node for node in candidate_walk(root) if node.get("kind") == "ImplicitBlockReceiver"]:
            require(plan.receiver_name(point).startswith("__arg"), f"{case_id}: implicit receiver lacks a Pin temporary name")

    run_binding_attacks(binding, pin_rows, current_rows)
    run_projection_attacks(normalizer, pin_rows, current_rows)
    print(
        "receiver shorthand projection OK: "
        f"{len(ELIGIBLE_IDS)} exact AST pairs / 205 Pin nodes; "
        f"{len(COMPLETE_CONTROLS)} Complete controls; "
        f"candidate statuses {dict(sorted(status_counts.items()))}; "
        "allocator, marker, owner, placeholder, and source-authentication attacks rejected"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
