#!/usr/bin/env python3
"""Offline complete-root owner-plan checks for the measured Array profiles.

This checks the Array capability plans directly, independently of the Pin AST
comparator. It consumes only the portable raw captures, derived envelopes,
and bounded candidate wires committed with the fixtures; it starts no child.
"""

from __future__ import annotations

import copy
import json
from pathlib import Path
import sys
from types import SimpleNamespace
from typing import Any, Callable

ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from tools.candidate.empty_typed_array_projection import (
    CONSUMER_PROFILE,
    DEF_SCHEMA,
    EmptyTypedArrayProjectionError,
    PROFILE,
    SCHEMA,
    build_empty_typed_array_projection_plan,
    load_derived_fixture,
    validate_profile_tuple,
)
from tools.candidate.empty_typed_array_projection import (
    _ALL_SELECTORS,
    _geometry_module,
    _hash_module,
    _visibility_module,
)


FIXTURES = ROOT / "spec/frontend/fixtures/parser_source_span_full_file"
AST_SCHEMA = "generic-types-v2"
HASH_SCHEMA = "empty-typed-hash-v1"
CONSUMER_SELECTORS = {
    "index_read_schema": "index-read-v1",
    "nominal_if_else_schema": "nominal-if-else-v1",
    "nominal_unless_else_schema": "nominal-unless-else-v1",
}
INVENTORY_SELECTORS = {
    "visibility_multiline_signature_schema": "visibility-multiline-signature-v1",
    "method_ivar_generic_parameter_schema": "method-ivar-generic-parameter-v1",
    "union_type_schema": "union-type-v1",
    "method_ivar_assignment_schema": "method-ivar-assignment-v1",
}
CASES = (
    ("empty_typed_array_minimal_owner_type_declarations", "minimal"),
    ("empty_typed_array_inventory_owner_type_declarations", "inventory"),
    ("empty_typed_array_consumer_simple_path", "consumer"),
)


class CheckFailure(AssertionError):
    pass


def _require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckFailure(message)


def _walk(node: Any):
    if not isinstance(node, dict):
        return
    yield node
    children = node.get("children", [])
    if isinstance(children, list):
        for child in children:
            yield from _walk(child)


def _paths(stem: str) -> tuple[Path, Path]:
    return FIXTURES / f"{stem}_array_projection.json", FIXTURES / f"{stem}_wire.json"


def _load_projector(stem: str, route: str):
    derived_path, wire_path = _paths(stem)
    derived, raw = load_derived_fixture(derived_path)
    wire = json.loads(wire_path.read_text(encoding="utf-8"))
    _require(isinstance(wire, dict) and wire.get("schema") == 1, f"{stem}: bad candidate wire")
    case_rows = wire.get("cases")
    _require(isinstance(case_rows, list) and len(case_rows) == 1, f"{stem}: expected one wire case")
    case = case_rows[0]
    _require(case.get("status") == "Complete", f"{stem}: candidate root is not Complete")
    tree = case.get("tree")
    _require(isinstance(tree, dict) and isinstance(tree.get("root"), dict), f"{stem}: missing candidate tree")
    root = tree["root"]
    projector = SimpleNamespace(
        source=raw["source"].encode("utf-8"),
        profile=CONSUMER_PROFILE if route == "consumer" else PROFILE,
        empty_typed_array_schema=SCHEMA,
        empty_typed_hash_schema=HASH_SCHEMA if route == "inventory" else None,
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
        _active_projection_root=root,
    )
    for name in _ALL_SELECTORS:
        setattr(projector, name, None)
    if route == "inventory":
        for name, value in INVENTORY_SELECTORS.items():
            setattr(projector, name, value)
    elif route == "consumer":
        for name, value in CONSUMER_SELECTORS.items():
            setattr(projector, name, value)
    return projector, root, tree, derived


def _expect_array_error(label: str, operation: Callable[[], Any]) -> None:
    try:
        operation()
    except EmptyTypedArrayProjectionError:
        return
    raise CheckFailure(f"{label}: expected Array plan refusal")


def _positive_and_identity_guards() -> list[str]:
    passed: list[str] = []
    for stem, route in CASES:
        projector, root, tree, _derived = _load_projector(stem, route)
        plan = build_empty_typed_array_projection_plan(projector, root)
        arrays = list(plan.array_nodes)
        expected_context = {
            "minimal": "empty-typed-array-method-body",
            "inventory": "empty-typed-array-assignment-value",
            "consumer": "empty-typed-array-consumer-slot",
        }[route]
        _require(plan.route == route, f"{stem}: helper chose the wrong route")
        _require(arrays, f"{stem}: plan has no Array literals")
        for array in arrays:
            _require(
                plan.authenticates_array_literal(projector, array, context=expected_context),
                f"{stem}: exact Array object did not authenticate",
            )
            _require(
                not plan.authenticates_array_literal(projector, array, context="nominal"),
                f"{stem}: Array authenticated in an unrelated context",
            )
            foreign_array = copy.deepcopy(array)
            _require(
                not plan.authenticates_array_literal(projector, foreign_array, context=expected_context),
                f"{stem}: same-ref, same-fields foreign Array object authenticated",
            )
        methods = getattr(plan, "method_nodes", (getattr(plan, "method", None),))
        methods = tuple(method for method in methods if isinstance(method, dict))
        _require(methods, f"{stem}: plan has no source-owned method")
        for method in methods:
            _require(plan.authenticates_method(projector, method), f"{stem}: exact MethodDef did not authenticate")
        plan.validate_complete(plan.candidate_refs)
        refs, identities, _parents, nodes = _visibility_module()._inspect_tree(projector.source, root)
        _require(refs == plan.candidate_refs and identities == plan.node_identities,
                 f"{stem}: plan accounting differs from the inspected complete tree")
        _expect_array_error(
            f"{stem} foreign projector",
            lambda: plan.authenticates_array_literal(
                SimpleNamespace(**vars(projector)), arrays[0], context=expected_context
            ),
        )
        _expect_array_error(
            f"{stem} incomplete refs",
            lambda: plan.validate_complete(set(plan.candidate_refs) - {max(plan.candidate_refs)}),
        )
        passed.append(f"{route} complete-root plan authenticates exact objects and rejects copied/foreign identities")

    # The retained Hash authority remains available only on the exact inventory
    # composite; the minimal and consumer plans expose no Hash grant.
    projector, root, _tree, _derived = _load_projector(CASES[1][0], "inventory")
    plan = build_empty_typed_array_projection_plan(projector, root)
    _require(plan.hash_node is not None and len(plan.assignments) == 4,
             "inventory plan lost its one Hash plus four literal assignments")
    hash_owner = next(record for record in plan.assignments if record.value is plan.hash_node)
    _require(plan.authenticates_hash_literal(projector, hash_owner.assignment, plan.hash_node),
             "inventory retained Hash literal no longer authenticates")
    _require(plan.authenticates_assignment(projector, hash_owner.assignment),
             "inventory Hash Assign no longer authenticates")
    passed.append("inventory retains the exact Hash Assign grant without widening other Array routes")
    return passed


def _consumer_assignment_source_guard() -> str:
    stem = "empty_typed_array_consumer_simple_path"
    projector, root, tree, _derived = _load_projector(stem, "consumer")
    arrays = [node for node in _walk(root) if node.get("kind") == "ArrayLiteral"]
    _require(len(arrays) == 7, "consumer fixture no longer has seven Array literals")
    refs, _identities, parents, _nodes = _visibility_module()._inspect_tree(projector.source, root)
    _require(len(refs) == tree.get("node_count"), "consumer wire node count differs from inspected refs")
    assignment_values = [
        array for array in arrays
        if id(array) in parents and parents[id(array)][0].get("kind") == "Assign"
    ]
    _require(len(assignment_values) == 1, "consumer fixture must have exactly one direct Array Assign.value")
    target_array = assignment_values[0]
    parent = parents[id(target_array)][0]
    _require(parent["children"][1] is target_array, "measured local assignment value edge changed")
    forged_root = copy.deepcopy(root)
    forged_array = next(
        node for node in _walk(forged_root)
        if node.get("kind") == "ArrayLiteral" and node.get("span") == target_array.get("span")
    )
    forged_target = forged_array
    for node in _walk(forged_root):
        children = node.get("children", [])
        if isinstance(children, list) and any(child is forged_array for child in children):
            _require(node.get("kind") == "Assign" and len(children) == 2, "forged local Array owner changed")
            forged_target = children[0]
            break
    _require(forged_target.get("kind") == "Var", "local assignment target is not a Var")
    original_name = forged_target.get("name")
    forged_target["name"] = "forged_local" if original_name != "forged_local" else "other_local"
    forged_projector = SimpleNamespace(**vars(projector))
    forged_projector._active_projection_root = forged_root
    _expect_array_error(
        "consumer assignment source target mutation",
        lambda: build_empty_typed_array_projection_plan(forged_projector, forged_root),
    )
    return "consumer local Assign target/value owner must match source-authenticated spelling and edge"


def _tuple_refusals_and_stale_identity() -> list[str]:
    passed: list[str] = []
    for stem, route in CASES:
        projector, root, _tree, _derived = _load_projector(stem, route)
        plan = build_empty_typed_array_projection_plan(projector, root)
        array = plan.array_nodes[0]

        default_projector = SimpleNamespace(**vars(projector))
        default_projector.empty_typed_array_schema = None
        _expect_array_error(
            f"{route} missing explicit Array selector",
            lambda: build_empty_typed_array_projection_plan(default_projector, root),
        )

        stale_projector = SimpleNamespace(**vars(projector))
        stale_projector.source = projector.source + b" "
        _expect_array_error(
            f"{route} stale source revision",
            lambda: plan.authenticates_array_literal(
                stale_projector, array,
                context={
                    "minimal": "empty-typed-array-method-body",
                    "inventory": "empty-typed-array-assignment-value",
                    "consumer": "empty-typed-array-consumer-slot",
                }[route],
            ),
        )

        if route == "inventory":
            partial = SimpleNamespace(**vars(projector))
            partial.union_type_schema = None
            _expect_array_error(
                "inventory partial selector tuple",
                lambda: build_empty_typed_array_projection_plan(partial, root),
            )
            swapped = SimpleNamespace(**vars(projector))
            swapped.method_ivar_assignment_schema = "method-ivar-generic-parameter-v1"
            _expect_array_error(
                "inventory swapped selector tuple",
                lambda: build_empty_typed_array_projection_plan(swapped, root),
            )
        elif route == "consumer":
            partial = SimpleNamespace(**vars(projector))
            partial.index_read_schema = None
            _expect_array_error(
                "consumer partial selector tuple",
                lambda: build_empty_typed_array_projection_plan(partial, root),
            )
            swapped = SimpleNamespace(**vars(projector))
            swapped.nominal_unless_else_schema = "nominal-if-else-v1"
            _expect_array_error(
                "consumer swapped selector tuple",
                lambda: build_empty_typed_array_projection_plan(swapped, root),
            )
        else:
            legacy = SimpleNamespace(**vars(projector))
            legacy.profile = "source-span"
            _expect_array_error(
                "minimal route under legacy profile",
                lambda: build_empty_typed_array_projection_plan(legacy, root),
            )

        # A same-ref/same-fields copy substituted at the live Array parent edge
        # must not inherit the original node's capability.
        _refs, _identities, parents, _nodes = _visibility_module()._inspect_tree(projector.source, root)
        parent, index = parents[id(array)]
        parent["children"][index] = copy.deepcopy(array)
        _expect_array_error(
            f"{route} same-ref foreign Array parent edge",
            lambda: plan.authenticates_array_literal(
                projector, array,
                context={
                    "minimal": "empty-typed-array-method-body",
                    "inventory": "empty-typed-array-assignment-value",
                    "consumer": "empty-typed-array-consumer-slot",
                }[route],
            ),
        )
        passed.append(f"{route} selector, stale-source, and foreign-parent-edge refusals")
    return passed


def _assignment_edge_reordering() -> list[str]:
    passed: list[str] = []
    for stem, route in (CASES[1], CASES[2]):
        projector, root, _tree, _derived = _load_projector(stem, route)
        plan = build_empty_typed_array_projection_plan(projector, root)
        if route == "inventory":
            record = next(item for item in plan.assignments if item.value is plan.array_nodes[0])
            assignment = record.assignment
        else:
            projector_geometry = _visibility_module()
            _refs, _identities, parents, _nodes = projector_geometry._inspect_tree(projector.source, root)
            assignment = next(
                parents[id(array)][0]
                for array in plan.array_nodes
                if parents[id(array)][0].get("kind") == "Assign"
            )
        forged_root = copy.deepcopy(root)
        original_assignment = next(
            node for node in _walk(forged_root)
            if node.get("kind") == "Assign" and node.get("span") == assignment.get("span")
        )
        _require(len(original_assignment.get("children", [])) == 2, f"{route}: Assign shape changed")
        original_assignment["children"].reverse()
        forged_projector = SimpleNamespace(**vars(projector))
        forged_projector._active_projection_root = forged_root
        _expect_array_error(
            f"{route} reordered owner/value edge",
            lambda: build_empty_typed_array_projection_plan(forged_projector, forged_root),
        )
        passed.append(f"{route} rejects a reordered Assign target/value edge")
    return passed


def _typed_geometry_error_boundaries() -> list[str]:
    """Public Array APIs normalize typed geometry refusals, not code defects."""
    context = "empty-typed-array-consumer-slot"
    passed: list[str] = []

    # The factory and retained-plan path both encounter ref validation through
    # the separately loaded visibility module. A bool is not an integer ref.
    projector, root, _tree, _derived = _load_projector(CASES[2][0], "consumer")
    array = next(node for node in _walk(root) if node.get("kind") == "ArrayLiteral")
    array["ref"] = True
    _expect_array_error(
        "factory bool ref refusal uses Array error",
        lambda: build_empty_typed_array_projection_plan(projector, root),
    )
    passed.append("factory translates the exact visibility-tree validation refusal")

    projector, root, _tree, _derived = _load_projector(CASES[2][0], "consumer")
    plan = build_empty_typed_array_projection_plan(projector, root)
    array = plan.array_nodes[0]
    array["ref"] = True
    _expect_array_error(
        "retained plan bool ref refusal uses Array error",
        lambda: plan.authenticates_array_literal(projector, array, context=context),
    )

    projector, root, _tree, _derived = _load_projector(CASES[2][0], "consumer")
    plan = build_empty_typed_array_projection_plan(projector, root)
    first, second = plan.array_nodes[:2]
    second["ref"] = first["ref"]
    _expect_array_error(
        "retained plan duplicate ref refusal uses Array error",
        lambda: plan.authenticates_array_literal(projector, first, context=context),
    )
    passed.append("retained consumer plans normalize bool and duplicate-ref refusals")

    # Inventory route calls the selector-neutral helper, loaded under its own
    # module name. Confirm that exact typed owner refusal is normalized too.
    projector, root, _tree, _derived = _load_projector(CASES[1][0], "inventory")
    neutral = _geometry_module()
    original_authenticate = neutral.authenticate_inventory_method
    def typed_owner_refusal(*_args: Any, **_kwargs: Any) -> Any:
        raise neutral.LiteralOwnerGeometryError("test typed owner refusal")
    neutral.authenticate_inventory_method = typed_owner_refusal
    try:
        _expect_array_error(
            "neutral owner geometry refusal uses Array error",
            lambda: build_empty_typed_array_projection_plan(projector, root),
        )
    finally:
        neutral.authenticate_inventory_method = original_authenticate
    passed.append("inventory translates the exact neutral-geometry refusal")

    # A genuine programming defect from the visibility helper must remain
    # visible; the public boundary is intentionally not a blanket ValueError
    # or Exception catcher.
    projector, root, _tree, _derived = _load_projector(CASES[0][0], "minimal")
    visibility = _visibility_module()
    original_inspect = visibility._inspect_tree
    def programming_failure(*_args: Any, **_kwargs: Any) -> Any:
        raise RuntimeError("sentinel geometry programming failure")
    visibility._inspect_tree = programming_failure
    try:
        try:
            build_empty_typed_array_projection_plan(projector, root)
        except RuntimeError as error:
            _require(str(error) == "sentinel geometry programming failure",
                     "geometry programming error changed while crossing the Array boundary")
        except EmptyTypedArrayProjectionError as error:
            raise CheckFailure(f"Array boundary hid a programming error: {error}") from error
        else:
            raise CheckFailure("geometry programming failure was unexpectedly swallowed")
    finally:
        visibility._inspect_tree = original_inspect
    passed.append("unexpected geometry programming errors remain visible")
    return passed


def _hash_snapshot_preservation() -> str:
    helper = _hash_module()
    derived_path = FIXTURES / "empty_typed_hash_snapshot_owner_hash_projection.json"
    _derived, raw = helper.load_derived_fixture(derived_path)
    wire_path = FIXTURES / "empty_typed_hash_snapshot_owner_wire.json"
    wire = json.loads(wire_path.read_text(encoding="utf-8"))
    case_rows = wire.get("cases")
    _require(isinstance(case_rows, list) and len(case_rows) == 1, "Hash snapshot wire must have one case")
    case = case_rows[0]
    tree = case.get("tree")
    _require(case.get("status") == "Complete" and isinstance(tree, dict), "Hash snapshot wire must be Complete")
    root = tree.get("root")
    _require(isinstance(root, dict), "Hash snapshot wire is missing its full root")
    projector = SimpleNamespace(
        source=raw["source"].encode("utf-8"),
        profile=helper.PROFILE,
        empty_typed_hash_schema=helper.SCHEMA,
        def_field_schema=helper.DEF_SCHEMA,
        ast_field_schema=helper.AST_SCHEMA,
        _active_projection_root=root,
    )
    for selector in (*helper._KNOWN_SELECTORS, *helper._OTHER_OWNER_SELECTORS):
        setattr(projector, selector, None)
    plan = helper.build_empty_typed_hash_projection_plan(projector, root)
    _require(plan.route == "snapshot", "Array geometry refactor changed the Hash snapshot route")
    _require(
        plan.authenticates_hash_value(projector, plan.owner.assignment, plan.owner.value),
        "legacy Hash snapshot owner no longer authenticates its Hash value",
    )
    plan.validate_complete(plan.candidate_refs)
    _expect_array_error(
        "Array profile cannot impersonate Hash snapshot",
        lambda: validate_profile_tuple(
            profile=PROFILE,
            empty_typed_array_schema=SCHEMA,
            empty_typed_hash_schema=helper.SCHEMA,
            def_field_schema=DEF_SCHEMA,
            ast_field_schema=AST_SCHEMA,
            selectors={name: None for name in _ALL_SELECTORS},
        ),
    )
    return "legacy Hash snapshot plan remains intact and rejects Array-profile impersonation"


def run_checks() -> list[str]:
    passed = _positive_and_identity_guards()
    passed.append(_consumer_assignment_source_guard())
    passed.extend(_tuple_refusals_and_stale_identity())
    passed.extend(_assignment_edge_reordering())
    passed.extend(_typed_geometry_error_boundaries())
    passed.append(_hash_snapshot_preservation())
    return passed


def main() -> int:
    try:
        passed = run_checks()
    except (CheckFailure, EmptyTypedArrayProjectionError, OSError, ValueError, KeyError, TypeError, AttributeError) as error:
        print(f"empty typed-Array plan check failed: {error}", file=sys.stderr)
        return 1
    for result in passed:
        print(f"PASS {result}")
    print(f"PASS empty typed-Array plan checks: {len(passed)} routes/guards")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
