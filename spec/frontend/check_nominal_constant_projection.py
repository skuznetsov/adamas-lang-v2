#!/usr/bin/env python3
"""Check the fixed nominal-constant full-AST wires and selector boundary."""

from __future__ import annotations

import argparse
import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import sys
from typing import Any, Callable


ROOT = Path(__file__).resolve().parents[2]
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
PROVENANCE_PATH = ROOT / "spec/frontend/fixtures/nominal_constant_full_ast_provenance.json"
STATUS_PATH = ROOT / "spec/frontend/fixtures/nominal_constant_member_status_cases.json"
FIXTURE_DIRECTORY = ROOT / "spec/frontend/fixtures/parser_source_span_nominal_constant_v1"
WIRE_RUNS_DIRECTORY = ROOT / ".cache/oracle/verification/nominal-constant-design/preparation/postimplementation/runs"

NOMINAL_CONSTANT_SCHEMA = "nominal-constant-v1"
PROPERTY_SCHEMA = "property-nominal-v1"
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"
PROVENANCE_PROFILE = "nominal-constant-full-ast-provenance-v1"
FIXTURE_PROFILE = "nominal-constant-full-ast-v1"
PIN_IDENTITY = {
    "commit": "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef",
    "tree": "730a7bb495489de56f9d9681e2f6fbcf86d64794",
    "binary_sha256": "a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6",
    "parse_mode": "Normal",
}
EXPECTED_NAMES = (
    "root_version_barrier",
    "module_integer",
    "class_string",
    "struct_boolean",
    "abstract_class_integer",
    "nested_module",
    "nested_class",
    "qualified_lhs",
    "global_lhs",
    "relative_rhs_path",
    "qualified_rhs_path",
    "global_rhs_path",
    "property_untyped_rhs_binding_order",
    "ordinary_property_bare_call_preservation",
    "sibling_constant_order",
    "nested_owner_then_sibling",
    "method_local_preservation",
    "property_declaration_preservation",
    "ordinary_property_call_preservation",
    "private_constant_prefix",
    "protected_constant_prefix",
    "private_nominal_enclosure",
)
EXPECTED_NODE_COUNTS = (5, 5, 5, 5, 5, 7, 7, 5, 5, 5, 5, 5, 12, 4, 9, 14, 8, 7, 4, 6, 6, 6)
EXPECTED_TOTAL_NODES = 140
MAX_WIRE_BYTES = 1_048_576

_CONTROL_FAILURES: list[str] = []


def _load_normalizer():
    module_name = "_adamas_nominal_constant_projection_normalizer"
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
    if set(node) != {"id", "kind", "location", "end_location", "name_location", "fields", "children"}:
        raise AssertionError(f"pin AST {node.get('kind')} has an unexpected full-AST node envelope")
    if not isinstance(node.get("fields"), dict) or not isinstance(node.get("children"), list):
        raise AssertionError(f"pin AST {node.get('kind')} lacks exact fields/children containers")
    yield node
    for child in node["children"]:
        if not isinstance(child, dict) or set(child) != {"edge", "node"} or not isinstance(child.get("edge"), str):
            raise AssertionError("pin AST child does not have its exact edge/node envelope")
        yield from _pin_walk(child["node"])


def _load_manifest() -> tuple[dict[str, Any], dict[str, dict[str, Any]]]:
    provenance_bytes = PROVENANCE_PATH.read_bytes()
    provenance = json.loads(provenance_bytes)
    if set(provenance) != {
        "schema", "profile", "claim_scope", "source_encoding", "selectors", "pin", "capture",
        "observed_candidate_baseline_counts", "proposed_candidate_counts", "fixture_count", "pin_node_count", "fixtures",
    }:
        raise AssertionError("nominal constant provenance has an unexpected envelope")
    if provenance["schema"] != 1 or provenance["profile"] != PROVENANCE_PROFILE or provenance["source_encoding"] != "UTF-8":
        raise AssertionError("nominal constant provenance schema/profile changed")
    if provenance["selectors"] != {
        "nominal_constant_schema": NOMINAL_CONSTANT_SCHEMA,
        "property_schema": PROPERTY_SCHEMA,
        "def_field_schema": DEF_SCHEMA,
        "ast_field_schema": AST_SCHEMA,
    }:
        raise AssertionError("nominal constant provenance selector tuple changed")
    if provenance["pin"] != PIN_IDENTITY:
        raise AssertionError("nominal constant provenance pin identity changed")
    capture = provenance["capture"]
    if (
        not isinstance(capture, dict) or capture.get("observed_candidate_baseline_is_not_proposal") is not True or
        capture.get("source_profile") != {"members": 54, "bytes": 574383, "maximum_member_bytes": 42660}
    ):
        raise AssertionError("provenance no longer separates observed baseline from proposal or source profile")
    if provenance["observed_candidate_baseline_counts"] != {
        "Complete": 4, "Unsupported": 36, "Rejected": 0, "observer_errors": 0,
    }:
        raise AssertionError("observed candidate baseline changed")
    if provenance["proposed_candidate_counts"] != {"Complete": 22, "Unsupported": 12, "Rejected": 6}:
        raise AssertionError("proposed candidate partition changed")
    rows = provenance["fixtures"]
    if (
        not isinstance(rows, list) or provenance["fixture_count"] != len(EXPECTED_NAMES) or
        provenance["pin_node_count"] != EXPECTED_TOTAL_NODES or len(rows) != len(EXPECTED_NAMES) or
        tuple(row.get("name") for row in rows) != EXPECTED_NAMES or
        tuple(row.get("pin_node_count") for row in rows) != EXPECTED_NODE_COUNTS
    ):
        raise AssertionError("nominal constant fixture inventory/order/node counts changed")

    status = json.loads(STATUS_PATH.read_bytes())
    if (
        not isinstance(status, dict) or status.get("schema") != 1 or
        status.get("profile") != "nominal-constant-member-status-cases-v1" or
        not isinstance(status.get("cases"), list) or len(status["cases"]) != 40 or
        status.get("proposed_counts") != {
            "Complete": 22, "Unsupported": 12, "Rejected": 6, "tree_free_noncomplete": 18,
            "selected_fixture_cases": 22, "selected_pin_ast_nodes": 140,
        }
    ):
        raise AssertionError("40-row candidate-status matrix changed")
    complete_names = tuple(
        row.get("name") for row in status["cases"] if row.get("proposed_candidate_status") == "Complete"
    )
    if complete_names != EXPECTED_NAMES:
        raise AssertionError("selected fixture inventory no longer equals the 22 proposed Complete rows")

    fixtures: dict[str, dict[str, Any]] = {}
    for row in rows:
        name = row["name"]
        expected_path = FIXTURE_DIRECTORY / f"{name}.json"
        if set(row) != {
            "name", "fixture_path", "fixture_sha256", "source_sha256", "root_kind", "pin_node_count", "capture_status",
        }:
            raise AssertionError(f"provenance row has an unexpected envelope: {name}")
        if row["fixture_path"] != expected_path.relative_to(ROOT).as_posix() or row["capture_status"] != "Accepted":
            raise AssertionError(f"fixture provenance path/status changed: {name}")
        if expected_path.is_symlink() or not expected_path.is_file():
            raise AssertionError(f"fixed fixture is missing or a symlink: {name}")
        fixture_bytes = expected_path.read_bytes()
        if hashlib.sha256(fixture_bytes).hexdigest() != row["fixture_sha256"]:
            raise AssertionError(f"fixture bytes differ from provenance: {name}")
        fixture = json.loads(fixture_bytes)
        if set(fixture) != {"schema", "profile", "source_sha256", "source", "pin"}:
            raise AssertionError(f"fixture has an unexpected envelope: {name}")
        if type(fixture["schema"]) is not int or fixture["schema"] != 1 or fixture["profile"] != FIXTURE_PROFILE:
            raise AssertionError(f"fixture schema/profile changed: {name}")
        source = fixture["source"]
        if not isinstance(source, str):
            raise AssertionError(f"fixture source is not UTF-8 text: {name}")
        source_hash = hashlib.sha256(source.encode("utf-8")).hexdigest()
        if source_hash != fixture["source_sha256"] or source_hash != row["source_sha256"]:
            raise AssertionError(f"fixture source digest changed: {name}")
        pin = fixture["pin"]
        if set(pin) != {"commit", "parse_mode", "compiler_sha256", "parse_status", "root_kind", "node_count", "ast"}:
            raise AssertionError(f"fixture pin envelope changed: {name}")
        if (
            pin["commit"] != PIN_IDENTITY["commit"] or pin["parse_mode"] != "Normal" or
            pin["compiler_sha256"] != PIN_IDENTITY["binary_sha256"] or pin["parse_status"] != "accepted" or
            pin["root_kind"] != row["root_kind"] or pin["node_count"] != row["pin_node_count"]
        ):
            raise AssertionError(f"fixture pin identity/status/count changed: {name}")
        nodes = list(_pin_walk(pin["ast"]))
        if (
            not nodes or pin["ast"].get("kind") != row["root_kind"] or
            len(nodes) != row["pin_node_count"] or
            [node.get("id") for node in nodes] != list(range(len(nodes)))
        ):
            raise AssertionError(f"fixture pin AST preorder/count changed: {name}")
        fixtures[name] = fixture

    return provenance, fixtures


def _fixture_path(name: str) -> Path:
    return FIXTURE_DIRECTORY / f"{name}.json"


def _validate_wire_inputs(pairs: list[list[str]]) -> tuple[Path, list[Path]]:
    if len(pairs) != len(EXPECTED_NAMES):
        raise AssertionError(f"expected exactly {len(EXPECTED_NAMES)} ordered wire/fixture pairs")
    run_root = WIRE_RUNS_DIRECTORY.resolve()
    wire_dir: Path | None = None
    wires: list[Path] = []
    seen: set[Path] = set()
    for index, (name, pair) in enumerate(zip(EXPECTED_NAMES, pairs, strict=True), start=1):
        wire_arg, fixture_arg = pair
        wire = Path(wire_arg)
        fixture = Path(fixture_arg)
        if wire.name != f"nominal-constant-{index:02d}.wire.json":
            raise AssertionError(f"wire order/name mismatch for {name}")
        if fixture.is_symlink() or fixture.resolve() != _fixture_path(name).resolve():
            raise AssertionError(f"fixture order/path mismatch for {name}")
        if wire.is_symlink():
            raise AssertionError(f"wire is a symlink: {wire}")
        resolved = wire.resolve(strict=True)
        if not resolved.is_relative_to(run_root) or not resolved.is_file() or resolved.stat().st_size > MAX_WIRE_BYTES:
            raise AssertionError(f"wire is outside the bounded run root or exceeds its size cap: {wire}")
        if resolved in seen:
            raise AssertionError("one candidate wire was reused for multiple fixture pairs")
        seen.add(resolved)
        if wire_dir is None:
            wire_dir = resolved.parent
            if wire_dir.name != "wires" or wire_dir.parent.name != "private":
                raise AssertionError("wire directory must use the fixed private/wires layout")
        elif resolved.parent != wire_dir:
            raise AssertionError("all 22 wires must come from one bounded capture batch")
        wires.append(resolved)
    assert wire_dir is not None
    return wire_dir, wires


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


def _raw_node(ref: int, kind: str, span: tuple[int, int], children: list[dict[str, Any]], **fields: Any) -> dict[str, Any]:
    return {
        "ref": ref, "kind": kind, "span": [span[0], span[1]],
        "path_is_absolute": False, "is_struct": False, "is_abstract": False,
        "children": children, **fields,
    }


class _Refs:
    def __init__(self) -> None:
        self.value = 0

    def next(self) -> int:
        result = self.value
        self.value += 1
        return result


def _raw_path(source: str, refs: _Refs, start: int, names: tuple[str, ...], *, absolute: bool = False) -> dict[str, Any]:
    cursor = start + (2 if absolute else 0)
    if absolute:
        while cursor < len(source) and source[cursor] in " \t":
            cursor += 1
    segments = []
    for index, name in enumerate(names):
        segment_start = source.index(name, cursor)
        segment_end = segment_start + len(name.encode("utf-8"))
        segments.append(_raw_node(refs.next(), "PathSegment", (segment_start, segment_end), [], name=name))
        cursor = segment_end
        if index + 1 < len(names):
            separator = source.index("::", cursor)
            cursor = separator + 2
            while cursor < len(source) and source[cursor] in " \t":
                cursor += 1
    end = segments[-1]["span"][1]
    return _raw_node(
        refs.next(), "Path", (start, end), segments, path_is_absolute=absolute,
    )


def _raw_number(source: str, refs: _Refs, start: int, spelling: str = "1") -> dict[str, Any]:
    end = start + len(spelling.encode("utf-8"))
    return _raw_node(
        refs.next(), "NumberLiteral", (start, end), [], value=spelling,
        integer_literal={"kind": "Decimal", "raw_spelling": spelling, "value": int(spelling)},
    )


def _raw_assignment(
    source: str,
    refs: _Refs,
    target_start: int,
    target_names: tuple[str, ...] = ("VALUE",),
    *,
    target_absolute: bool = False,
    target_span_end: int | None = None,
    rhs_kind: str = "NumberLiteral",
    call_form: str = "Implicit",
    rhs_path_names: tuple[str, ...] | None = None,
    rhs_absolute: bool = False,
) -> dict[str, Any]:
    target = _raw_path(source, refs, target_start, target_names, absolute=target_absolute)
    target_end = target_span_end if target_span_end is not None else target["span"][1]
    equals = source.index("=", target_end)
    value_start = equals + 1
    while value_start < len(source) and source[value_start] in " \t":
        value_start += 1
    if rhs_path_names is not None:
        value = _raw_path(source, refs, value_start, rhs_path_names, absolute=rhs_absolute)
    elif rhs_kind == "NumberLiteral":
        value = _raw_number(source, refs, value_start)
    elif rhs_kind == "Call":
        name = "prior"
        value = _raw_node(
            refs.next(), "Call", (value_start, value_start + len(name)), [],
            name=name, name_span=[value_start, value_start + len(name)], call_form=call_form,
        )
    else:
        value = _raw_node(refs.next(), rhs_kind, (value_start, value_start + 1), [])
    start = target["span"][0]
    end = value["span"][1]
    return _raw_node(refs.next(), "Assign", (start, end), [target, value])


def _direct_member_tree(
    source: str,
    *,
    target_names: tuple[str, ...] = ("VALUE",),
    visibility: str | None = None,
    wrapped_class: bool = False,
    rhs_kind: str = "NumberLiteral",
    call_form: str = "Implicit",
    path_whitespace: bool = False,
    target_absolute: bool = False,
    rhs_path_names: tuple[str, ...] | None = None,
    rhs_absolute: bool = False,
) -> tuple[dict[str, Any], int]:
    refs = _Refs()
    owner_keyword = "module " if source.startswith("module ") else "class "
    owner_start = source.index(owner_keyword)
    owner_name_start = owner_start + len(owner_keyword)
    owner_path = _raw_path(source, refs, owner_name_start, ("M" if owner_keyword == "module " else "C",))
    end_start = source.rfind("\nend\n") + 1
    if end_start == 0:
        end_start = source.rfind("\nend") + 1
    target_token = "::" if target_absolute else target_names[0]
    target_start = source.index(target_token, owner_path["span"][1])
    if path_whitespace and len(target_names) > 1:
        first_end = target_start + len(target_names[0])
        target_start = target_start
        # The candidate claims a contiguous qualified path even though source has
        # a space before ::; the geometry guard must reject it.
        separator = source.index("::", first_end)
        path_segment_source_end = first_end
        del separator, path_segment_source_end
    assignment = _raw_assignment(
        source, refs, target_start, target_names,
        target_absolute=target_absolute,
        rhs_kind=rhs_kind, call_form=call_form,
        rhs_path_names=rhs_path_names, rhs_absolute=rhs_absolute,
    )
    if path_whitespace and len(target_names) > 1:
        path = assignment["children"][0]
        first = path["children"][0]
        second = path["children"][1]
        first_end = first["span"][1]
        second_start = source.index(target_names[1], first_end)
        second["span"] = [second_start, second_start + len(target_names[1])]
        path["span"] = [path["span"][0], second["span"][1]]
        assignment["span"] = [assignment["span"][0], assignment["span"][1]]
    member = assignment
    if visibility is not None:
        word = visibility.lower()
        wrapper_start = source.index(word)
        member = _raw_node(
            refs.next(), "VisibilityModifier", (wrapper_start, assignment["span"][1]), [assignment],
            visibility=visibility,
        )
    body = _raw_node(refs.next(), "NominalBody", (member["span"][0], member["span"][1]), [member])
    owner_kind = "ModuleDef" if owner_keyword == "module " else "ClassDef"
    owner_span = (owner_start, end_start + 3)
    owner = _raw_node(
        refs.next(), owner_kind, owner_span, [owner_path, body],
        end_span=[end_start, end_start + 3],
    )
    if wrapped_class:
        modifier_start = source.index("private ")
        owner = _raw_node(
            refs.next(), "VisibilityModifier", (modifier_start, owner_span[1]), [owner], visibility="Private",
        )
    return owner, refs.value


def _synthetic_projector(normalizer: Any, source: str):
    return normalizer.SourceSpanProjector(
        source.encode("utf-8"),
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
        property_schema=PROPERTY_SCHEMA,
        nominal_constant_schema=NOMINAL_CONSTANT_SCHEMA,
    )


def _run_projection_controls(normalizer: Any) -> int:
    controls = 0
    positive_source = "class C\n  VALUE = 1\nend\n"
    tree, _ = _direct_member_tree(positive_source)
    _synthetic_projector(normalizer, positive_source).project(tree)
    controls += 1

    class_variable_source = "class C\n  @@VALUE = 1\nend\n"
    tree, _ = _direct_member_tree(class_variable_source, target_names=("@@VALUE",))
    assignment = tree["children"][1]["children"][0]
    old_target = assignment["children"][0]
    assignment["children"][0] = _raw_node(
        old_target["ref"], "ClassVariable", tuple(old_target["span"]), [], name="@@VALUE",
    )
    class_variable_projection = _synthetic_projector(normalizer, class_variable_source).project(tree)
    class_variable_assignment = class_variable_projection["ast"]["children"][1]["node"]
    if class_variable_assignment["children"][0]["node"]["kind"] != "Crystal::ClassVar":
        raise AssertionError("new constant selector changed direct ClassVariable Assign projection")
    controls += 1

    old_selector_projection = normalizer.SourceSpanProjector(
        class_variable_source.encode("utf-8"),
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
        property_schema=PROPERTY_SCHEMA,
    ).project(tree)
    if old_selector_projection["ast"]["children"][1]["node"]["children"][0]["node"]["kind"] != "Crystal::ClassVar":
        raise AssertionError("omitting nominal_constant_schema changed the existing ClassVariable projection")
    normalizer.validate_fixture_profile(
        "source-span", def_field_schema="legacy-v1", ast_field_schema="legacy-v1", property_schema=None,
    )
    normalizer.validate_fixture_profile(
        "property-nominal-full-ast-v1",
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
        property_schema=PROPERTY_SCHEMA,
    )
    controls += 2

    visible_source = "module M\n  private VALUE = 1\nend\n"
    tree, _ = _direct_member_tree(visible_source, visibility="Private")
    _synthetic_projector(normalizer, visible_source).project(tree)
    controls += 1

    enclosure_source = "private class C\n  VALUE = 1\nend\n"
    tree, _ = _direct_member_tree(enclosure_source, wrapped_class=True)
    _synthetic_projector(normalizer, enclosure_source).project(tree)
    controls += 1

    absolute_target_source = "module M\n  ::Other::VALUE = 1\nend\n"
    tree, _ = _direct_member_tree(
        absolute_target_source, target_names=("Other", "VALUE"), target_absolute=True,
    )
    absolute_target = _synthetic_projector(normalizer, absolute_target_source).project(tree)
    target_assignment = absolute_target["ast"]["children"][1]["node"]
    constant_target = target_assignment["children"][0]["node"]
    if constant_target["fields"].get("global") is not True:
        raise AssertionError("explicit absolute target fixture did not preserve Path.global")
    controls += 1

    absolute_rhs_source = "module M\n  VALUE = ::Other::VALUE\nend\n"
    tree, _ = _direct_member_tree(
        absolute_rhs_source, rhs_path_names=("Other", "VALUE"), rhs_absolute=True,
    )
    absolute_rhs = _synthetic_projector(normalizer, absolute_rhs_source).project(tree)
    rhs_assignment = absolute_rhs["ast"]["children"][1]["node"]
    constant_rhs = rhs_assignment["children"][1]["node"]
    if constant_rhs["fields"].get("global") is not True:
        raise AssertionError("explicit absolute RHS fixture did not preserve Path.global")
    controls += 1

    no_selector = normalizer.SourceSpanProjector(
        positive_source.encode("utf-8"),
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
        property_schema=PROPERTY_SCHEMA,
    )
    _must_reject(
        normalizer, "default selector fences direct Path Assign",
        lambda: no_selector.project(_direct_member_tree(positive_source)[0]),
        "Path-target Assign requires the explicit direct nominal constant owner schema",
    )
    controls += 1

    profile_cases = (
        ("constant profile rejects omitted constant selector", {
            "def_field_schema": DEF_SCHEMA, "ast_field_schema": AST_SCHEMA, "property_schema": PROPERTY_SCHEMA,
            "nominal_constant_schema": None,
        }, "nominal-constant-full-ast-v1 fixture requires explicit nominal-constant-v1 selector"),
        ("constant profile rejects omitted Property selector", {
            "def_field_schema": DEF_SCHEMA, "ast_field_schema": AST_SCHEMA, "property_schema": None,
            "nominal_constant_schema": NOMINAL_CONSTANT_SCHEMA,
        }, "nominal-constant-full-ast-v1 fixture requires nominal-constant-v1 with property-nominal-v1, call-block-full-ast-v1 Def, and generic-types-v2 AST selectors"),
        ("constant profile rejects incompatible AST selector", {
            "def_field_schema": DEF_SCHEMA, "ast_field_schema": "call-block-full-ast-v1", "property_schema": PROPERTY_SCHEMA,
            "nominal_constant_schema": NOMINAL_CONSTANT_SCHEMA,
        }, "nominal-constant-full-ast-v1 fixture requires nominal-constant-v1 with property-nominal-v1, call-block-full-ast-v1 Def, and generic-types-v2 AST selectors"),
        ("Property profile rejects constant selector", {
            "def_field_schema": DEF_SCHEMA, "ast_field_schema": AST_SCHEMA, "property_schema": PROPERTY_SCHEMA,
            "nominal_constant_schema": NOMINAL_CONSTANT_SCHEMA,
        }, "Property fixture profile does not admit the nominal constant selector"),
    )
    for label, selectors, expected in profile_cases:
        _must_reject(
            normalizer, label,
            lambda selectors=selectors: normalizer.validate_fixture_profile(
                "property-nominal-full-ast-v1" if "Property profile" in label else FIXTURE_PROFILE,
                **selectors,
            ),
            expected,
        )
        controls += 1

    private_prefix_source = "module M\n  privateVALUE = 1\nend\n"
    tree, _ = _direct_member_tree(private_prefix_source, visibility="Private")
    _must_reject(
        normalizer, "privateVALUE boundary is rejected",
        lambda: _synthetic_projector(normalizer, private_prefix_source).project(tree),
        "nominal constant visibility must own its exact source token",
    )
    controls += 1

    unknown_visibility_source = "module M\n  private VALUE = 1\nend\n"
    tree, _ = _direct_member_tree(unknown_visibility_source, visibility="Private")
    tree["children"][1]["children"][0]["visibility"] = "Internal"
    _must_reject(
        normalizer, "visibility metadata outside Private/Protected is rejected",
        lambda: _synthetic_projector(normalizer, unknown_visibility_source).project(tree),
        "nominal constant visibility must be Private or Protected",
    )
    controls += 1

    wrong_source_visibility = "module M\n  protected VALUE = 1\nend\n"
    tree, _ = _direct_member_tree(wrong_source_visibility, visibility="Protected")
    tree["children"][1]["children"][0]["visibility"] = "Private"
    _must_reject(
        normalizer, "visibility metadata must match source token",
        lambda: _synthetic_projector(normalizer, wrong_source_visibility).project(tree),
        "nominal constant visibility must own its exact source token",
    )
    controls += 1

    path_source = "class C\n  Other ::VALUE = 1\nend\n"
    tree, _ = _direct_member_tree(path_source, target_names=("Other", "VALUE"), path_whitespace=True)
    _must_reject(
        normalizer, "Path separator cannot be split by whitespace",
        lambda: _synthetic_projector(normalizer, path_source).project(tree),
        "nominal constant target Path internal :: must begin exactly at the previous segment end",
    )
    controls += 1

    swapped_source = "class C\n  VALUE = Other\nend\n"
    swapped_tree, _ = _direct_member_tree(swapped_source, rhs_path_names=("Other",))
    assignment = swapped_tree["children"][1]["children"][0]
    assignment["children"].reverse()
    _must_reject(
        normalizer, "Assign children retain target/value order",
        lambda: _synthetic_projector(normalizer, swapped_source).project(swapped_tree),
        "nominal constant Assign span must cover its ordered target and value",
    )
    controls += 1

    unsupported_rhs_source = "class C\n  VALUE = 1\nend\n"
    tree, _ = _direct_member_tree(unsupported_rhs_source, rhs_kind="And")
    _must_reject(
        normalizer, "And RHS stays outside the allowlist",
        lambda: _synthetic_projector(normalizer, unsupported_rhs_source).project(tree),
        "nominal constant RHS kind And is outside the allowlist",
    )
    controls += 1

    receiver_call_source = "class C\n  VALUE = prior\nend\n"
    tree, _ = _direct_member_tree(receiver_call_source, rhs_kind="Call", call_form="Receiver")
    _must_reject(
        normalizer, "receiver Call cannot masquerade as a bare RHS Call",
        lambda: _synthetic_projector(normalizer, receiver_call_source).project(tree),
        "nominal constant Call RHS must be a bare zero-child Implicit Call",
    )
    controls += 1

    root_visible_source = "private VALUE = 1\n"
    root_refs = _Refs()
    target_start = root_visible_source.index("VALUE")
    assignment = _raw_assignment(root_visible_source, root_refs, target_start)
    wrapper_start = root_visible_source.index("private")
    root = _raw_node(
        root_refs.next(), "VisibilityModifier", (wrapper_start, assignment["span"][1]), [assignment],
        visibility="Private",
    )
    _must_reject(
        normalizer, "root visibility wrapper has no final nominal owner",
        lambda: _synthetic_projector(normalizer, root_visible_source).project(root),
        "visibility-wrapped Assign requires the explicit direct nominal constant owner schema",
    )
    controls += 1

    invalid_context_error = "Path-target Assign is only admitted as a direct nominal constant member"
    constant_module = normalizer._constant_projection_module()
    _must_reject(
        normalizer, "constant helper rejects arbitrary expression context",
        lambda: normalizer._project_constant_assignment(
            _synthetic_projector(normalizer, positive_source),
            _direct_member_tree(positive_source)[0]["children"][1]["children"][0],
            "expression",
        ),
        invalid_context_error,
    )
    controls += 1

    if _CONTROL_FAILURES:
        raise AssertionError(f"{len(_CONTROL_FAILURES)} projection control failure(s):\n" + "\n".join(_CONTROL_FAILURES))
    return controls


def _run_wires(normalizer: Any, provenance: dict[str, Any], fixtures: dict[str, dict[str, Any]], pairs: list[list[str]]) -> tuple[int, Path]:
    wire_dir, wires = _validate_wire_inputs(pairs)
    projected_nodes = 0
    for name, wire, expected_nodes in zip(EXPECTED_NAMES, wires, EXPECTED_NODE_COUNTS, strict=True):
        result = normalizer.compare_files(
            wire,
            _fixture_path(name),
            def_field_schema=DEF_SCHEMA,
            ast_field_schema=AST_SCHEMA,
            property_schema=PROPERTY_SCHEMA,
            nominal_constant_schema=NOMINAL_CONSTANT_SCHEMA,
        )
        if result["projected_node_count"] != expected_nodes:
            raise AssertionError(f"{name} projected {result['projected_node_count']} nodes, expected {expected_nodes}")
        projected_nodes += result["projected_node_count"]
    if projected_nodes != provenance["pin_node_count"]:
        raise AssertionError(f"projected {projected_nodes} nodes, expected {provenance['pin_node_count']}")
    return projected_nodes, wire_dir


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--pair", nargs=2, action="append", default=[], metavar=("WIRE", "FIXTURE"))
    parser.add_argument(
        "--preflight",
        action="store_true",
        help="validate frozen fixture inventory and pure-Python selector/forgery controls without candidate wires",
    )
    args = parser.parse_args()
    if bool(args.preflight) == bool(args.pair):
        parser.error("choose --preflight or provide exactly 22 --pair WIRE FIXTURE arguments")
    try:
        provenance, fixtures = _load_manifest()
        normalizer = _load_normalizer()
        controls = _run_projection_controls(normalizer)
        if args.preflight:
            print(
                "nominal constant projection preflight passed: "
                f"22 frozen fixtures / {EXPECTED_TOTAL_NODES} pin nodes; {controls} selector/forgery controls; "
                "candidate wire capture still required after root review"
            )
            return 0
        nodes, wire_dir = _run_wires(normalizer, provenance, fixtures, args.pair)
    except (AssertionError, ValueError, KeyError, TypeError, OSError) as error:
        print(f"nominal constant projection failed: {error}")
        return 1
    print(
        "nominal constant projection passed: "
        f"22 exact fixtures / {nodes} pin AST nodes; {controls} selector/forgery controls; "
        f"wire batch {wire_dir.parent.name}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
