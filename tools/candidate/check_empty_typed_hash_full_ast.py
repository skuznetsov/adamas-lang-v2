#!/usr/bin/env python3
"""Offline regression check for the explicit empty typed-hash AST profile.

This reads only the reviewed portable wire/Pin fixtures. Each mutation runs in
a private temporary directory with the derived capture's raw sibling, so the
shared loader exercises the same digest and source-identity checks as the CLI.
It never starts Crystal or reads a cache receipt.
"""

from __future__ import annotations

import copy
import json
from pathlib import Path
import sys
import tempfile
from typing import Any, Callable


ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from tools.candidate.source_span_pin_normalizer import (
    ProjectionError,
    SourceSpanProjector,
    compare_files,
)


FIXTURE_DIR = ROOT / "spec/frontend/fixtures/parser_source_span_full_file"
PROFILE = "empty-typed-hash-full-ast-v1"
HASH_SCHEMA = "empty-typed-hash-v1"
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"

INVENTORY_SELECTORS = {
    "visibility_multiline_signature_schema": "visibility-multiline-signature-v1",
    "method_ivar_generic_parameter_schema": "method-ivar-generic-parameter-v1",
    "union_type_schema": "union-type-v1",
    "method_ivar_assignment_schema": "method-ivar-assignment-v1",
}
SELECTOR_NAMES = (
    "visibility_multiline_signature_schema",
    "method_ivar_generic_parameter_schema",
    "union_type_schema",
    "method_ivar_assignment_schema",
    "case_schema",
    "case_control_schema",
    "property_schema",
    "nominal_constant_schema",
    "index_read_schema",
    "visibility_receiver_method_schema",
    "visibility_receiver_class_variable_schema",
    "block_parameter_schema",
    "block_ast_schema",
    "index_write_schema",
    "source_root_require_prefix_schema",
    "nominal_if_else_schema",
    "unary_not_schema",
)

CASES = (
    ("empty_typed_hash_snapshot_owner", "snapshot", 16, 27),
    ("empty_typed_hash_inventory_owner", "inventory", 58, 48),
)


class CheckFailure(AssertionError):
    pass


def _require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckFailure(message)


def _read(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def _write(path: Path, value: Any) -> None:
    path.write_text(json.dumps(value, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")


def _walk(node: Any):
    if not isinstance(node, dict):
        return
    yield node
    children = node.get("children", [])
    if isinstance(children, list):
        for child in children:
            yield from _walk(child)


def _find(root: dict[str, Any], predicate: Callable[[dict[str, Any]], bool], label: str) -> dict[str, Any]:
    matches = [node for node in _walk(root) if predicate(node)]
    _require(len(matches) == 1, f"expected one {label}; found {len(matches)}")
    return matches[0]


def _base_selectors() -> dict[str, Any]:
    return {name: None for name in SELECTOR_NAMES}


def _profile_kwargs(route: str) -> dict[str, Any]:
    selectors = _base_selectors()
    if route == "inventory":
        selectors.update(INVENTORY_SELECTORS)
    return {
        "profile": PROFILE,
        "empty_typed_hash_schema": HASH_SCHEMA,
        "def_field_schema": DEF_SCHEMA,
        "ast_field_schema": AST_SCHEMA,
        **selectors,
    }


def _private_fixture(root: Path, stem: str) -> tuple[Path, Path, Path]:
    names = (
        f"{stem}.json",
        f"{stem}_hash_projection.json",
        f"{stem}_wire.json",
    )
    paths = []
    for name in names:
        destination = root / name
        destination.write_bytes((FIXTURE_DIR / name).read_bytes())
        paths.append(destination)
    return paths[0], paths[1], paths[2]


def _compare(wire_path: Path, derived_path: Path, kwargs: dict[str, Any]) -> dict[str, Any]:
    return compare_files(wire_path, derived_path, **kwargs)


def _expect_refusal(label: str, stem: str, *, route: str = "snapshot",
                    alter_kwargs: Callable[[dict[str, Any]], None] | None = None,
                    alter_derived: Callable[[dict[str, Any]], None] | None = None,
                    alter_parent: Callable[[dict[str, Any]], None] | None = None,
                    alter_wire: Callable[[dict[str, Any]], None] | None = None,
                    alter_wire_envelope: Callable[[dict[str, Any]], None] | None = None) -> None:
    with tempfile.TemporaryDirectory(prefix="empty-hash-check-") as temp:
        raw_path, derived_path, wire_path = _private_fixture(Path(temp), stem)
        kwargs = _profile_kwargs(route)
        if alter_kwargs is not None:
            alter_kwargs(kwargs)
        if alter_parent is not None:
            parent = _read(raw_path)
            alter_parent(parent)
            _write(raw_path, parent)
        if alter_derived is not None:
            derived = _read(derived_path)
            alter_derived(derived)
            _write(derived_path, derived)
        if alter_wire is not None or alter_wire_envelope is not None:
            wire = _read(wire_path)
            if alter_wire is not None:
                alter_wire(wire["cases"][0]["tree"]["root"])
            if alter_wire_envelope is not None:
                alter_wire_envelope(wire)
            _write(wire_path, wire)
        try:
            _compare(wire_path, derived_path, kwargs)
        except ProjectionError:
            return
        raise CheckFailure(f"{label}: corrupted input was accepted")


def _mutate_hash_kind(root: dict[str, Any]) -> None:
    _find(root, lambda n: n.get("kind") == "HashLiteral", "HashLiteral")["kind"] = "StringLiteral"


def _mutate_hash_span(root: dict[str, Any]) -> None:
    node = _find(root, lambda n: n.get("kind") == "HashLiteral", "HashLiteral")
    node["span"] = [node["span"][0] + 1, node["span"][1]]


def _mutate_hash_type_edge(root: dict[str, Any]) -> None:
    node = _find(root, lambda n: n.get("kind") == "HashLiteral", "HashLiteral")
    path_segment = node["children"][0]["children"][0]
    original = path_segment["name"]
    path_segment["name"] = "Int32" if original != "Int32" else "Int64"
    _require(path_segment["name"] != original, "HashLiteral type-edge mutation was ineffective")


def _mutate_assignment_target(root: dict[str, Any]) -> None:
    assignment = _find(root, lambda n: n.get("kind") == "Assign", "Assign")
    target = assignment["children"][0]
    original = target.get("name")
    target["name"] = "other" if original == "slots" else "@other"
    _require(target["name"] != original, "assignment-target mutation was ineffective")


def _mutate_constructor_argument(root: dict[str, Any]) -> None:
    signature = _find(root, lambda n: n.get("kind") == "MethodSignature" and len(n.get("children", [])) == 7,
                      "seven-argument constructor signature")
    argument = signature["children"][6]
    _require(argument.get("kind") == "InstanceVariableParameter", "seventh constructor argument changed shape")
    original = argument.get("name")
    argument["name"] = "max_tree_depth"
    _require(argument["name"] != original, "constructor-argument mutation was ineffective")


def _mutate_method_visibility(root: dict[str, Any]) -> None:
    wrapper = _find(
        root,
        lambda n: n.get("kind") == "VisibilityModifier"
        and len(n.get("children", [])) == 1
        and n["children"][0].get("kind") == "MethodDef",
        "method visibility wrapper",
    )
    _require(wrapper.get("visibility") == "Private", "method visibility fixture changed")
    wrapper["visibility"] = "Public"


def _mutate_class_visibility(root: dict[str, Any]) -> None:
    wrapper = _find(
        root,
        lambda n: n.get("kind") == "VisibilityModifier"
        and len(n.get("children", [])) == 1
        and n["children"][0].get("kind") == "ClassDef",
        "class visibility wrapper",
    )
    _require(wrapper.get("visibility") == "Private", "class visibility fixture changed")
    wrapper["visibility"] = "Public"


def _mutate_duplicate_ref(root: dict[str, Any]) -> None:
    hash_node = _find(root, lambda n: n.get("kind") == "HashLiteral", "HashLiteral")
    _require(hash_node["ref"] != hash_node["children"][0]["ref"], "candidate refs were already duplicated")
    hash_node["ref"] = hash_node["children"][0]["ref"]


def _alter_kwargs(name: str, value: Any) -> Callable[[dict[str, Any]], None]:
    def alter(kwargs: dict[str, Any]) -> None:
        kwargs[name] = value
    return alter


def _verify_positive(stem: str, route: str, pin_nodes: int, candidate_refs: int) -> str:
    with tempfile.TemporaryDirectory(prefix="empty-hash-positive-") as temp:
        raw_path, derived_path, wire_path = _private_fixture(Path(temp), stem)
        raw = _read(raw_path)
        wire = _read(wire_path)
        row = wire["cases"][0]
        _require(row.get("status") == "Complete", f"{stem}: portable candidate row is not Complete")
        _require(raw["pin"].get("root_kind") == "Crystal::ModuleDef", f"{stem}: Pin root changed")
        _require(raw["pin"].get("node_count") == pin_nodes, f"{stem}: Pin node count changed")
        _require(row["tree"].get("node_count") == candidate_refs, f"{stem}: candidate ref count changed")
        result = _compare(wire_path, derived_path, _profile_kwargs(route))
        _require(result["ast"] == raw["pin"]["ast"], f"{stem}: projected tree differs from the raw Pin AST")
        _require(result["projected_node_count"] == pin_nodes, f"{stem}: projected node count mismatch")
        _require(result["candidate_refs_seen"] == candidate_refs, f"{stem}: candidate ref accounting mismatch")
        _require(result["candidate_ref_ids"] == list(range(candidate_refs)), f"{stem}: refs are not dense and complete")
        return f"{route}: {pin_nodes} Pin nodes, {candidate_refs} candidate refs"


def _expect_legacy_profile_extra_ivar_assignment_refusal() -> None:
    try:
        SourceSpanProjector(
            b"",
            profile="visibility-multiline-signature-full-ast-v1",
            empty_typed_hash_schema=None,
            def_field_schema=DEF_SCHEMA,
            ast_field_schema=AST_SCHEMA,
            visibility_multiline_signature_schema=INVENTORY_SELECTORS[
                "visibility_multiline_signature_schema"
            ],
            method_ivar_generic_parameter_schema=INVENTORY_SELECTORS[
                "method_ivar_generic_parameter_schema"
            ],
            union_type_schema=INVENTORY_SELECTORS["union_type_schema"],
            method_ivar_assignment_schema=INVENTORY_SELECTORS[
                "method_ivar_assignment_schema"
            ],
        )
    except ProjectionError:
        return
    raise CheckFailure("legacy visibility profile accepted the extra ivar-assignment selector")


def run_checks() -> list[str]:
    passed = []
    for stem, route, pin_nodes, candidate_refs in CASES:
        passed.append(_verify_positive(stem, route, pin_nodes, candidate_refs))

    snapshot = CASES[0][0]
    inventory = CASES[1][0]
    _expect_refusal("missing profile", snapshot,
                    alter_kwargs=_alter_kwargs("profile", None))
    _expect_refusal("wrong profile", snapshot,
                    alter_kwargs=_alter_kwargs("profile", "source-span"))
    _expect_refusal("missing hash selector", snapshot,
                    alter_kwargs=_alter_kwargs("empty_typed_hash_schema", None))
    _expect_refusal("wrong hash selector", snapshot,
                    alter_kwargs=_alter_kwargs("empty_typed_hash_schema", "empty-typed-hash-v0"))
    _expect_refusal("wrong Def selector", snapshot,
                    alter_kwargs=_alter_kwargs("def_field_schema", "shared-types-v1"))
    _expect_refusal("wrong AST selector", snapshot,
                    alter_kwargs=_alter_kwargs("ast_field_schema", "legacy-v1"))
    for selector in INVENTORY_SELECTORS:
        _expect_refusal(f"missing inventory selector {selector}", inventory, route="inventory",
                        alter_kwargs=_alter_kwargs(selector, None))
    _expect_refusal("partial legacy visibility tuple", snapshot,
                    alter_kwargs=_alter_kwargs("visibility_multiline_signature_schema",
                                               INVENTORY_SELECTORS["visibility_multiline_signature_schema"]))
    _expect_refusal(
        "partial new tuple: visibility plus ivar-assignment",
        snapshot,
        alter_kwargs=lambda kwargs: kwargs.update({
            "visibility_multiline_signature_schema": INVENTORY_SELECTORS[
                "visibility_multiline_signature_schema"
            ],
            "method_ivar_assignment_schema": INVENTORY_SELECTORS[
                "method_ivar_assignment_schema"
            ],
        }),
    )
    _expect_refusal("legacy visibility class-variable selector", inventory, route="inventory",
                    alter_kwargs=_alter_kwargs("visibility_receiver_class_variable_schema",
                                               "visibility-receiver-class-variable-v1"))
    passed.append("new empty-hash profile tuple boundaries refused")
    _expect_legacy_profile_extra_ivar_assignment_refusal()
    passed.append("legacy visibility profile rejected the extra ivar-assignment selector")

    _expect_refusal("bad derived parent digest", snapshot,
                    alter_derived=lambda item: item.__setitem__("parent_raw_sha256", "0" * 64))
    _expect_refusal("changed derived source", snapshot,
                    alter_derived=lambda item: item.__setitem__("source", item["source"].replace("slots", "table", 1)))
    _expect_refusal("changed derived Pin AST", snapshot,
                    alter_derived=lambda item: item["pin"]["ast"].__setitem__("kind", "Crystal::ClassDef"))
    passed.append("raw-parent digest/source/Pin identity refusals passed")

    for label, mutator, stem, route in (
        ("HashLiteral kind", _mutate_hash_kind, snapshot, "snapshot"),
        ("HashLiteral span", _mutate_hash_span, snapshot, "snapshot"),
        ("HashLiteral type edge", _mutate_hash_type_edge, snapshot, "snapshot"),
        ("assignment target", _mutate_assignment_target, inventory, "inventory"),
        ("constructor argument metadata", _mutate_constructor_argument, inventory, "inventory"),
        ("method visibility wrapper", _mutate_method_visibility, inventory, "inventory"),
        ("class visibility wrapper", _mutate_class_visibility, inventory, "inventory"),
        ("candidate ref accounting", _mutate_duplicate_ref, snapshot, "snapshot"),
    ):
        _expect_refusal(label, stem, route=route, alter_wire=mutator)

    def alter_node_count(wire: dict[str, Any]) -> None:
        tree = wire["cases"][0]["tree"]
        original = tree.get("node_count")
        _require(type(original) is int, "candidate tree has no integer node_count")
        tree["node_count"] = original + 1

    _expect_refusal("candidate node count", snapshot, alter_wire_envelope=alter_node_count)
    passed.append("HashLiteral, owner, and structural-accounting mutations refused")
    return passed


def main() -> int:
    try:
        passed = run_checks()
    except (CheckFailure, ProjectionError, OSError, ValueError, KeyError, TypeError) as error:
        print(f"empty typed-hash full-AST check failed: {error}", file=sys.stderr)
        return 1
    for item in passed:
        print(f"PASS {item}")
    print(f"PASS empty typed-hash full-AST checks: {len(passed)} groups")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
