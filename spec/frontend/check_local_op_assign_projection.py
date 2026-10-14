#!/usr/bin/env python3
"""Check the narrow source-span projection for already-bound local OpAssign."""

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
FIXTURE_ROOT = ROOT / "spec/frontend/fixtures/parser_source_span_local_op_assign"
MAIN_SOURCE = FIXTURE_ROOT / "file_scope_function_method_block.cr"
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
PIN_COMMIT = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
PIN_TREE = "730a7bb495489de56f9d9681e2f6fbcf86d64794"
PIN_COMPILER_SHA256 = "a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6"
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"
BLOCK_PARAMETER_SCHEMA = "call-block-params-v1"
BLOCK_AST_SCHEMA = "source-span-full-ast-block-v1"
VISIBILITY_SCHEMA = "visibility-receiver-method-v1"
FUNCTION_CONTROL_FLOW_SCHEMA = "source-span-function-if-while-v1"
IMPLICIT_METHOD_CALL_BLOCK_SCHEMA = "source-span-method-implicit-call-block-v1"
EXPECTED_SOURCE_SHA256 = "062cb305f0ee00ff2ef061f4049f76559acf5afb55e8b1c8e5951f21929a37ad"
EXPECTED_OPERATORS = {"+": 8, "-": 4, "*": 3}
EXPECTED_FUNCTION_SELECTOR_REFUSALS = (
    "unknown-function-control-flow-schema",
    "missing-required-block-ast-selector",
    "wrong-ast-selector-in-function-tuple",
    "extra-selector-in-function-tuple",
    "wrong-profile-with-function-control-flow-selector",
    "legacy-six-selector-explicit-else-refusal",
)
EXPECTED_FUNCTION_CONTROL_FLOW_REFUSALS = (
    "comment-is-not-authored-else",
    "string-is-not-authored-else",
    "comment-is-not-authored-if-end",
    "string-is-not-authored-if-end",
    "if-close-span-shortened",
    "if-condition-child-outside-control-span",
    "if-child-source-order-swapped",
    "extra-direct-sibling-if",
    "nested-extra-control-under-if-expression",
    "if-reparented-under-nested-expression",
    "function-moved-under-block-owner",
    "function-moved-under-nominal-method-owner",
    "live-body-expressions-outside-function-body",
    "cross-root-reused-ref-if",
    "cross-root-reused-ref-while",
    "same-root-detached-if-refused-at-consumption",
    "same-root-detached-while-refused-at-consumption",
    "retained-if-direct-emit-after-success",
    "retained-while-direct-emit-after-success",
    "retained-if-direct-emit-after-failure",
    "retained-while-direct-emit-after-failure",
    "pin-if-end-location-mutation-mismatches-with-candidate-unchanged",
)
EXPECTED_IMPLICIT_SELECTOR_REFUSALS = (
    "implicit-block-selector-omitted-from-function-profile",
    "implicit-block-selector-unknown-value",
    "implicit-block-selector-missing-block-ast",
    "implicit-block-selector-wrong-ast",
    "implicit-block-selector-extra-selector",
    "implicit-block-selector-wrong-profile",
)
EXPECTED_IMPLICIT_BLOCK_REFUSALS = (
    "implicit-call-receiver-form-without-child",
    "implicit-call-implicit-form-with-child",
    "implicit-call-name-source-mismatch",
    "implicit-call-name-span-mismatch",
    "implicit-call-authored-name-bytes-mismatch",
    "implicit-call-wrapper-span-mismatch",
    "implicit-call-nontrivia-call-block-gap",
    "implicit-block-span-mismatch",
    "implicit-block-end-span-mismatch",
    "implicit-block-authored-end-mismatch",
    "implicit-block-header-span-mismatch",
    "implicit-block-parameter-name-span-mismatch",
    "implicit-block-body-span-mismatch",
    "implicit-block-body-span-changed-at-fact-consumption",
    "implicit-call-not-direct-method-statement",
    "implicit-call-moved-under-functiondef",
    "implicit-call-moved-under-nested-block",
    "implicit-call-same-root-detached-at-fact-consumption",
    "implicit-call-same-root-reparented-at-fact-consumption",
    "implicit-call-cross-root-reused-refs-at-fact-consumption",
    "implicit-call-stale-source-at-fact-consumption",
    "implicit-call-direct-emit-after-success",
    "implicit-call-direct-emit-after-failed-project",
    "implicit-call-legacy-tuple-refusal",
    "implicit-call-extra-selector-tuple-refusal",
)
EXPECTED_SELECTED_BLOCK_OPASSIGN_FACT_REFUSALS = (
    "selected-block-opassign-missing-fact",
    "selected-block-opassign-boolean-fact",
    "selected-block-opassign-duck-fact",
    "selected-block-opassign-stale-source",
    "selected-block-opassign-foreign-active-root",
    "selected-block-opassign-active-plan-cleared-after-success",
    "selected-block-opassign-active-plan-cleared-after-failed-project",
    "selected-block-opassign-detached-child",
    "selected-block-opassign-reparented-child",
    "selected-block-opassign-block-child-index-changed",
    "selected-block-opassign-foreign-raw-node",
    "selected-block-opassign-swapped-target-value-identities",
    "selected-block-opassign-swapped-target-value-spans",
)


class CheckError(RuntimeError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckError(message)


def require_refusal_rows(rows: Any, expected_cases: tuple[str, ...], label: str) -> None:
    require(type(rows) is list, f"{label} must be a list")
    require(
        [row.get("case") for row in rows if type(row) is dict] == list(expected_cases),
        f"{label} case inventory differs",
    )
    for row in rows:
        require(
            type(row) is dict
            and set(row) == {"case", "result", "reason"}
            and type(row["case"]) is str
            and row["case"]
            and row["result"] == "rejected"
            and type(row["reason"]) is str
            and row["reason"],
            f"{label} contains a malformed refusal row",
        )


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def load_json(path: Path) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        raise CheckError(f"cannot read JSON {path}: {error}") from error


def load_normalizer() -> Any:
    spec = importlib.util.spec_from_file_location("local_op_assign_normalizer", NORMALIZER_PATH)
    require(spec is not None and spec.loader is not None, "cannot load SourceSpan normalizer")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(spec.name, None)
        raise
    return module


def walk_candidate(node: Any):
    if type(node) is not dict:
        return
    yield node
    for child in node.get("children", []):
        yield from walk_candidate(child)


def neutral_var(ref: int, name: str, span: tuple[int, int]) -> dict[str, Any]:
    return {
        "ref": ref,
        "kind": "Var",
        "span": [span[0], span[1]],
        "name": name,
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
        "children": [],
        "block_parameters": [],
    }


def candidate_node(
    ref: int,
    kind: str,
    span: tuple[int, int],
    *,
    children: list[dict[str, Any]] | None = None,
    **overrides: Any,
) -> dict[str, Any]:
    """Build a full-shape candidate row for source-owner refusal controls."""
    node: dict[str, Any] = {
        "ref": ref,
        "kind": kind,
        "span": [span[0], span[1]],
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
        "children": children or [],
        "block_parameters": [],
    }
    node.update(overrides)
    return node


def portable_node(
    ref: int,
    kind: str,
    span: tuple[int, int],
    *,
    name: str | None = None,
    children: list[dict[str, Any]] | None = None,
) -> dict[str, Any]:
    """Build the source-span producer's sparse nested-node shape."""
    node: dict[str, Any] = {
        "ref": ref,
        "kind": kind,
        "span": [span[0], span[1]],
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": children or [],
    }
    if name is not None:
        node["name"] = name
    return node


def verify_sparse_portable_node_contract(normalizer: Any) -> None:
    """Exercise the real producer's omitted-neutral-field representation."""
    module = normalizer._local_op_assign_projection_module()
    source = b"root_value = 1\nroot_value += 2\n"
    projector = normalizer.SourceSpanProjector(source)
    name = b"root_value"
    binding_start = source.index(name)
    binding_end = binding_start + len(name)
    binding_value_start = source.index(b"1", binding_end)
    binding_value_end = binding_value_start + 1
    binding_target = portable_node(2, "Var", (binding_start, binding_end), name="root_value")
    binding_value = portable_node(3, "NumberLiteral", (binding_value_start, binding_value_end))
    binding = portable_node(
        1,
        "Assign",
        (binding_start, binding_value_end),
        children=[binding_target, binding_value],
    )
    require(
        module.validate_source_root_local_binding(
            source,
            binding,
            binding["children"],
            skip_syntax_trivia=projector._skip_syntax_trivia,
        ) == "root_value",
        "sparse source-span Assign did not authenticate its direct local binding",
    )

    update_start = source.index(name, binding_end)
    update_target_end = update_start + len(name)
    operator_start = source.index(b"+=", update_target_end)
    update_value_start = source.index(b"2", operator_start + 2)
    update_value_end = update_value_start + 1
    update_target = portable_node(5, "Var", (update_start, update_target_end), name="root_value")
    update_value = portable_node(6, "NumberLiteral", (update_value_start, update_value_end))
    update = portable_node(
        4,
        "OpAssign",
        (update_start, update_value_end),
        name="+",
        children=[update_target, update_value],
    )
    update["name_span"] = [operator_start, operator_start + 2]
    projected = module.validate_local_op_assign(
        source,
        update,
        update["children"],
        (update_start, update_value_end),
        context="source-root-local-op-assign",
        skip_syntax_trivia=projector._skip_syntax_trivia,
    )
    require(projected[3] == "+", "sparse source-span OpAssign lost its exact operator")

    def rejected(label: str, action: Any, reason: str) -> None:
        try:
            action()
        except module.LocalOpAssignProjectionError as error:
            require(reason in str(error), f"{label}: wrong sparse-shape refusal: {error}")
        else:
            raise CheckError(f"{label}: sparse helper accepted unrelated candidate data")

    unknown = copy.deepcopy(update_target)
    unknown["unexpected"] = None
    rejected(
        "unknown-portable-node-field",
        lambda: module.local_var_name(source, unknown),
        "supported nested candidate node fields",
    )
    non_neutral = copy.deepcopy(update_target)
    non_neutral["header_span"] = [update_start, update_target_end]
    rejected(
        "non-neutral-portable-node-metadata",
        lambda: module.local_var_name(source, non_neutral),
        "header_span carries unrelated metadata",
    )


def verify_selector_composition_contract(normalizer: Any) -> list[str]:
    """Admit only the exact measured Block + visibility receiver composition."""
    exact = {
        "def_field_schema": DEF_SCHEMA,
        "ast_field_schema": AST_SCHEMA,
        "block_parameter_schema": BLOCK_PARAMETER_SCHEMA,
        "block_ast_schema": BLOCK_AST_SCHEMA,
        "visibility_receiver_method_schema": VISIBILITY_SCHEMA,
    }

    def validate_profile(**selectors: Any) -> None:
        profile = selectors.pop("profile", "source-span")
        normalizer.validate_fixture_profile(
            profile,
            property_schema=None,
            **selectors,
        )

    def construct_projector(**selectors: Any) -> None:
        profile = selectors.pop("profile", "source-span")
        normalizer.SourceSpanProjector(b"", profile=profile, **selectors)

    for label, action in (
        ("validate_fixture_profile", validate_profile),
        ("SourceSpanProjector", construct_projector),
    ):
        try:
            action(**exact)
        except normalizer.ProjectionError as error:
            raise CheckError(f"{label} rejected exact Block/visibility composition: {error}") from error

    controls: list[str] = []

    def rejected(label: str, selectors: dict[str, Any]) -> None:
        for api_name, action in (
            ("validate_fixture_profile", validate_profile),
            ("SourceSpanProjector", construct_projector),
        ):
            try:
                action(**selectors)
            except normalizer.ProjectionError:
                continue
            raise CheckError(f"{api_name} accepted selector control {label}")
        controls.append(label)

    rejected(
        "legacy-visibility-plus-block-parameters-without-block-ast",
        {**exact, "block_ast_schema": None},
    )
    rejected(
        "unary-not-extra-selector",
        {**exact, "unary_not_schema": "unary-not-v1"},
    )
    rejected(
        "unrelated-owner-selector",
        {**exact, "visibility_multiline_signature_schema": "visibility-multiline-signature-v1"},
    )
    rejected(
        "wrong-receiver-schema",
        {**exact, "visibility_receiver_method_schema": "visibility-receiver-method-v2"},
    )
    rejected(
        "wrong-block-schema",
        {**exact, "block_ast_schema": "source-span-full-ast-block-v2"},
    )
    rejected(
        "wrong-block-parameter-schema",
        {**exact, "block_parameter_schema": "call-block-params-v2"},
    )
    rejected(
        "wrong-def-schema",
        {**exact, "def_field_schema": "shared-types-v1"},
    )
    rejected(
        "wrong-ast-schema",
        {**exact, "ast_field_schema": "shared-types-v1"},
    )
    rejected(
        "wrong-profile",
        {"profile": "visibility-receiver-method-full-ast-v1", **exact},
    )

    # The pre-existing isolated visibility profile remains independently usable.
    isolated_visibility = {
        "def_field_schema": DEF_SCHEMA,
        "ast_field_schema": AST_SCHEMA,
        "visibility_receiver_method_schema": VISIBILITY_SCHEMA,
    }
    normalizer.validate_fixture_profile(
        "visibility-receiver-method-full-ast-v1",
        property_schema=None,
        **isolated_visibility,
    )
    normalizer.SourceSpanProjector(
        b"",
        profile="visibility-receiver-method-full-ast-v1",
        **isolated_visibility,
    )
    controls.append("isolated-visibility-profile-preserved")
    return controls


def function_control_flow_selectors(schema: str) -> dict[str, str]:
    return {
        "def_field_schema": DEF_SCHEMA,
        "ast_field_schema": AST_SCHEMA,
        "block_parameter_schema": BLOCK_PARAMETER_SCHEMA,
        "block_ast_schema": BLOCK_AST_SCHEMA,
        "visibility_receiver_method_schema": VISIBILITY_SCHEMA,
        "function_control_flow_schema": schema,
    }


def verify_function_control_flow_selector_contract(normalizer: Any) -> list[dict[str, str]]:
    """Keep the new exact tuple opt-in and reject incomplete or widened tuples."""
    exact = function_control_flow_selectors(FUNCTION_CONTROL_FLOW_SCHEMA)

    def validate_profile(**selectors: Any) -> None:
        profile = selectors.pop("profile", "source-span")
        normalizer.validate_fixture_profile(profile, property_schema=None, **selectors)

    def construct_projector(**selectors: Any) -> None:
        profile = selectors.pop("profile", "source-span")
        normalizer.SourceSpanProjector(b"", profile=profile, **selectors)

    for label, action in (
        ("validate_fixture_profile", validate_profile),
        ("SourceSpanProjector", construct_projector),
    ):
        try:
            action(**exact)
        except normalizer.ProjectionError as error:
            raise CheckError(f"{label} rejected the exact FunctionDef selector tuple: {error}") from error

    # Omitting the successor selector must retain the accepted legacy tuple.
    base = {key: value for key, value in exact.items() if key != "function_control_flow_schema"}
    for label, action in (("validate_fixture_profile", validate_profile), ("SourceSpanProjector", construct_projector)):
        try:
            action(**base)
        except normalizer.ProjectionError as error:
            raise CheckError(f"{label} changed the default six-selector tuple: {error}") from error

    controls: list[dict[str, str]] = []

    def rejected(label: str, selectors: dict[str, Any]) -> None:
        reasons: list[str] = []
        for api_name, action in (
            ("validate_fixture_profile", validate_profile),
            ("SourceSpanProjector", construct_projector),
        ):
            try:
                action(**selectors)
            except normalizer.ProjectionError as error:
                reasons.append(f"{api_name}: {error}")
            else:
                raise CheckError(f"{api_name} accepted FunctionDef selector control {label}")
        controls.append({"case": label, "result": "rejected", "reason": "; ".join(reasons)})

    rejected(
        "unknown-function-control-flow-schema",
        {**exact, "function_control_flow_schema": "source-span-function-if-while-v2"},
    )
    rejected(
        "missing-required-block-ast-selector",
        {**exact, "block_ast_schema": None},
    )
    rejected(
        "wrong-ast-selector-in-function-tuple",
        {**exact, "ast_field_schema": "shared-types-v1"},
    )
    rejected(
        "extra-selector-in-function-tuple",
        {**exact, "unary_not_schema": "unary-not-v1"},
    )
    rejected(
        "wrong-profile-with-function-control-flow-selector",
        {"profile": "visibility-receiver-method-full-ast-v1", **exact},
    )
    return controls


def implicit_method_call_block_selectors(
    schema: str = IMPLICIT_METHOD_CALL_BLOCK_SCHEMA,
) -> dict[str, str]:
    """Return the exact opt-in composition for the complete frozen root."""
    return {
        **function_control_flow_selectors(FUNCTION_CONTROL_FLOW_SCHEMA),
        "implicit_method_call_block_schema": schema,
    }


def full_source_projector(normalizer: Any, source: bytes) -> Any:
    return normalizer.SourceSpanProjector(
        source,
        **implicit_method_call_block_selectors(),
    )


def implicit_method_call_block_module(normalizer: Any) -> Any:
    """Use the helper accessor planned for the source-span normalizer."""
    return normalizer._implicit_method_call_block_projection_module()


def selected_implicit_block(module: Any, source: bytes, root: dict[str, Any]) -> tuple[Any, Any]:
    plan = module.build_implicit_method_call_block_plan(source, root)
    wrapper = plan.wrapper
    fact = plan.fact_for_wrapper(source, root, wrapper)
    require(fact is not None, "accepted root has no live implicit-call Block fact")
    require(fact.wrapper is wrapper, "implicit-call Block fact changed wrapper identity")
    require(fact.call is plan.call and fact.block is plan.block, "implicit-call Block fact changed child identities")
    return plan, fact


def require_implicit_projection_refusal(
    normalizer: Any,
    source: bytes,
    root: dict[str, Any],
    label: str,
    fragment: str | None = None,
) -> dict[str, str]:
    try:
        full_source_projector(normalizer, source).project(root)
    except normalizer.ProjectionError as error:
        if fragment is not None:
            require(fragment in str(error), f"{label}: wrong refusal: {error}")
        return {"case": label, "result": "rejected", "reason": str(error)}
    raise CheckError(f"{label}: opt-in implicit-call Block projection accepted the mutation")


def verify_implicit_method_call_block_selector_contract(
    normalizer: Any,
    source: bytes,
    root: dict[str, Any],
) -> list[dict[str, str]]:
    """Prove exact profile admission and fail-closed selector boundaries."""
    exact = implicit_method_call_block_selectors()

    def validate_profile(selectors: dict[str, Any], profile: str = "source-span") -> None:
        normalizer.validate_fixture_profile(
            profile,
            property_schema=None,
            **selectors,
        )

    def construct_projector(selectors: dict[str, Any], profile: str = "source-span") -> None:
        normalizer.SourceSpanProjector(source, profile=profile, **selectors)

    for label, action in (
        ("validate_fixture_profile", validate_profile),
        ("SourceSpanProjector", construct_projector),
    ):
        try:
            action(exact)
        except normalizer.ProjectionError as error:
            raise CheckError(f"{label} rejected the exact implicit-call Block tuple: {error}") from error

    controls: list[dict[str, str]] = []

    def rejected(label: str, selectors: dict[str, Any], profile: str = "source-span") -> None:
        reasons: list[str] = []
        for api_name, action in (
            ("validate_fixture_profile", validate_profile),
            ("SourceSpanProjector", construct_projector),
        ):
            try:
                action(selectors, profile)
            except normalizer.ProjectionError as error:
                reasons.append(f"{api_name}: {error}")
            else:
                raise CheckError(f"{api_name} accepted implicit-call Block selector control {label}")
        controls.append({"case": label, "result": "rejected", "reason": "; ".join(reasons)})

    legacy_function_tuple = function_control_flow_selectors(FUNCTION_CONTROL_FLOW_SCHEMA)
    try:
        normalizer.SourceSpanProjector(source, **legacy_function_tuple).project(copy.deepcopy(root))
    except normalizer.ProjectionError as error:
        require("CallWithBlock" in str(error), f"omitting the implicit-call selector failed outside its route: {error}")
        controls.append({
            "case": "implicit-block-selector-omitted-from-function-profile",
            "result": "rejected",
            "reason": str(error),
        })
    else:
        raise CheckError("FunctionDef tuple without the implicit-call selector projected the selected CallWithBlock")

    rejected(
        "implicit-block-selector-unknown-value",
        {**exact, "implicit_method_call_block_schema": "source-span-method-implicit-call-block-v2"},
    )
    rejected(
        "implicit-block-selector-missing-block-ast",
        {**exact, "block_ast_schema": None},
    )
    rejected(
        "implicit-block-selector-wrong-ast",
        {**exact, "ast_field_schema": "shared-types-v1"},
    )
    rejected(
        "implicit-block-selector-extra-selector",
        {**exact, "unary_not_schema": "unary-not-v1"},
    )
    rejected(
        "implicit-block-selector-wrong-profile",
        exact,
        "visibility-receiver-method-full-ast-v1",
    )
    require_refusal_rows(
        controls,
        EXPECTED_IMPLICIT_SELECTOR_REFUSALS,
        "implicit-method-call Block selector refusals",
    )
    return controls


def walk_nested_nodes(value: Any):
    """Walk AST-like nodes nested under wrapper dictionaries and lists."""
    if type(value) is dict:
        if type(value.get("kind")) is str:
            yield value
        for child in value.values():
            if type(child) in {dict, list}:
                yield from walk_nested_nodes(child)
    elif type(value) is list:
        for child in value:
            if type(child) in {dict, list}:
                yield from walk_nested_nodes(child)


def shift_candidate_byte_offsets(value: Any, threshold: int, delta: int) -> None:
    """Shift source-owned span pairs after an inserted test token."""
    if type(value) is dict:
        for key in ("span", "name_span", "end_span", "header_span"):
            pair = value.get(key)
            if type(pair) is list and len(pair) == 2 and all(type(item) is int for item in pair):
                value[key] = [item + delta if item >= threshold else item for item in pair]
        parameters = value.get("block_parameters")
        if type(parameters) is list:
            for parameter in parameters:
                if type(parameter) is dict:
                    pair = parameter.get("name_span")
                    if type(pair) is list and len(pair) == 2 and all(type(item) is int for item in pair):
                        parameter["name_span"] = [item + delta if item >= threshold else item for item in pair]
        for child in value.values():
            if type(child) in {dict, list}:
                shift_candidate_byte_offsets(child, threshold, delta)
    elif type(value) is list:
        for child in value:
            if type(child) in {dict, list}:
                shift_candidate_byte_offsets(child, threshold, delta)


def function_projector(normalizer: Any, source: bytes, schema: str) -> Any:
    require(
        schema == FUNCTION_CONTROL_FLOW_SCHEMA,
        "complete-root FunctionDef controls require the admitted source-span profile",
    )
    return normalizer.SourceSpanProjector(
        source,
        **implicit_method_call_block_selectors(IMPLICIT_METHOD_CALL_BLOCK_SCHEMA),
    )


def require_projector_refusal(
    normalizer: Any,
    source: bytes,
    root: dict[str, Any],
    label: str,
    fragment: str,
    *,
    schema: str = FUNCTION_CONTROL_FLOW_SCHEMA,
) -> dict[str, str]:
    try:
        function_projector(normalizer, source, schema).project(root)
    except normalizer.ProjectionError as error:
        require(fragment in str(error), f"{label}: wrong refusal: {error}")
        return {"case": label, "result": "rejected", "reason": str(error)}
    raise CheckError(f"{label}: source-span FunctionDef profile accepted the mutation")


def require_emit_refusal(
    normalizer: Any,
    projector: Any,
    node: dict[str, Any],
    label: str,
    fragment: str,
) -> dict[str, str]:
    try:
        projector.emit(node, context="expression")
    except normalizer.ProjectionError as error:
        require(fragment in str(error), f"{label}: wrong refusal: {error}")
        return {"case": label, "result": "rejected", "reason": str(error)}
    raise CheckError(f"{label}: retained FunctionDef control node emitted outside its live owner")


def run_function_control_flow_adversaries(
    normalizer: Any,
    source: bytes,
    root: dict[str, Any],
) -> list[dict[str, str]]:
    """Exercise the selected source-derived owner plan at its real consumers."""
    module = normalizer._function_control_flow_projection_module()
    plan = module.build_function_control_flow_plan(source, root)
    outcomes: list[dict[str, str]] = []

    def reject_root(
        label: str,
        mutated_source: bytes,
        mutated_root: dict[str, Any],
        fragment: str,
    ) -> None:
        outcomes.append(
            require_projector_refusal(
                normalizer,
                mutated_source,
                mutated_root,
                label,
                fragment,
            )
        )

    # Comment and string text that spells a control keyword is not source
    # ownership evidence.  Shift all source-backed candidate offsets after the
    # replaced token, retaining the original node identities only within the
    # copied tree used for that control.
    def source_lookalike(
        label: str,
        token_span: tuple[int, int],
        replacement: bytes,
        expected: str,
    ) -> None:
        start, end = token_span
        require(source[start:end] in {b"else", b"end"}, f"{label}: source token anchor differs")
        changed = source[:start] + replacement + source[end:]
        changed_root = copy.deepcopy(root)
        shift_candidate_byte_offsets(changed_root, end, len(replacement) - (end - start))
        reject_root(label, changed, changed_root, expected)

    source_lookalike(
        "comment-is-not-authored-else",
        (plan.else_byte, plan.else_byte + 4),
        b"# else",
        "direct If requires one authored else keyword",
    )
    source_lookalike(
        "string-is-not-authored-else",
        (plan.else_byte, plan.else_byte + 4),
        b'"else"',
        "direct If requires one authored else keyword",
    )
    close_start = plan.if_span[1] - 3
    source_lookalike(
        "comment-is-not-authored-if-end",
        (close_start, plan.if_span[1]),
        b"# end",
        "direct If closing end must match its source span",
    )
    source_lookalike(
        "string-is-not-authored-if-end",
        (close_start, plan.if_span[1]),
        b'"end"',
        "direct If span must end at its own source-authored end keyword",
    )

    shortened = copy.deepcopy(root)
    shortened_plan = module.build_function_control_flow_plan(source, shortened)
    shortened_plan.if_node["span"][1] -= 1
    reject_root(
        "if-close-span-shortened",
        source,
        shortened,
        "direct If span must end at its own source-authored end keyword",
    )

    escaped_child = copy.deepcopy(root)
    escaped_child_plan = module.build_function_control_flow_plan(source, escaped_child)
    require(escaped_child_plan.if_span[0] > 0, "If span cannot support an out-of-owner child adversary")
    escaped_child_plan.if_children[0]["span"][0] = escaped_child_plan.if_span[0] - 1
    reject_root(
        "if-condition-child-outside-control-span",
        source,
        escaped_child,
        "If child is outside If",
    )

    reordered = copy.deepcopy(root)
    reordered_plan = module.build_function_control_flow_plan(source, reordered)
    reordered_plan.if_node["children"][1], reordered_plan.if_node["children"][2] = (
        reordered_plan.if_node["children"][2],
        reordered_plan.if_node["children"][1],
    )
    reject_root(
        "if-child-source-order-swapped",
        source,
        reordered,
        "If children overlap or are unordered",
    )

    sibling = copy.deepcopy(root)
    sibling_plan = module.build_function_control_flow_plan(source, sibling)
    statements = sibling_plan.body_expressions["children"]
    while_index = statements.index(sibling_plan.while_node)
    statements.insert(while_index, copy.deepcopy(sibling_plan.if_node))
    reject_root(
        "extra-direct-sibling-if",
        source,
        sibling,
        "FunctionBody statements overlap or are unordered",
    )

    nested_control = copy.deepcopy(root)
    nested_plan = module.build_function_control_flow_plan(source, nested_control)
    condition = nested_plan.if_children[0]
    condition_children = condition.get("children")
    require(type(condition_children) is list, "fixture If condition has no child list for nested-control adversary")
    condition_children.append(
        portable_node(
            2_000_000,
            "Case",
            tuple(nested_plan.if_children[0]["span"]),
        )
    )
    reject_root(
        "nested-extra-control-under-if-expression",
        source,
        nested_control,
        "nested or extra control node is outside the FunctionDef corridor",
    )

    nested_owner = copy.deepcopy(root)
    nested_owner_plan = module.build_function_control_flow_plan(source, nested_owner)
    nested_owner_plan.body_expressions["children"].remove(nested_owner_plan.if_node)
    nested_condition = nested_owner_plan.while_children[0]
    nested_condition_children = nested_condition.setdefault("children", [])
    require(type(nested_condition_children) is list, "While condition child list is malformed")
    nested_condition_children.append(nested_owner_plan.if_node)
    reject_root(
        "if-reparented-under-nested-expression",
        source,
        nested_owner,
        "FunctionDef requires one direct If immediately followed by one direct While",
    )

    def owner_wrapper(label: str, wrapper_kind: str) -> None:
        changed_root = copy.deepcopy(root)
        changed_plan = module.build_function_control_flow_plan(source, changed_root)
        direct_children = changed_root["children"]
        function_index = direct_children.index(changed_plan.function)
        direct_children.pop(function_index)
        function_span = tuple(changed_plan.function["span"])
        if wrapper_kind == "Block":
            wrapper = portable_node(2_000_001, "Block", function_span, children=[changed_plan.function])
        else:
            method = portable_node(2_000_002, "MethodDef", function_span, children=[changed_plan.function])
            wrapper = portable_node(2_000_003, "ClassDef", function_span, children=[method])
        direct_children.insert(function_index, wrapper)
        reject_root(
            label,
            source,
            changed_root,
            "function control-flow route requires one top-level FunctionDef",
        )

    owner_wrapper("function-moved-under-block-owner", "Block")
    owner_wrapper("function-moved-under-nominal-method-owner", "ClassDef")

    # A live plan cannot survive a changed owner span, even if the selected
    # If/While dictionaries themselves retain their identities and refs.
    malformed_owner = copy.deepcopy(root)
    malformed_plan = module.build_function_control_flow_plan(source, malformed_owner)
    malformed_plan.body_expressions["span"][0] = malformed_plan.body_span[0] - 1
    live_owner_projector = function_projector(normalizer, source, FUNCTION_CONTROL_FLOW_SCHEMA)
    live_owner_projector._function_control_flow_projection_plan = malformed_plan
    live_owner_projector._active_projection_root = malformed_owner
    outcomes.append(
        require_emit_refusal(
            normalizer,
            live_owner_projector,
            malformed_plan.if_node,
            "live-body-expressions-outside-function-body",
            "FunctionDef If no longer matches its complete-root source plan",
        )
    )

    # Reusing equal integer refs from a clone is not the same root identity.
    cloned_root = copy.deepcopy(root)
    clone_plan = module.build_function_control_flow_plan(source, cloned_root)
    require(
        clone_plan.if_node.get("ref") == plan.if_node.get("ref")
        and clone_plan.while_node.get("ref") == plan.while_node.get("ref"),
        "cross-root adversary did not preserve the selected numeric refs",
    )
    cross_root_projector = function_projector(normalizer, source, FUNCTION_CONTROL_FLOW_SCHEMA)
    cross_root_projector._function_control_flow_projection_plan = plan
    cross_root_projector._active_projection_root = cloned_root
    outcomes.append(
        require_emit_refusal(
            normalizer,
            cross_root_projector,
            plan.if_node,
            "cross-root-reused-ref-if",
            "FunctionDef If no longer matches its complete-root source plan",
        )
    )
    outcomes.append(
        require_emit_refusal(
            normalizer,
            cross_root_projector,
            plan.while_node,
            "cross-root-reused-ref-while",
            "FunctionDef While no longer matches its complete-root source plan",
        )
    )

    # Reparent a selected node while the exact root and plan remain live. Both
    # actual consumers must revalidate the entire ancestry before using facts.
    detached_root = copy.deepcopy(root)
    detached_plan = module.build_function_control_flow_plan(source, detached_root)
    detached_plan.body_expressions["children"].remove(detached_plan.if_node)
    detached_root["children"].append(detached_plan.if_node)
    detached_projector = function_projector(normalizer, source, FUNCTION_CONTROL_FLOW_SCHEMA)
    detached_projector._function_control_flow_projection_plan = detached_plan
    detached_projector._active_projection_root = detached_root
    outcomes.append(
        require_emit_refusal(
            normalizer,
            detached_projector,
            detached_plan.if_node,
            "same-root-detached-if-refused-at-consumption",
            "FunctionDef If no longer matches its complete-root source plan",
        )
    )
    outcomes.append(
        require_emit_refusal(
            normalizer,
            detached_projector,
            detached_plan.while_node,
            "same-root-detached-while-refused-at-consumption",
            "FunctionDef While no longer matches its complete-root source plan",
        )
    )

    # project() must clear the owner plan after both success and failure, so a
    # retained raw node cannot be emitted directly in a later call.
    for suffix, failing in (("after-success", False), ("after-failure", True)):
        retained_projector = function_projector(normalizer, source, FUNCTION_CONTROL_FLOW_SCHEMA)
        call_root = copy.deepcopy(root) if failing else root
        if failing:
            failed_plan = module.build_function_control_flow_plan(source, call_root)
            failed_plan.if_node["span"][1] -= 1
            try:
                retained_projector.project(call_root)
            except normalizer.ProjectionError:
                pass
            else:
                raise CheckError("malformed FunctionDef projection unexpectedly succeeded")
        else:
            retained_projector.project(call_root)
        for node_name, node in (("if", plan.if_node), ("while", plan.while_node)):
            outcomes.append(
                require_emit_refusal(
                    normalizer,
                    retained_projector,
                    node,
                    f"retained-{node_name}-direct-emit-{suffix}",
                    "complete-root source plan",
                )
            )

    return outcomes


def _parent_location(root: dict[str, Any], target: dict[str, Any]) -> tuple[dict[str, Any], int]:
    matches: list[tuple[dict[str, Any], int]] = []

    def visit(node: dict[str, Any]) -> None:
        children = node.get("children")
        if type(children) is not list:
            return
        for index, child in enumerate(children):
            if child is target:
                matches.append((node, index))
            if type(child) is dict:
                visit(child)

    visit(root)
    require(len(matches) == 1, "selected CallWithBlock must have one live parent edge")
    return matches[0]


def _find_candidate_nodes(root: dict[str, Any], kind: str) -> list[dict[str, Any]]:
    return [node for node in walk_candidate(root) if node.get("kind") == kind]


def _span_pair(node: dict[str, Any], field: str) -> tuple[int, int]:
    value = node.get(field)
    require(
        type(value) is list
        and len(value) == 2
        and type(value[0]) is int
        and type(value[1]) is int
        and value[0] < value[1],
        f"candidate {node.get('kind')} {field} must be a bounded integer pair",
    )
    return value[0], value[1]


def _implicit_candidate_parts(root: dict[str, Any]) -> tuple[dict[str, Any], dict[str, Any], dict[str, Any]]:
    wrappers = _find_candidate_nodes(root, "CallWithBlock")
    require(len(wrappers) == 1, "actual root must have one CallWithBlock candidate")
    wrapper = wrappers[0]
    children = wrapper.get("children")
    require(
        type(children) is list
        and len(children) == 2
        and all(type(child) is dict for child in children)
        and children[0].get("kind") == "Call"
        and children[1].get("kind") == "Block",
        "actual CallWithBlock candidate must contain ordered Call and Block children",
    )
    return wrapper, children[0], children[1]


def _require_live_fact_refusal(
    plan: Any,
    source: bytes,
    root: dict[str, Any],
    wrapper: dict[str, Any],
    label: str,
) -> dict[str, str]:
    fact = plan.fact_for_wrapper(source, root, wrapper)
    require(fact is None, f"{label}: retained plan produced a fact for stale owner data")
    return {
        "case": label,
        "result": "rejected",
        "reason": "fact_for_wrapper returned None after source/root/owner revalidation",
    }


def run_implicit_method_call_block_adversaries(
    normalizer: Any,
    source: bytes,
    root: dict[str, Any],
) -> list[dict[str, str]]:
    """Falsify exact source/shape/owner facts through the public consumer."""
    module = implicit_method_call_block_module(normalizer)
    base_plan, base_fact = selected_implicit_block(module, source, root)
    base_wrapper = base_fact.wrapper
    base_call = base_fact.call
    base_block = base_fact.block
    outcomes: list[dict[str, str]] = []

    def changed_root(
        label: str,
        mutate: Any,
        *,
        changed_source: bytes = source,
        expected_fragment: str | None = None,
    ) -> None:
        copied_root = copy.deepcopy(root)
        wrapper, call, block = _implicit_candidate_parts(copied_root)
        mutate(copied_root, wrapper, call, block)
        outcomes.append(
            require_implicit_projection_refusal(
                normalizer,
                changed_source,
                copied_root,
                label,
                expected_fragment,
            )
        )

    def reject_owner_plan(label: str, changed_root: dict[str, Any]) -> None:
        try:
            module.build_implicit_method_call_block_plan(source, changed_root)
        except module.ImplicitMethodCallBlockProjectionError as error:
            fragment = "one CallWithBlock directly owned by the selected ordinary MethodBody"
            require(fragment in str(error), f"{label}: wrong owner refusal: {error}")
            outcomes.append({"case": label, "result": "rejected", "reason": str(error)})
            return
        raise CheckError(f"{label}: helper plan accepted CallWithBlock outside the direct MethodBody statement slot")

    changed_root(
        "implicit-call-receiver-form-without-child",
        lambda _root, _wrapper, call, _block: call.__setitem__("call_form", "Receiver"),
    )

    def implicit_with_child(_root: dict[str, Any], _wrapper: dict[str, Any], call: dict[str, Any], _block: dict[str, Any]) -> None:
        start, end = _span_pair(call, "span")
        call["children"].append(portable_node(2_100_001, "Var", (start, end), name=call["name"]))

    changed_root("implicit-call-implicit-form-with-child", implicit_with_child)
    changed_root(
        "implicit-call-name-source-mismatch",
        lambda _root, _wrapper, call, _block: call.__setitem__("name", "block_ownx"),
    )

    def name_span_mismatch(_root: dict[str, Any], _wrapper: dict[str, Any], call: dict[str, Any], _block: dict[str, Any]) -> None:
        start, end = _span_pair(call, "name_span")
        call["name_span"] = [start + 1, end]

    changed_root("implicit-call-name-span-mismatch", name_span_mismatch)

    call_name_span = _span_pair(base_call, "name_span")
    source_name = source[call_name_span[0]:call_name_span[1]]
    require(source_name == b"block_owner", "frozen implicit method name anchor changed")
    changed_name = bytearray(source)
    changed_name[call_name_span[0]] = ord("x")
    outcomes.append(
        require_implicit_projection_refusal(
            normalizer,
            bytes(changed_name),
            copy.deepcopy(root),
            "implicit-call-authored-name-bytes-mismatch",
        )
    )

    def wrapper_span_mismatch(_root: dict[str, Any], wrapper: dict[str, Any], _call: dict[str, Any], _block: dict[str, Any]) -> None:
        start, end = _span_pair(wrapper, "span")
        wrapper["span"] = [start + 1, end]

    changed_root("implicit-call-wrapper-span-mismatch", wrapper_span_mismatch)

    call_start, call_end = _span_pair(base_call, "span")
    block_start, block_end = _span_pair(base_block, "span")
    gap = source[call_end:block_start]
    require(gap and all(byte in b" \t\r\n" for byte in gap), "frozen Call/Block gap is not authored trivia")
    changed_gap = bytearray(source)
    changed_gap[call_end] = ord("!")
    outcomes.append(
        require_implicit_projection_refusal(
            normalizer,
            bytes(changed_gap),
            copy.deepcopy(root),
            "implicit-call-nontrivia-call-block-gap",
        )
    )

    def block_span_mismatch(_root: dict[str, Any], _wrapper: dict[str, Any], _call: dict[str, Any], block: dict[str, Any]) -> None:
        start, end = _span_pair(block, "span")
        block["span"] = [start, end - 1]

    changed_root("implicit-block-span-mismatch", block_span_mismatch)

    def block_end_span_mismatch(_root: dict[str, Any], _wrapper: dict[str, Any], _call: dict[str, Any], block: dict[str, Any]) -> None:
        start, end = _span_pair(block, "end_span")
        block["end_span"] = [start + 1, end]

    changed_root("implicit-block-end-span-mismatch", block_end_span_mismatch)

    block_end_start, block_end_end = _span_pair(base_block, "end_span")
    require(source[block_end_start:block_end_end] == b"end", "frozen Block end token anchor changed")
    changed_end = bytearray(source)
    changed_end[block_end_start] = ord("x")
    outcomes.append(
        require_implicit_projection_refusal(
            normalizer,
            bytes(changed_end),
            copy.deepcopy(root),
            "implicit-block-authored-end-mismatch",
        )
    )

    def header_span_mismatch(_root: dict[str, Any], _wrapper: dict[str, Any], _call: dict[str, Any], block: dict[str, Any]) -> None:
        start, end = _span_pair(block, "header_span")
        block["header_span"] = [start + 1, end]

    changed_root("implicit-block-header-span-mismatch", header_span_mismatch)

    def parameter_name_span_mismatch(_root: dict[str, Any], _wrapper: dict[str, Any], _call: dict[str, Any], block: dict[str, Any]) -> None:
        parameters = block.get("block_parameters")
        require(type(parameters) is list and len(parameters) == 1, "selected Block parameter inventory changed")
        start, end = _span_pair(parameters[0], "name_span")
        parameters[0]["name_span"] = [start + 1, end]

    changed_root("implicit-block-parameter-name-span-mismatch", parameter_name_span_mismatch)

    def body_span_mismatch(_root: dict[str, Any], _wrapper: dict[str, Any], _call: dict[str, Any], block: dict[str, Any]) -> None:
        children = block.get("children")
        require(type(children) is list and children, "selected Block body is empty")
        start, end = _span_pair(children[0], "span")
        close_start, _close_end = _span_pair(block, "end_span")
        children[0]["span"] = [start, close_start + 1]

    changed_root(
        "implicit-block-body-span-mismatch",
        body_span_mismatch,
        expected_fragment="Block body/end boundary is not source-derived",
    )

    changed_body_root = copy.deepcopy(root)
    changed_body_plan, changed_body_fact = selected_implicit_block(module, source, changed_body_root)
    changed_body_wrapper = changed_body_fact.wrapper
    changed_body = changed_body_fact.block["children"][0]
    changed_body_start, _changed_body_end = _span_pair(changed_body, "span")
    changed_body_close_start, _changed_body_close_end = _span_pair(changed_body_fact.block, "end_span")
    changed_body["span"] = [changed_body_start, changed_body_close_start + 1]
    outcomes.append(
        _require_live_fact_refusal(
            changed_body_plan,
            source,
            changed_body_root,
            changed_body_wrapper,
            "implicit-block-body-span-changed-at-fact-consumption",
        )
    )

    def nested_under_expression(_root: dict[str, Any], wrapper: dict[str, Any], _call: dict[str, Any], _block: dict[str, Any]) -> None:
        parent, index = _parent_location(_root, wrapper)
        parent["children"].pop(index)
        start, end = _span_pair(wrapper, "span")
        wrapper_parent = portable_node(2_100_002, "Call", (start, end), name="outer")
        wrapper_parent["call_form"] = "Implicit"
        wrapper_parent["name_span"] = [start, start + len("outer")]
        wrapper_parent["children"] = [wrapper]
        parent["children"].insert(index, wrapper_parent)

    changed = copy.deepcopy(root)
    wrapper, call, block = _implicit_candidate_parts(changed)
    nested_under_expression(changed, wrapper, call, block)
    reject_owner_plan("implicit-call-not-direct-method-statement", changed)

    def under_function_owner(changed_root: dict[str, Any], wrapper: dict[str, Any], _call: dict[str, Any], _block: dict[str, Any]) -> None:
        parent, index = _parent_location(changed_root, wrapper)
        require(parent.get("kind") == "Expressions", "function-owner mutation must start in MethodBody Expressions")
        original_spans = tuple(base_plan.statement_spans)
        start, end = _span_pair(wrapper, "span")
        parent["children"].pop(index)
        # This same-span Expressions node preserves source layout while making
        # the malformed owner mutation reach the direct-owner guard.
        placeholder = portable_node(2_100_004, "Expressions", (start, end))
        require(placeholder.get("kind") != "CallWithBlock", "vacated MethodBody slot must use a non-wrapper placeholder")
        parent["children"].insert(index, placeholder)
        require(
            tuple(_span_pair(child, "span") for child in parent["children"]) == original_spans,
            "same-span placeholder changed MethodBody statement span layout",
        )
        require(all(child is not wrapper for child in parent["children"]), "moved wrapper remains a direct method statement")
        wrappers_while_detached = [node for node in walk_candidate(changed_root) if node.get("kind") == "CallWithBlock"]
        require(all(node is not wrapper for node in wrappers_while_detached), "detached wrapper remains in the candidate root")
        function_defs = _find_candidate_nodes(changed_root, "FunctionDef")
        require(function_defs, "frozen candidate has no FunctionDef owner for relocation control")
        function_defs[0].setdefault("children", []).append(wrapper)
        wrappers_after_move = [node for node in walk_candidate(changed_root) if node.get("kind") == "CallWithBlock"]
        require(
            len(wrappers_after_move) == 1 and wrappers_after_move[0] is wrapper,
            "moved wrapper must be the exactly one global CallWithBlock after relocation",
        )

    changed = copy.deepcopy(root)
    wrapper, call, block = _implicit_candidate_parts(changed)
    under_function_owner(changed, wrapper, call, block)
    reject_owner_plan("implicit-call-moved-under-functiondef", changed)

    def under_nested_block(changed_root: dict[str, Any], wrapper: dict[str, Any], _call: dict[str, Any], _block: dict[str, Any]) -> None:
        parent, index = _parent_location(changed_root, wrapper)
        parent["children"].pop(index)
        start, end = _span_pair(wrapper, "span")
        nested = candidate_node(
            2_100_003,
            "Block",
            (start, end),
            children=[wrapper],
            end_span=[end - 3, end],
            header_span=None,
            block_parameters=[],
        )
        parent["children"].insert(index, nested)

    changed = copy.deepcopy(root)
    wrapper, call, block = _implicit_candidate_parts(changed)
    under_nested_block(changed, wrapper, call, block)
    reject_owner_plan("implicit-call-moved-under-nested-block", changed)

    # These two controls test fail-closed invalidation after mutating a live
    # root. Removing the wrapper leaves a source-layout gap, so they are not
    # pure owner-isolation adversaries; the preceding span-preserving case is.
    detached_root = copy.deepcopy(root)
    detached_plan, detached_fact = selected_implicit_block(module, source, detached_root)
    detached_wrapper = detached_fact.wrapper
    detached_parent, detached_index = _parent_location(detached_root, detached_wrapper)
    detached_parent["children"].pop(detached_index)
    outcomes.append(
        _require_live_fact_refusal(
            detached_plan,
            source,
            detached_root,
            detached_wrapper,
            "implicit-call-same-root-detached-at-fact-consumption",
        )
    )

    reparented_root = copy.deepcopy(root)
    reparented_plan, reparented_fact = selected_implicit_block(module, source, reparented_root)
    reparented_wrapper = reparented_fact.wrapper
    reparented_parent, reparented_index = _parent_location(reparented_root, reparented_wrapper)
    reparented_parent["children"].pop(reparented_index)
    function_defs = _find_candidate_nodes(reparented_root, "FunctionDef")
    require(function_defs, "frozen candidate has no FunctionDef for live reparenting control")
    function_defs[0].setdefault("children", []).append(reparented_wrapper)
    outcomes.append(
        _require_live_fact_refusal(
            reparented_plan,
            source,
            reparented_root,
            reparented_wrapper,
            "implicit-call-same-root-reparented-at-fact-consumption",
        )
    )

    cross_root = copy.deepcopy(root)
    cross_wrapper, cross_call, cross_block = _implicit_candidate_parts(cross_root)
    require(
        cross_wrapper.get("ref") == base_wrapper.get("ref")
        and cross_call.get("ref") == base_call.get("ref")
        and cross_block.get("ref") == base_block.get("ref"),
        "cross-root replay control must retain equal candidate refs",
    )
    outcomes.append(
        _require_live_fact_refusal(
            base_plan,
            source,
            cross_root,
            cross_wrapper,
            "implicit-call-cross-root-reused-refs-at-fact-consumption",
        )
    )

    stale_source = bytearray(source)
    stale_source[call_start] = ord("x")
    outcomes.append(
        _require_live_fact_refusal(
            base_plan,
            bytes(stale_source),
            root,
            base_wrapper,
            "implicit-call-stale-source-at-fact-consumption",
        )
    )

    for suffix, should_fail in (("after-success", False), ("after-failed-project", True)):
        retained_root = copy.deepcopy(root)
        retained_wrapper, _retained_call, retained_block = _implicit_candidate_parts(retained_root)
        projector = full_source_projector(normalizer, source)
        if should_fail:
            body = retained_block.get("children")
            require(type(body) is list and len(body) == 1, "selected Block body inventory changed")
            operation = body[0]
            require(operation.get("kind") == "OpAssign", "selected Block body is no longer an OpAssign")
            operation["name"] = "?"
            try:
                projector.project(retained_root)
            except normalizer.ProjectionError as error:
                require(
                    "operator must be one of +=, -=, or *=" in str(error),
                    f"failed-project lifecycle control failed before the intended late OpAssign emitter: {error}",
                )
            else:
                raise CheckError("malformed Block-body OpAssign unexpectedly projected")
        else:
            projector.project(retained_root)
        try:
            projector.emit(retained_wrapper, context="method-statement")
        except normalizer.ProjectionError as error:
            outcomes.append({
                "case": f"implicit-call-direct-emit-{suffix}",
                "result": "rejected",
                "reason": str(error),
            })
        else:
            raise CheckError(f"{suffix}: retained CallWithBlock emitted without a live complete-root plan")

    # The implicit selector is not a compatibility alias for either the old
    # Block/visibility tuple or an otherwise exact tuple with extra selectors.
    legacy = {
        **function_control_flow_selectors(FUNCTION_CONTROL_FLOW_SCHEMA),
        "implicit_method_call_block_schema": IMPLICIT_METHOD_CALL_BLOCK_SCHEMA,
        "function_control_flow_schema": None,
    }
    try:
        normalizer.validate_fixture_profile("source-span", property_schema=None, **legacy)
    except normalizer.ProjectionError as error:
        outcomes.append({
            "case": "implicit-call-legacy-tuple-refusal",
            "result": "rejected",
            "reason": str(error),
        })
    else:
        raise CheckError("implicit-call selector accepted a legacy tuple without FunctionDef control flow")

    extra = implicit_method_call_block_selectors()
    extra["unary_not_schema"] = "unary-not-v1"
    try:
        full_source_projector(normalizer, source).__class__(source, **extra)
    except normalizer.ProjectionError as error:
        outcomes.append({
            "case": "implicit-call-extra-selector-tuple-refusal",
            "result": "rejected",
            "reason": str(error),
        })
    else:
        raise CheckError("implicit-call selector accepted a tuple widened with unary-not")

    require_refusal_rows(
        outcomes,
        EXPECTED_IMPLICIT_BLOCK_REFUSALS,
        "implicit-method-call Block source/owner/lifecycle refusals",
    )
    return outcomes


def run_selected_block_opassign_fact_adversaries(
    normalizer: Any,
    source: bytes,
    root: dict[str, Any],
) -> list[dict[str, str]]:
    """Consume retained selected-child facts and require refusal after each invalidation."""
    block_module = implicit_method_call_block_module(normalizer)
    op_module = normalizer._local_op_assign_projection_module()
    outcomes: list[dict[str, str]] = []
    refusal = "method-block OpAssign requires its exact live selected Block-child fact"

    def state() -> tuple[Any, dict[str, Any], dict[str, Any], Any, Any]:
        current_root = copy.deepcopy(root)
        plan = block_module.build_implicit_method_call_block_plan(source, current_root)
        direct_ops = [child for child in plan.block_children if child.get("kind") == "OpAssign"]
        require(len(direct_ops) == 1, "frozen selected Block must have one direct OpAssign child")
        raw = direct_ops[0]
        fact = plan.fact_for_local_op_assign(source, current_root, raw)
        require(fact is not None, "frozen selected Block OpAssign has no source-derived child fact")
        projector = full_source_projector(normalizer, source)
        projector._active_projection_root = current_root
        projector._implicit_method_call_block_projection_plan = plan
        return plan, current_root, raw, fact, projector

    def consume(
        label: str,
        projector: Any,
        raw: dict[str, Any],
        fact: Any,
        *,
        expected: str = refusal,
    ) -> None:
        children = raw.get("children")
        span_value = raw.get("span")
        span = tuple(span_value) if type(span_value) is list else (-1, -1)
        try:
            op_module.project_local_op_assign(
                projector,
                raw,
                children,
                span,
                context="method-block-statement",
                selected_block_fact=fact,
            )
        except op_module.LocalOpAssignProjectionError as error:
            require(expected in str(error), f"{label}: wrong selected-fact refusal: {error}")
            outcomes.append({"case": label, "result": "rejected", "reason": str(error)})
        else:
            raise CheckError(f"{label}: invalid or stale selected-child fact was accepted")

    def project_and_retain_live_fact(
        projector: Any,
        project_root: dict[str, Any],
    ) -> tuple[list[tuple[dict[str, Any], Any]], Any]:
        """Retain facts issued inside the real project call, then restore the seam."""
        original = op_module.project_local_op_assign
        retained: list[tuple[dict[str, Any], Any]] = []

        def retaining_projector(*args: Any, **kwargs: Any) -> Any:
            if kwargs.get("context") == "method-block-statement":
                raw_node = args[1] if len(args) > 1 else None
                fact_value = kwargs.get("selected_block_fact")
                if type(raw_node) is dict and fact_value is not None:
                    retained.append((raw_node, fact_value))
            return original(*args, **kwargs)

        op_module.project_local_op_assign = retaining_projector
        try:
            projector.project(project_root)
        except normalizer.ProjectionError as error:
            return retained, error
        finally:
            op_module.project_local_op_assign = original
        require(len(retained) == 1, "real project must issue exactly one selected Block-child fact")
        return retained, None

    # The full-root positive in main() is the matching acceptance witness. These
    # controls pass retained facts directly to the same local helper after each
    # authority, owner, identity, or source-boundary mutation.
    plan, _root, raw, fact, projector = state()
    consume("selected-block-opassign-missing-fact", projector, raw, None)
    consume("selected-block-opassign-boolean-fact", projector, raw, True)

    class DuckFact:
        pass

    consume("selected-block-opassign-duck-fact", projector, raw, DuckFact())

    plan, current_root, raw, fact, projector = state()
    changed_source = bytearray(source)
    changed_source[0] = ord("#") if changed_source[0] != ord("#") else ord("!")
    projector.source = bytes(changed_source)
    consume("selected-block-opassign-stale-source", projector, raw, fact)

    plan, current_root, raw, fact, projector = state()
    projector._active_projection_root = copy.deepcopy(current_root)
    consume("selected-block-opassign-foreign-active-root", projector, raw, fact)

    current_root = copy.deepcopy(root)
    projector = full_source_projector(normalizer, source)
    retained, project_error = project_and_retain_live_fact(projector, current_root)
    require(project_error is None, f"successful fact-lifecycle project failed: {project_error}")
    require(
        projector._implicit_method_call_block_projection_plan is None
        and projector._active_projection_root is None,
        "successful complete-root projection retained its selected Block plan",
    )
    retained_raw, retained_fact = retained[0]
    consume(
        "selected-block-opassign-active-plan-cleared-after-success",
        projector,
        retained_raw,
        retained_fact,
    )

    failed_root = copy.deepcopy(root)
    failed_plan = block_module.build_implicit_method_call_block_plan(source, failed_root)
    failed_ops = [child for child in failed_plan.block_children if child.get("kind") == "OpAssign"]
    require(len(failed_ops) == 1, "failed-project control must target the selected direct Block OpAssign")
    failed_raw = failed_ops[0]
    original_name = failed_raw.get("name")
    failed_raw["name"] = "?"
    projector = full_source_projector(normalizer, source)
    retained_failure, project_error = project_and_retain_live_fact(projector, failed_root)
    require(
        isinstance(project_error, normalizer.ProjectionError)
        and "operator must be one of +=, -=, or *=" in str(project_error),
        f"failed-project selected-fact lifecycle control missed the intended operator refusal: {project_error}",
    )
    require(
        projector._implicit_method_call_block_projection_plan is None
        and projector._active_projection_root is None,
        "failed complete-root projection retained its selected Block plan",
    )
    require(
        len(retained_failure) == 1 and retained_failure[0][0] is failed_raw,
        "failed project must issue the selected fact before the later operator refusal",
    )
    failed_raw["name"] = original_name
    consume(
        "selected-block-opassign-active-plan-cleared-after-failed-project",
        projector,
        failed_raw,
        retained_failure[0][1],
    )

    plan, current_root, raw, fact, projector = state()
    plan.block["children"].remove(raw)
    consume("selected-block-opassign-detached-child", projector, raw, fact)

    plan, current_root, raw, fact, projector = state()
    plan.block["children"].remove(raw)
    plan.expressions["children"].append(raw)
    consume("selected-block-opassign-reparented-child", projector, raw, fact)

    plan, current_root, raw, fact, projector = state()
    # Duplicate insertion changes the selected child's direct index and makes
    # the retained fact ambiguous; no new fact is issued after the mutation.
    plan.block["children"].insert(0, copy.deepcopy(raw))
    consume("selected-block-opassign-block-child-index-changed", projector, raw, fact)

    plan, current_root, raw, fact, projector = state()
    # A shallow unattached copy preserves every payload, ref, span, and child
    # object while changing only the raw dictionary identity. Equality alone
    # must not let it consume a fact issued for the selected node.
    foreign = dict(raw)
    require(
        foreign == raw
        and foreign is not raw
        and foreign.get("children") is raw.get("children")
        and foreign.get("span") is raw.get("span"),
        "foreign raw-node control must be equal and shallowly identity-distinct",
    )
    consume("selected-block-opassign-foreign-raw-node", projector, foreign, fact)

    plan, current_root, raw, fact, projector = state()
    raw["children"][:] = reversed(raw["children"])
    consume("selected-block-opassign-swapped-target-value-identities", projector, raw, fact)

    plan, current_root, raw, fact, projector = state()
    target, value = raw["children"]
    target["span"], value["span"] = value["span"], target["span"]
    consume("selected-block-opassign-swapped-target-value-spans", projector, raw, fact)

    require_refusal_rows(
        outcomes,
        EXPECTED_SELECTED_BLOCK_OPASSIGN_FACT_REFUSALS,
        "selected Block local OpAssign fact refusals",
    )
    return outcomes


def verify_implicit_method_call_block_positive(projected: dict[str, Any]) -> dict[str, Any]:
    calls = [
        node
        for node in walk_nested_nodes(projected.get("ast"))
        if node.get("kind") == "Crystal::Call"
        and type(node.get("fields")) is dict
        and node["fields"].get("name") == "block_owner"
    ]
    require(len(calls) == 1, "projected whole root must contain exactly one block_owner Call")
    call = calls[0]
    fields = call["fields"]
    edges = [child.get("edge") for child in call.get("children", []) if type(child) is dict]
    require(fields.get("has_obj") is False, "implicit method Call must have has_obj false")
    require(fields.get("has_block") is True, "implicit method Call must preserve has_block true")
    require(edges == ["block"], f"implicit method Call must have one block edge and no obj edge: {edges}")
    return {
        "case": "implicit-method-call-block-positive",
        "result": "matched",
        "name": fields["name"],
        "has_obj": False,
        "obj_edge_present": False,
        "block_edge_count": 1,
    }


def verify_implicit_method_call_block_pin_independence(
    normalizer: Any,
    wire_path: Path,
    fixture_path: Path,
    source: bytes,
    root: dict[str, Any],
    fixture: dict[str, Any],
) -> dict[str, str]:
    before = full_source_projector(normalizer, source).project(copy.deepcopy(root))
    changed_fixture = copy.deepcopy(fixture)
    pin_calls = [
        node
        for node in walk_nested_nodes(changed_fixture.get("pin", {}).get("ast"))
        if node.get("kind") == "Crystal::Call"
        and type(node.get("fields")) is dict
        and node["fields"].get("name") == "block_owner"
    ]
    require(len(pin_calls) == 1, "Pin fixture must contain one selected block_owner Call")
    pin_call = pin_calls[0]
    require(pin_call["fields"].get("has_obj") is False, "Pin implicit Call no longer has no receiver")
    require(pin_call["fields"].get("has_block") is True, "Pin implicit Call no longer owns a Block")
    pin_call["fields"]["has_obj"] = True

    with tempfile.TemporaryDirectory(prefix="implicit-method-call-block-pin-") as temporary_directory:
        changed_path = Path(temporary_directory) / "mutated-pin-fixture.json"
        changed_path.write_text(json.dumps(changed_fixture, ensure_ascii=False), encoding="utf-8")
        try:
            normalizer.compare_files(
                wire_path,
                changed_path,
                profile="source-span",
                **implicit_method_call_block_selectors(),
            )
        except normalizer.ProjectionError as error:
            require("has_obj" in str(error), f"Pin-only has_obj mutation failed outside recursive comparison: {error}")
            mismatch = str(error)
        else:
            raise CheckError("Pin-only has_obj mutation unexpectedly matched the candidate projection")

    after = full_source_projector(normalizer, source).project(copy.deepcopy(root))
    require(before["ast"] == after["ast"], "Pin-only metadata mutation changed candidate AST derivation")
    require(
        before["candidate_refs_seen"] == after["candidate_refs_seen"]
        and before["candidate_ref_ids"] == after["candidate_ref_ids"],
        "Pin-only metadata mutation changed candidate reference accounting",
    )
    return {
        "case": "implicit-call-pin-metadata-mutation-mismatches-candidate-unchanged",
        "result": "mismatch",
        "reason": mismatch,
    }


def verify_legacy_no_else_refusal(normalizer: Any, wire_path: Path, fixture_path: Path) -> dict[str, str]:
    """The old exact tuple must still reject the explicit-else Pin If."""
    try:
        normalizer.compare_files(
            wire_path,
            fixture_path,
            profile="source-span",
            def_field_schema=DEF_SCHEMA,
            ast_field_schema=AST_SCHEMA,
            block_parameter_schema=BLOCK_PARAMETER_SCHEMA,
            block_ast_schema=BLOCK_AST_SCHEMA,
            visibility_receiver_method_schema=VISIBILITY_SCHEMA,
        )
    except normalizer.ProjectionError as error:
        require(
            "shared-types-v1 no-else contract" in str(error),
            f"legacy no-else profile failed for a different reason: {error}",
        )
        return {
            "case": "legacy-six-selector-explicit-else-refusal",
            "result": "rejected",
            "reason": str(error),
        }
    raise CheckError("legacy six-selector comparison accepted the explicit-else FunctionDef If")


def verify_pin_close_metadata_independence(
    normalizer: Any,
    wire_path: Path,
    source: bytes,
    root: dict[str, Any],
    fixture: dict[str, Any],
) -> dict[str, str]:
    """A Pin close mutation mismatches equality without changing candidate derivation."""
    module = normalizer._function_control_flow_projection_module()
    plan = module.build_function_control_flow_plan(source, root)
    position_map = normalizer.PositionMap(source)
    expected_else = position_map.at(plan.else_byte)
    pin_ifs = [
        node
        for node in walk_nested_nodes(fixture.get("pin", {}).get("ast"))
        if node.get("kind") == "Crystal::If"
        and type(node.get("fields")) is dict
        and node["fields"].get("else_location") == expected_else
    ]
    require(len(pin_ifs) == 1, "Pin fixture must contain one If at the source-derived else location")

    before = function_projector(normalizer, source, FUNCTION_CONTROL_FLOW_SCHEMA).project(copy.deepcopy(root))
    changed_fixture = copy.deepcopy(fixture)
    changed_pin_ifs = [
        node
        for node in walk_nested_nodes(changed_fixture["pin"]["ast"])
        if node.get("kind") == "Crystal::If"
        and type(node.get("fields")) is dict
        and node["fields"].get("else_location") == expected_else
    ]
    require(len(changed_pin_ifs) == 1, "copied Pin fixture lost its selected If")
    changed_pin_ifs[0]["end_location"] = position_map.at(plan.if_span[1])

    with tempfile.TemporaryDirectory(prefix="local-op-assign-pin-close-") as temporary_directory:
        changed_path = Path(temporary_directory) / "mutated-pin-fixture.json"
        changed_path.write_text(json.dumps(changed_fixture, ensure_ascii=False), encoding="utf-8")
        try:
            normalizer.compare_files(
                wire_path,
                changed_path,
                profile="source-span",
                **implicit_method_call_block_selectors(),
            )
        except normalizer.ProjectionError as error:
            require("end_location" in str(error), f"Pin close mutation failed outside recursive equality: {error}")
            mismatch = str(error)
        else:
            raise CheckError("altered Pin If end_location did not fail whole-AST comparison")

    after = function_projector(normalizer, source, FUNCTION_CONTROL_FLOW_SCHEMA).project(copy.deepcopy(root))
    require(before["ast"] == after["ast"], "Pin metadata mutation changed candidate AST derivation")
    require(
        before["candidate_refs_seen"] == after["candidate_refs_seen"]
        and before["candidate_ref_ids"] == after["candidate_ref_ids"],
        "Pin metadata mutation changed candidate ref accounting",
    )
    return {
        "case": "pin-if-end-location-mutation-mismatches-with-candidate-unchanged",
        "result": "rejected",
        "reason": mismatch,
    }


def synthetic_root(source: bytes, *, binding_name: str, declaration_before_op: bool) -> dict[str, Any]:
    """Build only adversarial source-owner rows; never used as Pin evidence."""
    binding_start = source.index(binding_name.encode("ascii"))
    binding_end = binding_start + len(binding_name)
    number_start = source.index(b"6", binding_end)
    assign_end = number_start + 1
    target_start = source.rindex(b"top_value")
    target_end = target_start + len(b"top_value")
    operator_start = source.index(b"+=", target_end)
    value_start = operator_start + 2
    while source[value_start : value_start + 1] == b" ":
        value_start += 1
    value_end = value_start + 1
    class_start = source.index(b"class ")
    class_end = source.index(b"end", class_start) + 3

    assign_target = neutral_var(2, binding_name, (binding_start, binding_end))
    op_target = neutral_var(5, "top_value", (target_start, target_end))
    number = candidate_node(3, "NumberLiteral", (number_start, assign_end))
    rhs = candidate_node(6, "NumberLiteral", (value_start, value_end))
    assignment = candidate_node(
        1,
        "Assign",
        (binding_start, assign_end),
        children=[assign_target, number],
    )
    op_assign = candidate_node(
        4,
        "OpAssign",
        (target_start, value_end),
        children=[op_target, rhs],
        name="+",
        name_span=[operator_start, operator_start + 2],
    )
    nominal = candidate_node(7, "ClassDef", (class_start, class_end))
    ordered = [assignment, nominal, op_assign] if declaration_before_op else [assignment, op_assign, nominal]
    return {
        "ref": 0,
        "kind": "Expressions",
        "span": [0, ordered[-1]["span"][1]],
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": ordered,
    }


def synthetic_function_after_nominal_root(source: bytes) -> dict[str, Any]:
    binding_start = source.index(b"top_value")
    binding_end = binding_start + len(b"top_value")
    assign_operator = source.index(b"=", binding_end)
    number_start = source.index(b"6", assign_operator + 1)
    number_end = number_start + 1
    assignment = candidate_node(
        1,
        "Assign",
        (binding_start, number_end),
        children=[
            neutral_var(2, "top_value", (binding_start, binding_end)),
            candidate_node(3, "NumberLiteral", (number_start, number_end)),
        ],
    )

    class_start = source.index(b"class C")
    class_end = source.index(b"end", class_start) + len(b"end")
    class_node = candidate_node(4, "ClassDef", (class_start, class_end))

    function_start = source.index(b"def after")
    function_end = source.index(b"end", function_start) + len(b"end")
    function_node = candidate_node(5, "FunctionDef", (function_start, function_end))

    module_start = source.index(b"module M")
    module_end = source.index(b"end", module_start) + len(b"end")
    module_node = candidate_node(6, "ModuleDef", (module_start, module_end))
    ordered = [assignment, class_node, function_node, module_node]
    return {
        "ref": 0,
        "kind": "Expressions",
        "span": [binding_start, ordered[-1]["span"][1]],
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": ordered,
    }


def expect_projection_rejection(
    normalizer: Any,
    source: bytes,
    root: dict[str, Any],
    fragment: str,
    *,
    function_control_flow_schema: str | None = None,
    implicit_method_call_block_schema: str | None = None,
) -> str:
    selectors = {
        "def_field_schema": DEF_SCHEMA,
        "ast_field_schema": AST_SCHEMA,
        "block_parameter_schema": BLOCK_PARAMETER_SCHEMA,
        "block_ast_schema": BLOCK_AST_SCHEMA,
        "visibility_receiver_method_schema": VISIBILITY_SCHEMA,
    }
    if function_control_flow_schema is not None:
        selectors["function_control_flow_schema"] = function_control_flow_schema
    if implicit_method_call_block_schema is not None:
        selectors["implicit_method_call_block_schema"] = implicit_method_call_block_schema
    try:
        normalizer.SourceSpanProjector(
            source,
            **selectors,
        ).project(root)
    except normalizer.ProjectionError as error:
        require(fragment in str(error), f"wrong projection refusal: {error}")
        return str(error)
    raise CheckError(f"projection accepted adversarial root; expected {fragment!r}")


def run_composed_shape_adversaries(
    normalizer: Any,
    source: bytes,
    root: dict[str, Any],
    *,
    function_control_flow_schema: str,
) -> list[dict[str, str]]:
    """Refuse four mutations under the positively admitted complete-root profile."""
    blocks = [node for node in walk_candidate(root) if node.get("kind") == "Block"]
    wrappers = [node for node in walk_candidate(root) if node.get("kind") == "VisibilityModifier"]
    require(len(blocks) == 1, "actual candidate must contain exactly one composed Block")
    require(len(wrappers) == 1, "actual candidate must contain exactly one visibility wrapper")
    block = blocks[0]
    parameters = block.get("block_parameters")
    require(
        type(parameters) is list and len(parameters) == 1 and type(parameters[0]) is dict,
        "actual Block parameter fixture shape differs",
    )
    require(
        set(parameters[0]) == {"name", "name_span"}
        and block.get("header_span") is not None,
        "actual parameterized Block is not the expected complete candidate shape",
    )
    wrapper_children = wrappers[0].get("children")
    require(type(wrapper_children) is list and len(wrapper_children) == 1, "actual visibility wrapper shape differs")
    require(wrapper_children[0].get("kind") == "MethodDef", "actual visibility wrapper child differs")
    method_children = wrapper_children[0].get("children")
    require(type(method_children) is list and len(method_children) == 3, "actual wrapped MethodDef shape differs")
    receiver = method_children[0]
    require(receiver.get("kind") == "MethodSelfReceiver" and receiver.get("value") == "self", "actual wrapped receiver fixture differs")
    receiver_span = receiver.get("span")
    require(
        type(receiver_span) is list
        and len(receiver_span) == 2
        and all(type(value) is int for value in receiver_span)
        and receiver_span[1] - receiver_span[0] >= 2
        and receiver_span[1] <= len(source),
        "actual wrapped receiver span is not a bounded integer pair",
    )

    mutations = (
        (
            "actual-root-block-parameter-missing-name-span",
            lambda candidate_block, candidate_receiver: candidate_block["block_parameters"][0].pop("name_span"),
            "each block_parameters entry must contain exactly name and name_span",
        ),
        (
            "actual-root-parameterized-block-null-header",
            lambda candidate_block, candidate_receiver: candidate_block.__setitem__("header_span", None),
            "parameterized Block requires an exact half-open header_span",
        ),
        (
            "actual-root-wrapped-receiver-value",
            lambda candidate_block, candidate_receiver: candidate_receiver.__setitem__("value", "other"),
            "visibility-wrapped receiver must be the exact self leaf",
        ),
        (
            "actual-root-wrapped-receiver-source-span",
            lambda candidate_block, candidate_receiver: candidate_receiver.__setitem__(
                "span", [receiver_span[0], receiver_span[1] - 1],
            ),
            "wrapped MethodDef receiver must own the exact self token",
        ),
    )
    outcomes: list[dict[str, str]] = []
    for label, mutate, expected in mutations:
        mutated_root = copy.deepcopy(root)
        mutated_blocks = [node for node in walk_candidate(mutated_root) if node.get("kind") == "Block"]
        mutated_wrappers = [node for node in walk_candidate(mutated_root) if node.get("kind") == "VisibilityModifier"]
        require(len(mutated_blocks) == 1 and len(mutated_wrappers) == 1, "deep-copied candidate lost composed nodes")
        copied_method = mutated_wrappers[0]["children"][0]
        copied_receiver = copied_method["children"][0]
        mutate(mutated_blocks[0], copied_receiver)
        reason = expect_projection_rejection(
            normalizer,
            source,
            mutated_root,
            expected,
            function_control_flow_schema=function_control_flow_schema,
            implicit_method_call_block_schema=IMPLICIT_METHOD_CALL_BLOCK_SCHEMA,
        )
        outcomes.append({"case": label, "result": "rejected", "reason": reason})
    return outcomes


def run_adversaries(
    normalizer: Any,
    source: bytes,
    root: dict[str, Any],
    *,
    function_control_flow_schema: str,
) -> list[dict[str, str]]:
    operations = [node for node in walk_candidate(root) if node.get("kind") == "OpAssign"]
    require(operations, "candidate tree contains no OpAssign rows for adversarial checks")
    target_op = operations[0]
    projector = lambda src: normalizer.SourceSpanProjector(
        src,
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
        block_parameter_schema=BLOCK_PARAMETER_SCHEMA,
        block_ast_schema=BLOCK_AST_SCHEMA,
        visibility_receiver_method_schema=VISIBILITY_SCHEMA,
        function_control_flow_schema=function_control_flow_schema,
        implicit_method_call_block_schema=IMPLICIT_METHOD_CALL_BLOCK_SCHEMA,
    )
    outcomes: list[dict[str, str]] = []

    def reject_emit(label: str, node: dict[str, Any], src: bytes, context: str, expected: str | None = None) -> None:
        try:
            projector(src).emit(node, context=context)
        except normalizer.ProjectionError as error:
            if expected is not None:
                require(expected in str(error), f"{label}: wrong refusal: {error}")
            outcomes.append({"case": label, "result": "rejected", "reason": str(error)})
        else:
            raise CheckError(f"{label}: forged local OpAssign was accepted")

    forged_target = copy.deepcopy(target_op)
    forged_target["children"][0]["name"] = "other_local"
    reject_emit("target-name-source-mismatch", forged_target, source, "method-statement", "exact source span")

    forged_operator = copy.deepcopy(target_op)
    forged_operator["name"] = {"+": "-", "-": "+", "*": "+"}[target_op["name"]]
    reject_emit("operator-lexeme-mismatch", forged_operator, source, "method-statement", "exact operator token")

    forged_anchor = copy.deepcopy(target_op)
    forged_anchor["name_span"] = [target_op["name_span"][0] + 1, target_op["name_span"][1] + 1]
    reject_emit("operator-anchor-mismatch", forged_anchor, source, "method-statement", "exact operator token")

    forged_slot = copy.deepcopy(target_op)
    forged_slot["children"][0]["kind"] = "ClassVariable"
    reject_emit("non-Var-target", forged_slot, source, "method-statement")

    forged_metadata = copy.deepcopy(target_op)
    forged_metadata["value"] = "ignored"
    reject_emit("unrelated-node-metadata", forged_metadata, source, "method-statement", "local OpAssign.value carries unrelated metadata")

    empty_value = copy.deepcopy(target_op)
    empty_value["children"][1]["kind"] = "Nop"
    reject_emit("empty-value", empty_value, source, "method-statement", "nonempty value")

    reject_emit("nominal-context", copy.deepcopy(target_op), source, "nominal", "outside an admitted local expression context")

    op_span = target_op["name_span"]
    changed_source = bytearray(source)
    changed_source[op_span[0]] = ord("-") if changed_source[op_span[0]] != ord("-") else ord("+")
    reject_emit("source-token-changed", copy.deepcopy(target_op), bytes(changed_source), "method-statement", "exact operator token")

    missing_source = b"other_val = 6\ntop_value += 2\nclass C\nend\n"
    expect_projection_rejection(
        normalizer,
        missing_source,
        synthetic_root(missing_source, binding_name="other_val", declaration_before_op=False),
        "earlier direct simple Var binding",
    )
    outcomes.append({"case": "missing-prior-binding", "result": "rejected", "reason": "source-root binding set"})

    compound_source = b"top_value += 6\ntop_value += 2\nclass C\nend\n"
    expect_projection_rejection(
        normalizer,
        compound_source,
        synthetic_root(compound_source, binding_name="top_value", declaration_before_op=False),
        "source-root binding must own one exact = token",
    )
    outcomes.append({"case": "forged-binding-from-opassign", "result": "rejected", "reason": "source-owned direct = token"})

    late_source = b"top_value = 6\nclass C\nend\ntop_value += 2\n"
    expect_projection_rejection(
        normalizer,
        late_source,
        synthetic_root(late_source, binding_name="top_value", declaration_before_op=True),
        "file-scope Expressions is outside the binding/update, typed-function, and nominal corridor",
    )
    outcomes.append({"case": "opassign-after-declaration", "result": "rejected", "reason": "source-root declaration order"})

    function_after_source = b"top_value = 6\nclass C\nend\ndef after : Int32\n  1\nend\nmodule M\nend\n"
    expect_projection_rejection(
        normalizer,
        function_after_source,
        synthetic_function_after_nominal_root(function_after_source),
        "file-scope Expressions is outside the binding/update, typed-function, and nominal corridor",
    )
    outcomes.append({"case": "function-after-nominal", "result": "rejected", "reason": "file-scope declaration order"})
    return outcomes


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("candidate_wire", type=Path)
    parser.add_argument("pin_fixture", type=Path)
    parser.add_argument("source", type=Path)
    parser.add_argument(
        "--function-control-flow-schema",
        choices=(FUNCTION_CONTROL_FLOW_SCHEMA,),
        required=True,
        help="opt in to the exact source-span FunctionDef If/While comparison profile",
    )
    parser.add_argument(
        "--implicit-method-call-block-schema",
        choices=(IMPLICIT_METHOD_CALL_BLOCK_SCHEMA,),
        required=True,
        help="opt in to the exact source-span implicit method-call Block composition",
    )
    args = parser.parse_args()
    normalizer = load_normalizer()
    verify_sparse_portable_node_contract(normalizer)

    wire_path = args.candidate_wire.resolve(strict=True)
    fixture_path = args.pin_fixture.resolve(strict=True)
    source_path = args.source.resolve(strict=True)
    require(source_path == MAIN_SOURCE.resolve(), "positive checker source must be the frozen whole-context fixture")
    wire_bytes = wire_path.read_bytes()
    fixture_bytes = fixture_path.read_bytes()
    source = source_path.read_bytes()
    require(sha256(source) == EXPECTED_SOURCE_SHA256, "feature source differs from the expected source fixture bytes")
    selector_controls = verify_selector_composition_contract(normalizer)
    require(
        len(selector_controls) == 10
        and selector_controls[-1] == "isolated-visibility-profile-preserved",
        "legacy selector controls must retain nine refusals and the isolated visibility positive",
    )
    function_selector_refusals = verify_function_control_flow_selector_contract(normalizer)
    wire = load_json(wire_path)
    fixture = load_json(fixture_path)

    require(fixture.get("schema") == 1 and fixture.get("profile") == "source-span", "Pin fixture is not a source-span full-AST fixture")
    require(fixture.get("source") == source.decode("utf-8"), "Pin fixture source differs from the exact feature source")
    require(fixture.get("source_sha256") == sha256(source), "Pin fixture source digest differs")
    pin = fixture.get("pin")
    require(type(pin) is dict and pin.get("commit") == PIN_COMMIT and pin.get("parse_mode") == "Normal", "Pin fixture lineage is not Crystal 1.21.1 Normal parse")
    require(pin.get("tree") == PIN_TREE and pin.get("compiler_sha256") == PIN_COMPILER_SHA256, "Pin fixture compiler/tree identity differs")
    require(pin.get("root_kind") == "Crystal::Expressions" and type(pin.get("ast")) is dict, "Pin fixture does not contain the full Expressions AST")
    cases = wire.get("cases")
    require(type(cases) is list and len(cases) == 1 and cases[0].get("status") == "Complete", "candidate did not return one Complete source-span tree")
    tree = cases[0].get("tree")
    require(type(tree) is dict and tree.get("source_sha256") == sha256(source), "candidate tree source identity differs")
    raw_root = tree.get("root")
    require(type(raw_root) is dict, "candidate tree root is malformed")
    implicit_selector_refusals = verify_implicit_method_call_block_selector_contract(
        normalizer,
        source,
        raw_root,
    )
    implicit_module = implicit_method_call_block_module(normalizer)
    _implicit_plan, _implicit_fact = selected_implicit_block(implicit_module, source, raw_root)
    projected = full_source_projector(normalizer, source).project(copy.deepcopy(raw_root))
    implicit_positive = verify_implicit_method_call_block_positive(projected)
    comparison = normalizer.compare_files(
        wire_path,
        fixture_path,
        profile="source-span",
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
        block_parameter_schema=BLOCK_PARAMETER_SCHEMA,
        block_ast_schema=BLOCK_AST_SCHEMA,
        visibility_receiver_method_schema=VISIBILITY_SCHEMA,
        function_control_flow_schema=args.function_control_flow_schema,
        implicit_method_call_block_schema=args.implicit_method_call_block_schema,
    )
    require(type(comparison) is dict, "normalizer comparison did not return its result object")
    omitted_profile_comparison = normalizer.compare_files(
        wire_path,
        fixture_path,
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
        block_parameter_schema=BLOCK_PARAMETER_SCHEMA,
        block_ast_schema=BLOCK_AST_SCHEMA,
        visibility_receiver_method_schema=VISIBILITY_SCHEMA,
        function_control_flow_schema=args.function_control_flow_schema,
        implicit_method_call_block_schema=args.implicit_method_call_block_schema,
    )
    require(
        omitted_profile_comparison == comparison,
        "omitting profile changed the complete source-span projection result",
    )
    rows = [node for node in walk_candidate(raw_root) if node.get("kind") == "OpAssign"]
    counts: dict[str, int] = {}
    for node in rows:
        operator = node.get("name")
        counts[operator] = counts.get(operator, 0) + 1
    require(counts == EXPECTED_OPERATORS, f"candidate OpAssign operator inventory differs: {counts}")

    legacy_refusal = verify_legacy_no_else_refusal(normalizer, wire_path, fixture_path)
    function_selector_refusals.append(legacy_refusal)
    require_refusal_rows(
        function_selector_refusals,
        EXPECTED_FUNCTION_SELECTOR_REFUSALS,
        "FunctionDef selector refusals",
    )

    adversaries = run_adversaries(
        normalizer,
        source,
        raw_root,
        function_control_flow_schema=args.function_control_flow_schema,
    )
    require(len(adversaries) == 12, f"expected 12 local OpAssign refusal controls, got {len(adversaries)}")
    require_refusal_rows(adversaries, tuple(row["case"] for row in adversaries), "local OpAssign refusals")
    composed_shape_refusals = run_composed_shape_adversaries(
        normalizer,
        source,
        raw_root,
        function_control_flow_schema=args.function_control_flow_schema,
    )
    require(
        len(composed_shape_refusals) == 4,
        f"expected four actual-root Block/visibility controls, got {len(composed_shape_refusals)}",
    )
    require_refusal_rows(
        composed_shape_refusals,
        tuple(row["case"] for row in composed_shape_refusals),
        "actual-root Block/visibility refusals",
    )
    implicit_adversaries = run_implicit_method_call_block_adversaries(
        normalizer,
        source,
        raw_root,
    )
    require(
        len(implicit_selector_refusals) == 6
        and len(implicit_adversaries) == 25,
        "implicit method-call Block selector/source/owner inventories changed",
    )
    selected_block_fact_refusals = run_selected_block_opassign_fact_adversaries(
        normalizer,
        source,
        raw_root,
    )
    implicit_pin_independence = verify_implicit_method_call_block_pin_independence(
        normalizer,
        wire_path,
        fixture_path,
        source,
        raw_root,
        fixture,
    )
    function_adversaries = run_function_control_flow_adversaries(normalizer, source, raw_root)
    require(
        len(function_adversaries) == 21,
        f"expected 21 FunctionDef source/owner/lifecycle adversaries, got {len(function_adversaries)}",
    )
    function_adversaries.append(
        verify_pin_close_metadata_independence(
            normalizer,
            wire_path,
            source,
            raw_root,
            fixture,
        )
    )
    require_refusal_rows(
        function_adversaries,
        EXPECTED_FUNCTION_CONTROL_FLOW_REFUSALS,
        "FunctionDef source/owner/lifecycle refusals",
    )
    print(json.dumps({
        "verdict": "PASS",
        "scope": "exact Pin AST projection under the opt-in FunctionDef and implicit-call Block profiles, local OpAssign source-owner refusals, and source-derived owner adversaries",
        "comparison_result": "matched",
        "comparison_profile": args.function_control_flow_schema,
        "function_control_flow_schema": args.function_control_flow_schema,
        "implicit_method_call_block_schema": args.implicit_method_call_block_schema,
        "implicit_method_call_block_positive": implicit_positive,
        "implicit_method_call_block_selector_refusals": implicit_selector_refusals,
        "implicit_method_call_block_adversarial_refusals": implicit_adversaries,
        "selected_block_opassign_fact_refusals": selected_block_fact_refusals,
        "implicit_method_call_block_pin_independence": implicit_pin_independence,
        "projected_pin_nodes": comparison["projected_node_count"],
        "candidate_refs_seen": comparison["candidate_refs_seen"],
        "opassign_count": len(rows),
        "operator_counts": counts,
        "selector_composition_controls": selector_controls,
        "function_control_flow_selector_refusals": function_selector_refusals,
        "opassign_adversarial_refusals": adversaries,
        "composed_shape_refusals": composed_shape_refusals,
        "function_control_flow_adversarial_refusals": function_adversaries,
        "candidate_wire_sha256": sha256(wire_bytes),
        "pin_fixture_sha256": sha256(fixture_bytes),
        "source_sha256": sha256(source),
    }, sort_keys=True))
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except CheckError as error:
        print(f"check_local_op_assign_projection: {error}", file=sys.stderr)
        raise SystemExit(1)
