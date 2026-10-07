#!/usr/bin/env python3
"""Offline adversaries for selector-neutral empty-literal owner geometry."""

from __future__ import annotations

import hashlib
import importlib.util
import json
from pathlib import Path
import sys
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
FIXTURES = ROOT / "spec/frontend/fixtures/parser_source_span_full_file"
SOURCE_PATH = FIXTURES / "empty_typed_hash_inventory_owner.cr"
WIRE_PATH = FIXTURES / "empty_typed_hash_inventory_owner_wire.json"
SOURCE_SHA256 = "ca5b2dd791a7002d5beda0efe02916f4f40853fdd1ba69e2fd90929197bc2d9b"
WIRE_SHA256 = "dfadeaaf3284c00722f90236558cb3da7ff990dc0c4f35b2887539ce3f2ad99d"


def _load(path: Path, name: str) -> Any:
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise AssertionError(f"cannot load {path.name}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


def _expect_geometry_refusal(call: Any, error_type: type[Exception], label: str) -> None:
    try:
        call()
    except error_type:
        return
    raise AssertionError(f"{label} was not refused as {error_type.__name__}")


def main() -> None:
    source = SOURCE_PATH.read_bytes()
    wire_bytes = WIRE_PATH.read_bytes()
    assert hashlib.sha256(source).hexdigest() == SOURCE_SHA256, "owner source fixture drifted"
    assert hashlib.sha256(wire_bytes).hexdigest() == WIRE_SHA256, "owner wire fixture drifted"
    wire = json.loads(wire_bytes)
    cases = wire.get("cases")
    assert isinstance(cases, list) and len(cases) == 1, "expected one complete inventory wire case"
    root = cases[0]["tree"]["root"]

    visibility = _load(
        ROOT / "tools/candidate/visibility_multiline_signature_projection.py",
        "_array_owner_geometry_checker_visibility",
    )
    neutral = _load(
        ROOT / "tools/candidate/empty_typed_literal_owner_geometry.py",
        "_array_owner_geometry_checker_neutral",
    )
    _, _, parents, nodes = visibility._inspect_tree(source, root)
    methods = [node for node in nodes.values() if node.get("kind") == "MethodDef"]
    assert len(methods) == 1, "measured inventory wire must contain one MethodDef"
    method = methods[0]
    method_children = method.get("children")
    assert isinstance(method_children, list) and len(method_children) == 2
    method_body = method_children[1]

    accepted = neutral.authenticate_inventory_method(source, root, method, method_body, parents, nodes)
    assert accepted.method is method and accepted.method_body is method_body
    assert accepted.class_visibility == "Private" and accepted.method_visibility == "Private"

    # Preserve every span, node, ref, and edge while changing only the source
    # declaration keyword. This is structurally the same candidate tree but no
    # longer the source-authenticated private ClassDef owner.
    original_header = b"class NominalCapturedUnitInventoryCollector"
    assert source.count(original_header) == 1
    forged_source = source.replace(original_header, b"while NominalCapturedUnitInventoryCollector", 1)
    assert len(forged_source) == len(source)
    _expect_geometry_refusal(
        lambda: neutral.authenticate_inventory_method(
            forged_source, root, method, method_body, parents, nodes
        ),
        neutral.LiteralOwnerGeometryError,
        "same-tree source-invalid ClassDef header",
    )

    # Expected source refusals are normalized, but a setup/programming error
    # from the underlying helper must not be converted into a geometry denial.
    geometry = neutral._visibility_helpers()
    original = geometry._validate_declaration
    try:
        def fail_setup(*_args: Any, **_kwargs: Any) -> Any:
            raise AttributeError("synthetic setup defect")

        geometry._validate_declaration = fail_setup
        try:
            neutral.authenticate_inventory_method(source, root, method, method_body, parents, nodes)
        except AttributeError as error:
            assert str(error) == "synthetic setup defect"
        else:
            raise AssertionError("setup defect was swallowed as an owner-geometry refusal")
    finally:
        geometry._validate_declaration = original

    print("PASS inventory owner accepted; same-tree forged source header refused; setup error preserved")


if __name__ == "__main__":
    main()
