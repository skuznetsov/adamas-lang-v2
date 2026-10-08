#!/usr/bin/env python3
"""Offline regression for IsA-profile Call metadata against raw Pin nodes."""

from __future__ import annotations

import copy
import importlib.util
from pathlib import Path
import sys
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
HELPER_PATH = ROOT / "tools/candidate/is_a_predicate_projection.py"
FIXTURE_PATH = ROOT / "spec/frontend/fixtures/parser_source_span_full_file/is_a_receiver_layouts.json"

PROFILE = "is-a-predicate-full-ast-v1"
IS_A_SCHEMA = "is-a-predicate-v1"
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"
UNION_SCHEMA = "union-type-v1"
NOT_SCHEMA = "unary-not-v1"


def _load(path: Path, name: str) -> Any:
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"cannot load {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


normalizer = _load(NORMALIZER_PATH, "is_a_call_metadata_normalizer")
helper = _load(HELPER_PATH, "is_a_call_metadata_helper")


def _exact_equal(left: Any, right: Any, path: str = "$") -> None:
    if type(left) is not type(right):
        raise AssertionError(f"{path}: type differs ({type(left).__name__} != {type(right).__name__})")
    if isinstance(left, dict):
        if set(left) != set(right):
            raise AssertionError(f"{path}: keys differ ({sorted(left)} != {sorted(right)})")
        for key in sorted(left):
            _exact_equal(left[key], right[key], f"{path}.{key}")
    elif isinstance(left, list):
        if len(left) != len(right):
            raise AssertionError(f"{path}: list lengths differ ({len(left)} != {len(right)})")
        for index, (left_item, right_item) in enumerate(zip(left, right, strict=True)):
            _exact_equal(left_item, right_item, f"{path}[{index}]")
    elif left != right:
        raise AssertionError(f"{path}: {left!r} != {right!r}")


def _pin_calls(node: Any) -> list[dict[str, Any]]:
    found: list[dict[str, Any]] = []
    pending = [node]
    while pending:
        current = pending.pop()
        if not isinstance(current, dict):
            continue
        if current.get("kind") == "Crystal::Call":
            found.append(current)
        pending.extend(
            child.get("node") for child in current.get("children", [])
            if isinstance(child, dict)
        )
    return found


def _call_raw_from_pin(pin_node: dict[str, Any], source: bytes, ref_base: int = 0) -> dict[str, Any]:
    fields = pin_node.get("fields")
    location = pin_node.get("location")
    end_location = pin_node.get("end_location")
    name_location = pin_node.get("name_location")
    if (
        not isinstance(fields, dict)
        or not isinstance(fields.get("name"), str)
        or type(fields.get("has_obj")) is not bool
        or not isinstance(location, dict)
        or not isinstance(end_location, dict)
        or not isinstance(name_location, dict)
    ):
        raise AssertionError("measured Pin Call is missing source/name fields")
    name = fields["name"]
    start = location.get("byte_offset")
    inclusive_end = end_location.get("byte_offset")
    name_start = name_location.get("byte_offset")
    if any(type(value) is not int for value in (start, inclusive_end, name_start)):
        raise AssertionError("measured Pin Call has a non-integer source coordinate")
    name_end = name_start + len(name.encode("utf-8"))
    end = inclusive_end + 1
    if source[start:end] != (source[start:name_start] + name.encode("utf-8")):
        raise AssertionError("Pin Call source span does not reach its authored method name")
    raw_children: list[dict[str, Any]] = []
    if fields["has_obj"]:
        pin_obj = next(
            (child.get("node") for child in pin_node.get("children", [])
             if isinstance(child, dict) and child.get("edge") == "obj"),
            None,
        )
        if not isinstance(pin_obj, dict) or pin_obj.get("kind") != "Crystal::Call":
            raise AssertionError("measured wrapper Call lacks its Pin Call receiver")
        raw_children.append(_call_raw_from_pin(pin_obj, source, ref_base + 1))
    call_form = "Receiver" if fields["has_obj"] else "Implicit"
    return {
        "ref": ref_base,
        "kind": "Call",
        "span": [start, end],
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "name": name,
        "name_span": [name_start, name_end],
        "call_form": call_form,
        "children": raw_children,
    }


def _without_ids(value: Any) -> Any:
    if isinstance(value, dict):
        return {key: _without_ids(item) for key, item in value.items() if key != "id"}
    if isinstance(value, list):
        return [_without_ids(item) for item in value]
    return value


def _pin_shape(node: dict[str, Any]) -> dict[str, Any]:
    return _without_ids(node)


def _candidate_pin_shape(node: dict[str, Any]) -> dict[str, Any]:
    """Drop candidate-local identity while retaining every semantic Pin field."""
    return _without_ids(node)


def _make_projector(source: bytes, *, route: str) -> Any:
    if route == "is-a":
        return normalizer.SourceSpanProjector(
            source,
            profile=PROFILE,
            is_a_predicate_schema=IS_A_SCHEMA,
            def_field_schema=DEF_SCHEMA,
            ast_field_schema=AST_SCHEMA,
            union_type_schema=UNION_SCHEMA,
            unary_not_schema=NOT_SCHEMA,
        )
    if route == "generic-full-ast":
        return normalizer.SourceSpanProjector(
            source,
            profile="source-span",
            def_field_schema=DEF_SCHEMA,
            ast_field_schema=AST_SCHEMA,
        )
    if route == "legacy-union":
        return normalizer.SourceSpanProjector(
            source,
            profile="source-span",
            def_field_schema="shared-types-v1",
            ast_field_schema=AST_SCHEMA,
            union_type_schema=UNION_SCHEMA,
        )
    raise AssertionError(f"unknown route {route}")


def _emit(projector: Any, raw: dict[str, Any]) -> dict[str, Any]:
    return projector.emit(raw, context="expression").node


def main() -> int:
    fixture = helper.load_raw_fixture(FIXTURE_PATH, expected_profile=PROFILE)
    source = fixture["source"].encode("utf-8")
    calls = _pin_calls(fixture["pin"]["ast"])
    by_name = {
        node["fields"].get("name"): node
        for node in calls
        if isinstance(node.get("fields"), dict)
    }
    expected_names = {"value_factory", "wrapper"}
    if not expected_names <= by_name.keys():
        raise AssertionError(f"raw Pin fixture is missing required Calls: {sorted(expected_names - by_name.keys())}")

    for name in sorted(expected_names):
        pin_node = by_name[name]
        pin_size = pin_node["fields"].get("name_size")
        if type(pin_size) is not int or pin_size != len(name.encode("utf-8")):
            raise AssertionError(f"raw Pin {name} name_size is not an exact integer matching its source name")
        raw = _call_raw_from_pin(pin_node, source)
        expected = _pin_shape(pin_node)
        actual = _candidate_pin_shape(_emit(_make_projector(source, route="is-a"), raw))
        try:
            _exact_equal(actual, expected, f"PinCall({name})")
        except AssertionError as error:
            raise AssertionError(f"IsA full-AST Call {name} differs from authenticated Pin: {error}") from error

    sensitivity = copy.deepcopy(_pin_shape(by_name["value_factory"]))
    sensitivity["fields"]["name_size"] = True
    try:
        _exact_equal(sensitivity, _pin_shape(by_name["value_factory"]), "name_size type sensitivity")
    except AssertionError:
        pass
    else:
        raise AssertionError("Call metadata comparison did not distinguish bool from integer name_size")

    implicit_raw = _call_raw_from_pin(by_name["value_factory"], source)
    generic_fields = _emit(_make_projector(source, route="generic-full-ast"), implicit_raw)["fields"]
    if type(generic_fields.get("name_size")) is not int or generic_fields["name_size"] != 13:
        raise AssertionError("ordinary generic full-AST control lost the Pin name_size integer")
    legacy_fields = _emit(_make_projector(source, route="legacy-union"), implicit_raw)["fields"]
    if "name_size" in legacy_fields:
        raise AssertionError("legacy Union Call field shape widened with name_size")

    for kwargs in (
        {
            "profile": PROFILE,
            "is_a_predicate_schema": IS_A_SCHEMA,
            "def_field_schema": DEF_SCHEMA,
            "ast_field_schema": AST_SCHEMA,
            "union_type_schema": None,
            "unary_not_schema": NOT_SCHEMA,
        },
        {
            "profile": PROFILE,
            "is_a_predicate_schema": IS_A_SCHEMA,
            "def_field_schema": DEF_SCHEMA,
            "ast_field_schema": AST_SCHEMA,
            "union_type_schema": UNION_SCHEMA,
            "unary_not_schema": NOT_SCHEMA,
            "index_read_schema": "index-read-v1",
        },
    ):
        try:
            normalizer.SourceSpanProjector(source, **kwargs)
        except normalizer.ProjectionError:
            pass
        else:
            raise AssertionError("invalid IsA tuple was accepted")

    print("PASS IsA value_factory/wrapper Call metadata matches raw Pin; generic full-AST retains name_size; legacy Union remains unchanged; invalid tuples refuse")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
