"""Narrow Pin projection adapter for source-authenticated assignment-RHS If values."""
from __future__ import annotations

import importlib.util
from pathlib import Path
import sys
from typing import Any


class AssignmentRhsIfProjectionError(ValueError):
    """The selected assignment-RHS If source family is invalid or unowned."""


_SELECTOR = "assignment-rhs-if-v1"
_DEF_SCHEMA = "call-block-full-ast-v1"
_AST_SCHEMA = "generic-types-v2"


def _validation_module() -> Any:
    module_name = "_adamas_source_span_assignment_rhs_if_validation"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    path = Path(__file__).with_name("source_closure_candidate_tree") / "assignment_rhs_if_validation.py"
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise AssignmentRhsIfProjectionError(
            "cannot load the fixed assignment-RHS If source-authentication helper"
        )
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(module_name, None)
        raise
    return module


def validate_profile_tuple(
    *,
    selector: str | None,
    profile: str,
    def_field_schema: str,
    ast_field_schema: str,
    other_selectors: dict[str, str | None] | None = None,
) -> bool:
    """Validate the one closed selector tuple without granting source authority."""
    if selector not in {None, _SELECTOR}:
        raise AssignmentRhsIfProjectionError(
            f"unknown assignment-RHS If projection schema: {selector}"
        )
    if selector is None:
        return False
    if other_selectors is not None:
        enabled = sorted(name for name, value in other_selectors.items() if value is not None)
        if enabled:
            raise AssignmentRhsIfProjectionError(
                f"assignment-rhs-if-v1 refuses unrelated projection selectors: {enabled}"
            )
    if (
        profile != "source-span"
        or def_field_schema != _DEF_SCHEMA
        or ast_field_schema != _AST_SCHEMA
    ):
        raise AssignmentRhsIfProjectionError(
            "assignment-rhs-if-v1 requires source-span / call-block-full-ast-v1 / generic-types-v2"
        )
    return True


def source_has_assignment_rhs_if(source: bytes) -> bool:
    """Detect authored local ``= if`` independently of candidate tags/selectors."""
    try:
        return _validation_module().source_has_assignment_rhs_if(source)
    except AssignmentRhsIfProjectionError:
        raise
    except ValueError as error:
        raise AssignmentRhsIfProjectionError(str(error)) from error


def source_has_nominal_assignment_rhs_if(source: bytes) -> bool:
    """Detect only the admitted direct-self nominal assignment-RHS If lane."""
    try:
        return _validation_module().source_has_nominal_assignment_rhs_if(source)
    except AssignmentRhsIfProjectionError:
        raise
    except ValueError as error:
        raise AssignmentRhsIfProjectionError(str(error)) from error


def build_assignment_rhs_if_projection_plan(source: bytes, root: dict[str, Any]) -> Any:
    """Return the source/tree certificate keyed by exact candidate object identity."""
    try:
        module = _validation_module()
        return module.validate_assignment_rhs_if_tree(source, root)
    except AssignmentRhsIfProjectionError:
        raise
    except ValueError as error:
        raise AssignmentRhsIfProjectionError(str(error)) from error


def assignment_fact(plan: Any | None, raw: dict[str, Any]) -> Any | None:
    if plan is None or type(raw) is not dict:
        return None
    return plan.assignments_by_id.get(id(raw))


def control_fact(plan: Any | None, raw: dict[str, Any]) -> Any | None:
    if plan is None or type(raw) is not dict:
        return None
    return plan.controls_by_id.get(id(raw))


def selector() -> str:
    return _SELECTOR
