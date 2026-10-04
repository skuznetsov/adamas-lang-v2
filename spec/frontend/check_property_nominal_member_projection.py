#!/usr/bin/env python3
"""Check the fixed Property full-AST wires against their two pin rosters."""

from __future__ import annotations

import argparse
import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import sys
import tempfile
from typing import Any, Callable


ROOT = Path(__file__).resolve().parents[2]
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
MAIN_PROVENANCE_PATH = ROOT / "spec/frontend/fixtures/property_nominal_member_full_ast_provenance.json"
BINDING_PROVENANCE_PATH = ROOT / "spec/frontend/fixtures/property_nominal_member_binding_full_ast_provenance.json"
LEGACY_DEFAULT_FIXTURE_PATH = ROOT / "spec/frontend/fixtures/parser_source_span.json"
MAIN_FIXTURE_DIRECTORY = ROOT / "spec/frontend/fixtures/parser_source_span_property_nominal_v1"
BINDING_FIXTURE_DIRECTORY = ROOT / "spec/frontend/fixtures/parser_source_span_property_nominal_binding_v1"
WIRE_RUNS_DIRECTORY = (
    ROOT / ".cache/oracle/verification/property-nominal-member-design/preparation/postimplementation/runs"
)

PROPERTY_SCHEMA = "property-nominal-v1"
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"
PROVENANCE_PROFILE = "property-nominal-full-ast-v1"
FIXTURE_PROFILE = "property-nominal-full-ast-v1"
PIN_IDENTITY = {
    "commit": "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef",
    "tree": "730a7bb495489de56f9d9681e2f6fbcf86d64794",
    "binary_sha256": "a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6",
    "ast_source_sha256": "4d66c0ea89fed790eae6955a810633c446ab9fc3a5e277785b6a83ee6582a912",
    "parse_mode": "Normal",
}

MAIN_NAMES = (
    "self_property_bool_default",
    "self_property_nilable_type",
    "bare_single_name",
    "bare_multiple_names",
    "mixed_repeated_names",
    "typed_no_default",
    "typed_bool_default",
    "typed_nilable_default",
    "typed_generic",
    "typed_nilable_generic",
    "untyped_number_default",
    "module_bare_property",
    "struct_typed_property",
    "private_property",
    "protected_property",
    "method_property_command",
    "method_property_parentheses",
    "multiline_name_list",
    "commented_name_gap",
    "method_property_without_arguments",
    "method_call_block_property",
    "missing_property_argument",
)
BINDING_NAMES = (
    "property_argument_assignment_then_second_property",
    "typed_property_then_repeated_name",
    "typed_self_read_initializer",
    "method_scope_does_not_leak_into_nominal_body",
    "nested_nominal_scope_cross_reads",
    "cross_class_assignment_then_property",
)
EXPECTED_GROUP_COUNTS = {"main": (22, 135), "binding": (6, 68)}
MAX_WIRE_BYTES = 1_048_576
LEGACY_DEFAULT_FIXTURE_SHA256 = "adb8cbd3f99a13922cce47c76a70d57276aadf544187b904472d03ebd9307842"
LEGACY_DEFAULT_SOURCE_SHA256 = "b3f51e35521a268f9e0c4266450dd2bc33bd6067b936e9a05761ad6093d923ad"
LEGACY_DEFAULT_COMPILER_SHA256 = "5f590888d9d47b135afb1c3947c143b29ba3c10f89baabd6596bf215e1e44b88"
OLD_CALL_BLOCK_FIXTURE_PATH = ROOT / "spec/frontend/fixtures/parser_class_variable_call_block_ordinary_method_block_local_rhs_plus.json"
OLD_CALL_BLOCK_FIXTURE_SHA256 = "83c45330da028513d3ba6bcda196612355ebd838dadae7c4a14cf0e2563fbf16"
OLD_CALL_BLOCK_WIRE_PATH = ROOT / ".cache/oracle/verification/class-variable-call-block-implementation/runs/adapter-wire-cvb03/candidate-wire.json"
OLD_CALL_BLOCK_WIRE_SHA256 = "2e7f6421444896f4ac765eaf250f7e118cb73432a44abd0d57b90b03d70b0089"
OLD_CALL_BLOCK_SOURCE_SHA256 = "0869e691cc6b19914165bf81304c93ad0008774be0c1ed218b02e6cd4219e841"

_CONTROL_FAILURES: list[str] = []


def _load_normalizer():
    module_name = "_adamas_property_projection_normalizer"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    spec = importlib.util.spec_from_file_location(module_name, NORMALIZER_PATH)
    if spec is None or spec.loader is None:
        raise RuntimeError("cannot load the SourceSpan pin normalizer")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(module_name, None)
        raise
    return module


def _pin_walk(node: Any):
    if not isinstance(node, dict):
        raise AssertionError("pin AST child is not an object")
    yield node
    if set(node) != {"id", "kind", "location", "end_location", "name_location", "fields", "children"}:
        raise AssertionError(f"pin AST {node.get('kind')} has an unexpected full-AST node envelope")
    if not isinstance(node.get("fields"), dict) or not isinstance(node.get("children"), list):
        raise AssertionError(f"pin AST {node.get('kind')} lacks its exact fields/children containers")
    for child in node["children"]:
        if not isinstance(child, dict) or set(child) != {"edge", "node"} or not isinstance(child.get("edge"), str):
            raise AssertionError("pin AST child does not have its exact edge/node envelope")
        yield from _pin_walk(child["node"])


def _load_group(path: Path, names: tuple[str, ...], expected_group: str) -> tuple[dict[str, Any], list[dict[str, Any]]]:
    data = json.loads(path.read_bytes())
    expected_keys = {
        "schema", "claim_scope", "profile", "source_encoding", "selectors", "pin", "capture",
        "fixture_count", "pin_node_count", "fixtures",
    }
    if not isinstance(data, dict) or set(data) != expected_keys:
        raise AssertionError(f"{expected_group} provenance has an unexpected envelope")
    if data["schema"] != 1 or data["profile"] != PROVENANCE_PROFILE or data["source_encoding"] != "UTF-8":
        raise AssertionError(f"{expected_group} provenance has an unexpected profile")
    if data["selectors"] != {
        "property_schema": PROPERTY_SCHEMA,
        "def_field_schema": DEF_SCHEMA,
        "ast_field_schema": AST_SCHEMA,
    }:
        raise AssertionError(f"{expected_group} provenance selectors changed")
    if data["pin"] != PIN_IDENTITY:
        raise AssertionError(f"{expected_group} provenance pin identity changed")
    capture = data["capture"]
    if (not isinstance(capture, dict) or capture.get("inputs_stable") is not True or
            capture.get("exit_code") != 0 or capture.get("source_count") != 52 or
            capture.get("maximum_source_member_bytes") != 42660):
        raise AssertionError(f"{expected_group} pin capture is not a stable bounded capture")
    rows = data["fixtures"]
    if (not isinstance(rows, list) or data["fixture_count"] != len(names) or
            data["pin_node_count"] != EXPECTED_GROUP_COUNTS[expected_group][1] or
            len(rows) != len(names)):
        raise AssertionError(f"{expected_group} provenance count changed")
    if tuple(row.get("name") for row in rows) != names:
        raise AssertionError(f"{expected_group} provenance order changed")
    return data, rows


def _validate_fixture(
    provenance: dict[str, Any], row: dict[str, Any], fixture_path: Path, expected_relative: Path,
) -> tuple[dict[str, Any], int]:
    if fixture_path.is_symlink() or fixture_path.resolve() != expected_relative.resolve():
        raise AssertionError(f"fixture path is not the fixed provenance path: {expected_relative}")
    if set(row) != {
        "name", "fixture_path", "fixture_sha256", "source_sha256", "root_kind", "pin_node_count", "capture_status",
    }:
        raise AssertionError(f"provenance row has an unexpected envelope: {row.get('name')}")
    if row["fixture_path"] != expected_relative.relative_to(ROOT).as_posix():
        raise AssertionError(f"provenance path changed for {row['name']}")
    if row["capture_status"] != "Accepted":
        raise AssertionError(f"{row['name']} was not accepted by the pinned parser")

    fixture_bytes = fixture_path.read_bytes()
    fixture_hash = hashlib.sha256(fixture_bytes).hexdigest()
    if fixture_hash != row["fixture_sha256"]:
        raise AssertionError(f"fixture bytes differ from provenance: {row['name']}")
    fixture = json.loads(fixture_bytes)
    if set(fixture) != {"schema", "profile", "source_sha256", "source", "pin"}:
        raise AssertionError(f"fixture has an unexpected envelope: {row['name']}")
    if (
        type(fixture["schema"]) is not int
        or fixture["schema"] != 1
        or fixture["profile"] != FIXTURE_PROFILE
    ):
        raise AssertionError(f"fixture schema/profile changed: {row['name']}")
    source = fixture["source"]
    if not isinstance(source, str):
        raise AssertionError(f"fixture source is not UTF-8 text: {row['name']}")
    source_hash = hashlib.sha256(source.encode("utf-8")).hexdigest()
    if source_hash != fixture["source_sha256"] or source_hash != row["source_sha256"]:
        raise AssertionError(f"fixture source digest changed: {row['name']}")

    pin = fixture["pin"]
    if set(pin) != {"commit", "parse_mode", "compiler_sha256", "parse_status", "root_kind", "node_count", "ast"}:
        raise AssertionError(f"fixture pin envelope changed: {row['name']}")
    if (pin["commit"] != provenance["pin"]["commit"] or pin["parse_mode"] != "Normal" or
            pin["compiler_sha256"] != provenance["pin"]["binary_sha256"] or pin["parse_status"] != "accepted"):
        raise AssertionError(f"fixture pin identity/status changed: {row['name']}")
    if pin["root_kind"] != row["root_kind"] or pin["node_count"] != row["pin_node_count"]:
        raise AssertionError(f"fixture root/count changed: {row['name']}")

    nodes = list(_pin_walk(pin["ast"]))
    if (not nodes or pin["ast"].get("kind") != row["root_kind"] or
            len(nodes) != row["pin_node_count"] or pin["node_count"] != len(nodes)):
        raise AssertionError(f"fixture AST tree/count changed: {row['name']}")
    ids = [node.get("id") for node in nodes]
    if ids != list(range(len(nodes))):
        raise AssertionError(f"fixture AST IDs are not contiguous preorder: {row['name']}")
    return fixture, len(nodes)


def _walk_candidate(node: Any):
    if not isinstance(node, dict):
        return
    yield node
    children = node.get("children")
    if isinstance(children, list):
        for child in children:
            if isinstance(child, dict):
                yield from _walk_candidate(child)


def _wire_root(path: Path) -> dict[str, Any]:
    wire = json.loads(path.read_bytes())
    cases = wire.get("cases")
    if (wire.get("schema") != 1 or wire.get("candidate") != "AdamasV2" or
            not isinstance(cases, list) or len(cases) != 1 or not isinstance(cases[0], dict)):
        raise AssertionError(f"wire does not contain exactly one Adamas SourceSpan row: {path.name}")
    tree = cases[0].get("tree")
    if (cases[0].get("name") != "source-span" or cases[0].get("status") != "Complete" or
            not isinstance(tree, dict) or not isinstance(tree.get("root"), dict)):
        raise AssertionError(f"wire row is not a Complete tree: {path.name}")
    return tree["root"]


def _find(node: dict[str, Any], predicate: Callable[[dict[str, Any]], bool], label: str) -> dict[str, Any]:
    matches = [candidate for candidate in _walk_candidate(node) if predicate(candidate)]
    if not matches:
        raise AssertionError(f"wire lacks {label} for a source-backed mutation")
    return matches[0]


def _must_reject(normalizer: Any, label: str, action: Callable[[], Any], expected: str) -> None:
    try:
        action()
    except normalizer.ProjectionError as error:
        if str(error) != expected:
            _CONTROL_FAILURES.append(f"{label}: expected {expected!r}, got {str(error)!r}")
    except Exception as error:
        _CONTROL_FAILURES.append(f"{label}: unexpected {type(error).__name__}: {error}")
    else:
        _CONTROL_FAILURES.append(f"{label}: malformed candidate was accepted")


def _fixture_profile_controls(
    normalizer: Any,
    fixture: dict[str, Any],
    wire_path: Path,
) -> int:
    incompatible = (
        "property-nominal-full-ast-v1 fixture requires property-nominal-v1 with "
        "call-block-full-ast-v1 Def and generic-types-v2 AST selectors"
    )
    cases: tuple[tuple[str, Callable[[dict[str, Any]], None], dict[str, str], str], ...] = (
        (
            "Property fixture profile rejects omitted Property selector",
            lambda _fixture: None,
            {"def_field_schema": DEF_SCHEMA, "ast_field_schema": AST_SCHEMA},
            "property-nominal-full-ast-v1 fixture requires explicit property-nominal-v1 selector",
        ),
        (
            "Property fixture profile rejects incompatible Def selector",
            lambda _fixture: None,
            {
                "def_field_schema": "shared-types-v1",
                "ast_field_schema": AST_SCHEMA,
                "property_schema": PROPERTY_SCHEMA,
            },
            incompatible,
        ),
        (
            "Property fixture profile rejects incompatible AST selector",
            lambda _fixture: None,
            {
                "def_field_schema": DEF_SCHEMA,
                "ast_field_schema": "call-block-full-ast-v1",
                "property_schema": PROPERTY_SCHEMA,
            },
            incompatible,
        ),
        (
            "unknown fixture profiles remain rejected",
            lambda value: value.__setitem__("profile", "property-nominal-full-ast-v0"),
            {
                "def_field_schema": DEF_SCHEMA,
                "ast_field_schema": AST_SCHEMA,
                "property_schema": PROPERTY_SCHEMA,
            },
            "unsupported SourceSpan pin fixture profile: 'property-nominal-full-ast-v0'",
        ),
        (
            "unknown Property selectors remain rejected",
            lambda _fixture: None,
            {
                "def_field_schema": DEF_SCHEMA,
                "ast_field_schema": AST_SCHEMA,
                "property_schema": "property-nominal-v2",
            },
            "unknown Property projection schema: property-nominal-v2",
        ),
        (
            "Property fixture profile requires schema 1",
            lambda value: value.__setitem__("schema", 2),
            {
                "def_field_schema": DEF_SCHEMA,
                "ast_field_schema": AST_SCHEMA,
                "property_schema": PROPERTY_SCHEMA,
            },
            "property-nominal-full-ast-v1 fixture requires schema 1",
        ),
        (
            "Property fixture profile rejects boolean schema aliases",
            lambda value: value.__setitem__("schema", True),
            {
                "def_field_schema": DEF_SCHEMA,
                "ast_field_schema": AST_SCHEMA,
                "property_schema": PROPERTY_SCHEMA,
            },
            "property-nominal-full-ast-v1 fixture requires schema 1",
        ),
    )
    count = 0
    with tempfile.TemporaryDirectory(prefix="adamas-property-profile-") as temporary_directory:
        root = Path(temporary_directory)
        for index, (label, mutate, selectors, expected) in enumerate(cases, start=1):
            envelope = copy.deepcopy(fixture)
            mutate(envelope)
            mutated_path = root / f"fixture-{index:02d}.json"
            mutated_path.write_text(json.dumps(envelope), encoding="utf-8")
            _must_reject(
                normalizer,
                label,
                lambda path=mutated_path, selected=selectors: normalizer.compare_files(
                    wire_path,
                    path,
                    **selected,
                ),
                expected,
            )
            count += 1
    return count


def _projector(normalizer: Any, source: bytes, *, property_schema: str | None = PROPERTY_SCHEMA):
    return normalizer.SourceSpanProjector(
        source,
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
        property_schema=property_schema,
    )


def _project_ordinary_method_without_property_selector(
    normalizer: Any,
    name: str,
    fixture: dict[str, Any],
    wire_path: Path,
) -> dict[str, Any]:
    """Check an ordinary method Call through the projector without fixture-profile bypass."""
    wire = json.loads(wire_path.read_bytes())
    cases = wire.get("cases")
    if (wire.get("schema") != 1 or wire.get("candidate") != "AdamasV2" or
            not isinstance(cases, list) or len(cases) != 1 or not isinstance(cases[0], dict)):
        raise AssertionError(f"ordinary method wire is malformed: {name}")
    row = cases[0]
    tree = row.get("tree")
    if (row.get("name") != "source-span" or row.get("status") != "Complete" or
            not isinstance(tree, dict) or not isinstance(tree.get("root"), dict)):
        raise AssertionError(f"ordinary method wire is not a Complete tree: {name}")
    if tree.get("source_sha256") != fixture["source_sha256"]:
        raise AssertionError(f"ordinary method wire source differs from fixture: {name}")
    if any(
        node.get("kind") == "Call" and node.get("call_form") == "NominalProperty"
        for node in _walk_candidate(tree["root"])
    ):
        raise AssertionError(f"ordinary method control contains a NominalProperty node: {name}")

    result = normalizer.SourceSpanProjector(
        fixture["source"].encode("utf-8"),
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
    ).project(tree["root"])
    candidate_nodes = tree.get("node_count")
    if type(candidate_nodes) is not int or result["candidate_refs_seen"] != candidate_nodes:
        raise AssertionError(f"ordinary method candidate-ref accounting changed: {name}")
    if set(result["candidate_ref_ids"]) != set(range(candidate_nodes)):
        raise AssertionError(f"ordinary method candidate-ref IDs changed: {name}")
    difference = normalizer.first_difference(result["ast"], fixture["pin"]["ast"])
    if difference:
        raise AssertionError(f"ordinary method AST differs without Property selector: {name}: {difference}")
    if result["projected_node_count"] != fixture["pin"]["node_count"]:
        raise AssertionError(f"ordinary method projected-node accounting changed: {name}")
    return result


def _call_block_schema_controls(
    normalizer: Any,
    fixture: dict[str, Any],
    wire_path: Path,
) -> int:
    """Keep the old block body rejection and the new Property schema opt-in exact."""
    wire = json.loads(wire_path.read_bytes())
    cases = wire.get("cases")
    if (wire.get("schema") != 1 or wire.get("candidate") != "AdamasV2" or
            not isinstance(cases, list) or len(cases) != 1 or not isinstance(cases[0], dict)):
        raise AssertionError("CallWithBlock schema control wire is malformed")
    row = cases[0]
    tree = row.get("tree")
    if (row.get("name") != "source-span" or row.get("status") != "Complete" or
            not isinstance(tree, dict) or tree.get("source_sha256") != fixture["source_sha256"] or
            not isinstance(tree.get("root"), dict)):
        raise AssertionError("CallWithBlock schema control is not the source-authentic Complete fixture tree")

    root = tree["root"]
    call_with_block = _find(root, lambda node: node.get("kind") == "CallWithBlock", "CallWithBlock schema control")
    block_children = call_with_block.get("children", [])
    if len(block_children) != 2 or block_children[1].get("kind") != "Block":
        raise AssertionError("CallWithBlock schema control lost its exact Call/Block pair")
    statements = block_children[1].get("children", [])
    if len(statements) != 1:
        raise AssertionError("CallWithBlock schema control must retain its one measured body statement")
    statement = statements[0]
    if (statement.get("kind") != "Call" or statement.get("name") != "property" or
            statement.get("call_form") != "ImplicitArguments" or
            len(statement.get("children", [])) != 1 or
            statement["children"][0].get("kind") != "Call" or
            statement["children"][0].get("name") != "cache"):
        raise AssertionError("CallWithBlock control no longer has its ordinary property cache command call")

    source = fixture["source"].encode("utf-8")
    _must_reject(
        normalizer,
        "original call-block schema retains its measured body corridor",
        lambda: normalizer.SourceSpanProjector(
            source,
            def_field_schema=DEF_SCHEMA,
            ast_field_schema="call-block-full-ast-v1",
        ).project(root),
        "CallWithBlock Block body is outside the admitted class-variable statement corridor",
    )
    _must_reject(
        normalizer,
        "generic-types-v2 CallWithBlock requires the Property selector",
        lambda: normalizer.SourceSpanProjector(
            source,
            def_field_schema=DEF_SCHEMA,
            ast_field_schema=AST_SCHEMA,
        ).project(copy.deepcopy(root)),
        "CallWithBlock requires the explicit call-block-full-ast-v1 Def and AST schemas",
    )
    return 2


def _property_nominal_sequence_selector_controls(
    normalizer: Any,
    fixture: dict[str, Any],
    wire_path: Path,
) -> int:
    """Keep a measured multi-class Expressions root exclusive to Property selectors."""
    expected_source = (
        "class First\n  property cross_local = false\nend\n"
        "class Second\n  property cross_local\nend\n"
    )
    source = fixture.get("source")
    source_hash = hashlib.sha256(source.encode("utf-8")).hexdigest() if isinstance(source, str) else None
    if (fixture.get("profile") != FIXTURE_PROFILE or fixture.get("schema") != 1 or
            source != expected_source or source_hash != fixture.get("source_sha256")):
        raise AssertionError("nominal-sequence fixture is not the fixed cross-class Property source")
    pin = fixture.get("pin")
    if (not isinstance(pin, dict) or pin.get("ast", {}).get("kind") != "Crystal::Expressions" or
            pin.get("node_count") != 11):
        raise AssertionError("nominal-sequence fixture pin root/count changed")

    wire = json.loads(wire_path.read_bytes())
    cases = wire.get("cases")
    if (wire.get("schema") != 1 or wire.get("candidate") != "AdamasV2" or
            not isinstance(cases, list) or len(cases) != 1 or not isinstance(cases[0], dict)):
        raise AssertionError("nominal-sequence wire envelope changed")
    row = cases[0]
    tree = row.get("tree")
    root = tree.get("root") if isinstance(tree, dict) else None
    if (row.get("name") != "source-span" or row.get("status") != "Complete" or
            not isinstance(tree, dict) or tree.get("source_sha256") != fixture["source_sha256"] or
            tree.get("node_count") != 15 or
            not isinstance(root, dict) or root.get("kind") != "Expressions"):
        raise AssertionError("nominal-sequence wire is not the source-authentic Complete Expressions tree")
    children = root.get("children")
    if (not isinstance(children, list) or len(children) != 2 or
            [child.get("kind") for child in children if isinstance(child, dict)] != ["ClassDef", "ClassDef"]):
        raise AssertionError("nominal-sequence root no longer contains its exact two direct ClassDefs")

    expected_error = "top-level Expressions requires outer-local bindings followed by nominal declarations"
    controls = (
        (
            "multi-class Expressions keeps default selectors on the old corridor",
            lambda candidate: normalizer.SourceSpanProjector(source.encode("utf-8")).project(candidate),
        ),
        (
            "multi-class Expressions requires Property when generic-types-v2 is selected",
            lambda candidate: normalizer.SourceSpanProjector(
                source.encode("utf-8"), def_field_schema=DEF_SCHEMA, ast_field_schema=AST_SCHEMA,
            ).project(candidate),
        ),
        (
            "multi-class Expressions requires Property under the original block schemas",
            lambda candidate: normalizer.SourceSpanProjector(
                source.encode("utf-8"),
                def_field_schema=DEF_SCHEMA,
                ast_field_schema="call-block-full-ast-v1",
            ).project(candidate),
        ),
    )
    for label, project in controls:
        _must_reject(normalizer, label, lambda project=project: project(copy.deepcopy(root)), expected_error)
    return len(controls)


def _mutation_controls(
    normalizer: Any,
    fixtures: dict[str, dict[str, Any]],
    wires: dict[str, Path],
) -> int:
    count = 0

    # A direct nominal Property is opt-in and cannot be projected from an expression slot.
    source = fixtures["missing_property_argument"]["source"].encode("utf-8")
    root = _wire_root(wires["missing_property_argument"])
    property_call = _find(root, lambda n: n.get("kind") == "Call" and n.get("call_form") == "NominalProperty", "NominalProperty Call")
    expected = "NominalProperty requires property-nominal-v1 with generic-types-v2 and call-block-full-ast-v1"
    _must_reject(
        normalizer, "property selector is explicit",
        lambda: _projector(normalizer, source, property_schema=None).project(copy.deepcopy(root)), expected,
    )
    count += 1
    _must_reject(
        normalizer, "Property cannot enter an expression slot",
        lambda: _projector(normalizer, source).emit(copy.deepcopy(property_call), context="expression"),
        "NominalProperty is only admitted as a direct nominal member",
    )
    count += 1
    _must_reject(
        normalizer, "Property selector requires its exact paired schemas",
        lambda: normalizer.SourceSpanProjector(
            source, def_field_schema=DEF_SCHEMA, ast_field_schema="call-block-full-ast-v1", property_schema=PROPERTY_SCHEMA,
        ),
        "property-nominal-v1 requires generic-types-v2 AST and call-block-full-ast-v1 Def schemas",
    )
    count += 1

    count += _fixture_profile_controls(
        normalizer,
        fixtures["missing_property_argument"],
        wires["missing_property_argument"],
    )

    # The source-backed visibility wrapper accepts only the measured private/protected forms.
    source = fixtures["private_property"]["source"].encode("utf-8")
    root = _wire_root(wires["private_property"])
    _find(
        root,
        lambda n: n.get("kind") == "VisibilityModifier" and
        any(child.get("kind") == "Call" and child.get("call_form") == "NominalProperty" for child in n.get("children", [])),
        "visible Property wrapper",
    )
    mutated = copy.deepcopy(root)
    mutated_visibility = _find(
        mutated,
        lambda n: n.get("kind") == "VisibilityModifier" and
        any(child.get("kind") == "Call" and child.get("call_form") == "NominalProperty" for child in n.get("children", [])),
        "mutated visible Property wrapper",
    )
    mutated_visibility["visibility"] = "Public"
    _must_reject(
        normalizer, "public modifier cannot masquerade as a measured visibility wrapper",
        lambda: _projector(normalizer, source).project(mutated),
        "Property visibility must be Private or Protected",
    )
    count += 1

    # Full-AST field order matters: the initializer cannot occupy the declared-type slot.
    source = fixtures["typed_bool_default"]["source"].encode("utf-8")
    root = _wire_root(wires["typed_bool_default"])
    _find(root, lambda n: n.get("kind") == "TypeDeclaration", "typed Property declaration")
    mutated = copy.deepcopy(root)
    mutated_decl = _find(mutated, lambda n: n.get("kind") == "TypeDeclaration", "mutated typed declaration")
    if len(mutated_decl.get("children", [])) != 3:
        raise AssertionError("typed_bool_default no longer has target/type/value children")
    mutated_decl["children"][1], mutated_decl["children"][2] = (
        mutated_decl["children"][2], mutated_decl["children"][1]
    )
    _must_reject(
        normalizer, "initializer cannot replace the declared type",
        lambda: _projector(normalizer, source).project(mutated),
        "Property TypeDeclaration declared type is outside the admitted type grammar",
    )
    count += 1

    # GenericType is a type child, never an initializer expression.
    source = fixtures["typed_nilable_default"]["source"].encode("utf-8")
    root = _wire_root(wires["typed_nilable_default"])
    mutated = copy.deepcopy(root)
    initializer = _find(
        mutated,
        lambda n: n.get("kind") == "TypeDeclaration" and len(n.get("children", [])) == 3,
        "typed Property initializer",
    )["children"][2]
    initializer["kind"] = "GenericType"
    _must_reject(
        normalizer, "GenericType cannot be placed in the initializer slot",
        lambda: _projector(normalizer, source).project(mutated),
        "Property initializer is outside the admitted expression kinds",
    )
    count += 1

    # Identifier and owner-call extents must remain exactly source-backed.
    source = fixtures["typed_bool_default"]["source"].encode("utf-8")
    root = _wire_root(wires["typed_bool_default"])
    mutated = copy.deepcopy(root)
    target = _find(mutated, lambda n: n.get("kind") == "TypeDeclaration", "typed target declaration")["children"][0]
    target["span"][1] -= 1
    _must_reject(
        normalizer, "Var target span must own its exact identifier",
        lambda: _projector(normalizer, source).project(mutated),
        "Var span must own its exact source name",
    )
    count += 1

    source = fixtures["missing_property_argument"]["source"].encode("utf-8")
    root = _wire_root(wires["missing_property_argument"])
    mutated = copy.deepcopy(root)
    call = _find(mutated, lambda n: n.get("kind") == "Call" and n.get("call_form") == "NominalProperty", "Property call")
    call["span"][0] += 1
    _must_reject(
        normalizer, "Property Call starts at the exact authored keyword",
        lambda: _projector(normalizer, source).project(mutated),
        "NominalProperty span must start at its property keyword",
    )
    count += 1

    # Argument order and exact field sets are checked independently of fixture equality.
    source = fixtures["bare_multiple_names"]["source"].encode("utf-8")
    root = _wire_root(wires["bare_multiple_names"])
    mutated = copy.deepcopy(root)
    call = _find(mutated, lambda n: n.get("kind") == "Call" and n.get("call_form") == "NominalProperty", "multi-name Property call")
    if len(call.get("children", [])) < 2:
        raise AssertionError("bare_multiple_names no longer supplies an order control")
    call["children"][0], call["children"][1] = call["children"][1], call["children"][0]
    _must_reject(
        normalizer, "Property argument source order is preserved (keyword-gap rejection)",
        lambda: _projector(normalizer, source).project(mutated),
        "Property keyword and first argument must contain only horizontal whitespace",
    )
    count += 1

    # Use the fixture source corresponding to this wire; the preceding order
    # control intentionally used the distinct bare_multiple_names source.
    source = fixtures["missing_property_argument"]["source"].encode("utf-8")
    root = _wire_root(wires["missing_property_argument"])
    mutated = copy.deepcopy(root)
    call = _find(mutated, lambda n: n.get("kind") == "Call" and n.get("call_form") == "NominalProperty", "Property call for metadata control")
    call["unmeasured_payload"] = True
    _must_reject(
        normalizer, "Property Call has no unmeasured payload",
        lambda: _projector(normalizer, source).project(mutated),
        "NominalProperty Call carries unrelated or missing candidate fields",
    )
    count += 1

    # Ordinary calls named `property` inside methods remain ordinary Calls.
    for name in ("method_property_command", "method_property_parentheses"):
        wire = wires[name]
        fixture_path = _fixture_path_for_name(name, main=True)
        selected = normalizer.compare_files(
            wire, fixture_path,
            def_field_schema=DEF_SCHEMA,
            ast_field_schema=AST_SCHEMA,
            property_schema=PROPERTY_SCHEMA,
        )
        preserved = _project_ordinary_method_without_property_selector(
            normalizer, name, fixtures[name], wire,
        )
        if (selected["ast"] != preserved["ast"] or
                selected["candidate_refs_seen"] != preserved["candidate_refs_seen"] or
                selected["projected_node_count"] != preserved["projected_node_count"]):
            raise AssertionError(f"ordinary method call named property changed under Property schema: {name}")
        count += 1
    count += _call_block_schema_controls(
        normalizer,
        fixtures["method_call_block_property"],
        wires["method_call_block_property"],
    )
    count += _property_nominal_sequence_selector_controls(
        normalizer,
        fixtures["cross_class_assignment_then_property"],
        wires["cross_class_assignment_then_property"],
    )
    count += _old_call_block_preservation_control(normalizer)
    return count


def _fixture_path_for_name(name: str, *, main: bool) -> Path:
    directory = MAIN_FIXTURE_DIRECTORY if main else BINDING_FIXTURE_DIRECTORY
    return directory / f"{name}.json"


def _validate_wire_inputs(pairs: list[list[str]]) -> tuple[Path, list[Path]]:
    if len(pairs) != len(MAIN_NAMES) + len(BINDING_NAMES):
        raise AssertionError("exactly 28 ordered --pair entries are required")
    expected_names = [("main", name) for name in MAIN_NAMES] + [("binding", name) for name in BINDING_NAMES]
    wire_dir: Path | None = None
    wires: list[Path] = []
    seen: set[Path] = set()
    for index, ((group, name), (wire_arg, fixture_arg)) in enumerate(zip(expected_names, pairs, strict=True), start=1):
        group_index = index if group == "main" else index - len(MAIN_NAMES)
        prefix = "property-main" if group == "main" else "property-binding"
        wire = Path(wire_arg)
        fixture = Path(fixture_arg)
        expected_wire_name = f"{prefix}-{group_index:02d}.wire.json"
        expected_fixture = _fixture_path_for_name(name, main=group == "main")
        if wire.name != expected_wire_name:
            raise AssertionError(f"wire order/name mismatch for {name}: expected {expected_wire_name}")
        if fixture.is_symlink() or fixture.resolve() != expected_fixture.resolve():
            raise AssertionError(f"fixture order/path mismatch for {name}: expected {expected_fixture}")
        resolved_wire = wire.resolve(strict=True)
        if not resolved_wire.is_relative_to(WIRE_RUNS_DIRECTORY.resolve()):
            raise AssertionError("wire path is outside the approved Property run directory")
        if (wire.is_symlink() or not resolved_wire.is_file() or resolved_wire.stat().st_size > MAX_WIRE_BYTES):
            raise AssertionError(f"wire is not a bounded regular file: {wire}")
        if resolved_wire in seen:
            raise AssertionError("one candidate wire was reused for multiple fixture pairs")
        seen.add(resolved_wire)
        if wire_dir is None:
            wire_dir = resolved_wire.parent
            if wire_dir.name != "wires" or wire_dir.parent.name != "private":
                raise AssertionError("wire directory does not have the fixed private/wires layout")
        elif resolved_wire.parent != wire_dir:
            raise AssertionError("all 28 wires must come from one bounded capture batch")
        wires.append(resolved_wire)
    assert wire_dir is not None
    return wire_dir, wires


def _validate_legacy_default_wire(wire_arg: str, wire_dir: Path, property_wires: list[Path]) -> Path:
    wire = Path(wire_arg)
    if wire.name != "property-legacy-default-control.wire.json" or wire.is_symlink():
        raise AssertionError("legacy preservation wire must use its fixed non-symlink filename")
    resolved = wire.resolve(strict=True)
    if (not resolved.is_file() or resolved.stat().st_size > MAX_WIRE_BYTES or
            resolved.parent != wire_dir or not resolved.is_relative_to(WIRE_RUNS_DIRECTORY.resolve())):
        raise AssertionError("legacy preservation wire must be bounded beside the 28 Property wires")
    if resolved in property_wires:
        raise AssertionError("legacy preservation wire cannot reuse a Property wire")
    return resolved


def _check_legacy_default_preservation(normalizer: Any, wire_path: Path) -> int:
    fixture_path = LEGACY_DEFAULT_FIXTURE_PATH
    if fixture_path.is_symlink() or not fixture_path.is_file():
        raise AssertionError("the fixed legacy SourceSpan fixture must be a regular file")
    fixture_bytes = fixture_path.read_bytes()
    if hashlib.sha256(fixture_bytes).hexdigest() != LEGACY_DEFAULT_FIXTURE_SHA256:
        raise AssertionError("legacy SourceSpan fixture bytes changed")
    fixture = json.loads(fixture_bytes)
    if set(fixture) != {"schema", "profile", "source_sha256", "source", "pin"}:
        raise AssertionError("legacy SourceSpan fixture envelope changed")
    source = fixture["source"]
    source_hash = hashlib.sha256(source.encode("utf-8")).hexdigest() if isinstance(source, str) else None
    if (fixture["schema"] != 1 or fixture["profile"] != "source-span" or
            source_hash != LEGACY_DEFAULT_SOURCE_SHA256 or fixture["source_sha256"] != LEGACY_DEFAULT_SOURCE_SHA256):
        raise AssertionError("legacy SourceSpan fixture source identity changed")
    pin = fixture["pin"]
    if (set(pin) != {"ast", "commit", "compiler_sha256", "node_count", "parse_mode", "projection_sha256"} or
            pin["commit"] != PIN_IDENTITY["commit"] or pin["compiler_sha256"] != LEGACY_DEFAULT_COMPILER_SHA256 or
            pin["parse_mode"] != "Normal" or pin["node_count"] != 125):
        raise AssertionError("legacy SourceSpan pin identity or node count changed")

    # Omitted selectors are the public legacy-v1 default. Compare that result
    # with an explicit legacy-v1 selection on the same real candidate wire.
    default_result = normalizer.compare_files(wire_path, fixture_path)
    explicit_result = normalizer.compare_files(
        wire_path,
        fixture_path,
        def_field_schema="legacy-v1",
        ast_field_schema="legacy-v1",
    )
    if default_result != explicit_result:
        raise AssertionError("omitted normalizer selectors differ from explicit legacy-v1")
    if (default_result["projected_node_count"] != pin["node_count"] or
            default_result["candidate_refs_seen"] <= 0):
        raise AssertionError("legacy-v1 control did not compare the complete SourceSpan tree")
    return default_result["projected_node_count"]


def _old_call_block_preservation_control(normalizer: Any) -> int:
    """Retain one authenticated pre-Property form under its original schemas."""
    fixture_path = OLD_CALL_BLOCK_FIXTURE_PATH
    wire_path = OLD_CALL_BLOCK_WIRE_PATH
    for path, expected, label in (
        (fixture_path, OLD_CALL_BLOCK_FIXTURE_SHA256, "historical call-block fixture"),
        (wire_path, OLD_CALL_BLOCK_WIRE_SHA256, "historical call-block wire"),
    ):
        if path.is_symlink() or not path.is_file():
            raise AssertionError(f"{label} must be a fixed regular file")
        if hashlib.sha256(path.read_bytes()).hexdigest() != expected:
            raise AssertionError(f"{label} bytes changed")

    fixture = json.loads(fixture_path.read_bytes())
    if (set(fixture) != {"schema", "profile", "source_sha256", "source", "pin"} or
            fixture["schema"] != 1 or fixture["profile"] != "source-span" or
            fixture["source_sha256"] != OLD_CALL_BLOCK_SOURCE_SHA256 or
            not isinstance(fixture.get("source"), str) or
            hashlib.sha256(fixture["source"].encode("utf-8")).hexdigest() != OLD_CALL_BLOCK_SOURCE_SHA256):
        raise AssertionError("historical call-block fixture source identity changed")
    pin = fixture["pin"]
    if (set(pin) != {"commit", "parse_mode", "compiler_sha256", "projection_sha256", "node_count", "ast"} or
            pin.get("commit") != PIN_IDENTITY["commit"] or
            pin.get("compiler_sha256") != PIN_IDENTITY["binary_sha256"] or
            pin.get("parse_mode") != "Normal" or pin.get("node_count") != 11 or
            pin.get("ast", {}).get("kind") != "Crystal::ClassDef"):
        raise AssertionError("historical call-block pin identity or node count changed")

    # The wire belongs to its separately authenticated historical bounded run;
    # it is a preservation input, not a claim about the current producer.
    wire = json.loads(wire_path.read_bytes())
    cases = wire.get("cases")
    if (wire.get("schema") != 1 or wire.get("candidate") != "AdamasV2" or
            not isinstance(cases, list) or len(cases) != 1 or
            cases[0].get("name") != "source-span" or cases[0].get("status") != "Complete"):
        raise AssertionError("historical call-block wire is not the authenticated Complete row")
    tree = cases[0].get("tree")
    if (not isinstance(tree, dict) or tree.get("source_sha256") != OLD_CALL_BLOCK_SOURCE_SHA256 or
            tree.get("node_count") != 16):
        raise AssertionError("historical call-block candidate tree identity changed")

    result = normalizer.compare_files(
        wire_path,
        fixture_path,
        def_field_schema=DEF_SCHEMA,
        ast_field_schema="call-block-full-ast-v1",
    )
    if (result["projected_node_count"] != 11 or result["candidate_refs_seen"] != 16 or
            set(result["candidate_ref_ids"]) != set(range(16)) or
            normalizer.first_difference(result["ast"], pin["ast"]) is not None):
        raise AssertionError("historical call-block preservation control changed")
    return 1


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--property-schema", required=True, choices=(PROPERTY_SCHEMA,))
    parser.add_argument("--def-field-schema", required=True, choices=(DEF_SCHEMA,))
    parser.add_argument("--ast-field-schema", required=True, choices=(AST_SCHEMA,))
    parser.add_argument("--legacy-default-control-wire", required=True)
    parser.add_argument("--pair", nargs=2, action="append", required=True, metavar=("WIRE", "FIXTURE"))
    args = parser.parse_args()

    normalizer = _load_normalizer()
    wire_dir, wire_paths = _validate_wire_inputs(args.pair)
    legacy_control_wire = _validate_legacy_default_wire(
        args.legacy_default_control_wire, wire_dir, wire_paths,
    )
    groups = (
        ("main", MAIN_PROVENANCE_PATH, MAIN_NAMES, MAIN_FIXTURE_DIRECTORY),
        ("binding", BINDING_PROVENANCE_PATH, BINDING_NAMES, BINDING_FIXTURE_DIRECTORY),
    )
    fixtures: dict[str, dict[str, Any]] = {}
    wires: dict[str, Path] = {}
    total_nodes = 0
    total_candidate_refs = 0
    offset = 0
    for group_name, provenance_path, names, fixture_directory in groups:
        provenance, rows = _load_group(provenance_path, names, group_name)
        group_nodes = 0
        for name, row, pair in zip(names, rows, args.pair[offset:offset + len(names)], strict=True):
            wire_arg, fixture_arg = pair
            fixture_path = Path(fixture_arg)
            expected_fixture = fixture_directory / f"{name}.json"
            fixture, pin_nodes = _validate_fixture(provenance, row, fixture_path, expected_fixture)
            result = normalizer.compare_files(
                Path(wire_arg),
                fixture_path,
                def_field_schema=args.def_field_schema,
                ast_field_schema=args.ast_field_schema,
                property_schema=args.property_schema,
            )
            if result["projected_node_count"] != pin_nodes:
                raise AssertionError(f"projected node count changed for {name}")
            if result["candidate_refs_seen"] <= 0:
                raise AssertionError(f"candidate structural traversal saw no refs for {name}")
            total_nodes += result["projected_node_count"]
            total_candidate_refs += result["candidate_refs_seen"]
            group_nodes += pin_nodes
            fixtures[name] = fixture
            wires[name] = Path(wire_arg).resolve()
        if (len(names), group_nodes) != EXPECTED_GROUP_COUNTS[group_name]:
            raise AssertionError(f"{group_name} projected node group count changed")
        offset += len(names)

    if total_nodes != sum(group[1] for group in EXPECTED_GROUP_COUNTS.values()):
        raise AssertionError(f"total pin node count changed: {total_nodes}")
    _CONTROL_FAILURES.clear()
    mutations = _mutation_controls(normalizer, fixtures, wires)
    if _CONTROL_FAILURES:
        failures = "\n".join(f"  - {failure}" for failure in _CONTROL_FAILURES)
        raise AssertionError(f"{len(_CONTROL_FAILURES)} negative-control failure(s):\n{failures}")
    if mutations != 25:
        raise AssertionError(f"Property mutation/preservation control count changed: {mutations}")
    legacy_nodes = _check_legacy_default_preservation(normalizer, legacy_control_wire)
    print(
        "Property projection passed: 22 main + 6 binding fixtures; "
        f"{total_nodes} pin nodes; {total_candidate_refs} candidate refs; "
        f"{mutations} scoped profile/schema/owner/source/order controls, including one historical call-block preservation control; "
        f"legacy default equals explicit legacy-v1 ({legacy_nodes} nodes); "
        f"wire batch {wire_dir.parent.name}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
