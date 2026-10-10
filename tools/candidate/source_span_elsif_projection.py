"""Narrow source-authenticated projection facts for an existing-v4 If chain."""
from __future__ import annotations

import importlib.util
from pathlib import Path
import sys
from typing import Any


class IfChainProjectionError(ValueError):
    """A candidate root cannot receive the selected elsif projection grant."""


_SELECTOR = "if-elsif-chain-v1"


def _validation_module():
    path = Path(__file__).with_name("source_closure_candidate_tree") / "elsif_chain_validation.py"
    module_name = "_adamas_elsif_chain_projection_validation"
    module = sys.modules.get(module_name)
    if module is None:
        spec = importlib.util.spec_from_file_location(module_name, path)
        if spec is None or spec.loader is None:
            raise IfChainProjectionError("cannot load the fixed If-chain source-authentication helper")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except BaseException:
            sys.modules.pop(module_name, None)
            raise
    validate = getattr(module, "validate_elsif_chain_tree", None)
    if not callable(validate):
        raise IfChainProjectionError("fixed If-chain source-authentication helper has no tree entry point")
    return module


def validate_profile_tuple(
    *,
    selector: str | None,
    profile: str,
    def_field_schema: str,
    ast_field_schema: str,
    block_parameter_schema: str | None,
    block_ast_schema: str | None,
    unary_not_schema: str | None,
    other_selectors: dict[str, str | None] | None = None,
) -> bool:
    if selector not in {None, _SELECTOR}:
        raise IfChainProjectionError(f"unknown If-chain projection schema: {selector}")
    if selector is None:
        return False
    if other_selectors is not None:
        enabled = sorted(name for name, value in other_selectors.items() if value is not None)
        if enabled:
            raise IfChainProjectionError(
                f"if-elsif-chain-v1 refuses unrelated projection selectors: {enabled}"
            )
    callback_tuple = (
        "call-block-params-v1",
        "source-span-full-ast-block-v1",
        "unary-not-v1",
    )
    callback_values = (block_parameter_schema, block_ast_schema, unary_not_schema)
    if callback_values not in {(None, None, None), callback_tuple}:
        raise IfChainProjectionError(
            "if-elsif-chain-v1 permits absent callback selectors or the exact measured callback tuple"
        )
    if (
        profile != "source-span"
        or def_field_schema != "call-block-full-ast-v1"
        or ast_field_schema != "generic-types-v2"
    ):
        raise IfChainProjectionError(
            "if-elsif-chain-v1 requires source-span / call-block-full-ast-v1 / generic-types-v2"
        )
    return True


def build_elsif_chain_projection_plan(source: bytes, root: dict[str, Any]) -> dict[int, Any]:
    """Return immutable source facts keyed by exact candidate node identity."""
    try:
        module = _validation_module()
        plan = module.validate_elsif_chain_tree(source, root)
    except IfChainProjectionError:
        raise
    except ValueError as error:
        raise IfChainProjectionError(str(error)) from error
    return dict(plan.members)


def member_fact(plan: dict[int, Any] | None, raw: dict[str, Any]) -> Any | None:
    """Look up a fact only for the exact node object certified at root build."""
    if plan is None or type(raw) is not dict:
        return None
    return plan.get(id(raw))


def selector() -> str:
    return _SELECTOR
