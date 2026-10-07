#!/usr/bin/env python3
"""Offline falsifiers for the source-authenticated empty-hash projector."""

from __future__ import annotations

import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import sys
from types import SimpleNamespace
from typing import Any


MODULE_PATH = Path(__file__).with_name("empty_typed_hash_projection.py")
SPEC = importlib.util.spec_from_file_location("empty_typed_hash_projection", MODULE_PATH)
if SPEC is None or SPEC.loader is None:
    raise RuntimeError("cannot load empty_typed_hash_projection.py")
MODULE = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = MODULE
SPEC.loader.exec_module(MODULE)

ROOT = Path(__file__).resolve().parents[2]
FIXTURE_ROOT = ROOT / "spec/frontend/fixtures/parser_source_span_full_file"
OWNER_CAPTURES = {
    "snapshot": {
        "wire": "empty_typed_hash_snapshot_owner_wire.json",
        "wire_sha256": "f5d91ea63e9c767538ddc2d4635a9f8303ab23ce28f7bfbe761eff36d66afdeb",
        "source_sha256": "a31b0b7787aae267a994f5a970dbce6269c0b0337e831fe59ee3d154044abde9",
    },
    "inventory": {
        "wire": "empty_typed_hash_inventory_owner_wire.json",
        "wire_sha256": "dfadeaaf3284c00722f90236558cb3da7ff990dc0c4f35b2887539ce3f2ad99d",
        "source_sha256": "ca5b2dd791a7002d5beda0efe02916f4f40853fdd1ba69e2fd90929197bc2d9b",
    },
}


def _node(kind: str, start: int, end: int, *, children: list[dict[str, Any]] | None = None,
          name: str | None = None, ref: int = 1) -> dict[str, Any]:
    node: dict[str, Any] = {
        "ref": ref,
        "kind": kind,
        "span": [start, end],
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": [] if children is None else children,
    }
    if name is not None:
        node["name"] = name
    return node


def _path(source: bytes, name: str, start: int, end: int, *, ref: int) -> dict[str, Any]:
    segment = _node("PathSegment", start, end, name=name, ref=ref + 1)
    return _node("Path", start, end, children=[segment], ref=ref)


def _raw_hash(
    source: bytes,
    *,
    start: int | None = None,
    key_name: str = "Key",
    value_name: str = "Value",
    key_start: int | None = None,
    key_end: int | None = None,
    value_start: int | None = None,
    value_end: int | None = None,
) -> dict[str, Any]:
    if start is None:
        start = source.find(b"{")
    if start < 0:
        raise AssertionError("hash source has no opening brace")
    close = source.find(b"}", start + 1)
    of = source.find(b"of", close + 1)
    if key_start is None:
        key_start = source.find(key_name.encode("utf-8"), of + 2)
    if key_end is None:
        key_end = key_start + len(key_name.encode("utf-8"))
    arrow = source.find(b"=>", key_end)
    if value_start is None:
        value_start = source.find(value_name.encode("utf-8"), arrow + 2)
    if value_end is None:
        value_end = value_start + len(value_name.encode("utf-8"))
    if min(close, of, key_start, arrow, value_start) < 0:
        raise AssertionError("cannot construct raw hash spans from source")
    key = _path(source, key_name, key_start, key_end, ref=3)
    value = _path(source, value_name, value_start, value_end, ref=5)
    return _node("HashLiteral", start, value_end, children=[key, value], ref=2)


def _expect_reject(label: str, source: bytes, raw: dict[str, Any]) -> None:
    try:
        MODULE.validate_hash_literal(source, raw)
    except MODULE.EmptyTypedHashProjectionError:
        return
    raise AssertionError(f"{label}: invalid hash projection was accepted")


def _expect_accept(label: str, source: bytes, raw: dict[str, Any]) -> None:
    try:
        MODULE.validate_hash_literal(source, raw)
    except Exception as error:
        raise AssertionError(f"{label}: measured hash projection was rejected: {error}") from error


def _schema_checks() -> int:
    base = {
        "profile": MODULE.PROFILE,
        "empty_typed_hash_schema": MODULE.SCHEMA,
        "def_field_schema": MODULE.DEF_SCHEMA,
        "ast_field_schema": MODULE.AST_SCHEMA,
    }
    inventory = {
        "visibility_multiline_signature_schema": MODULE.VISIBILITY_SCHEMA,
        "method_ivar_generic_parameter_schema": MODULE.IVAR_GENERIC_SCHEMA,
        "union_type_schema": MODULE.UNION_SCHEMA,
        "method_ivar_assignment_schema": MODULE.IVAR_ASSIGNMENT_SCHEMA,
    }
    MODULE.validate_profile_tuple(**base)
    MODULE.validate_profile_tuple(**base, selectors=inventory)

    rejected = 0
    for label, kwargs in (
        ("partial-selector", {"selectors": {"union_type_schema": MODULE.UNION_SCHEMA}}),
        ("unknown-selector", {"selectors": {"unreviewed_schema": "future-v1"}}),
        ("wrong-profile", {**base, "profile": "generic-types-v2"}),
        ("wrong-def-schema", {**base, "def_field_schema": "method-owner-v1"}),
        ("wrong-ast-schema", {**base, "ast_field_schema": "call-block-params-v1"}),
    ):
        try:
            if "selectors" in kwargs:
                MODULE.validate_profile_tuple(**base, **kwargs)
            else:
                MODULE.validate_profile_tuple(**kwargs)
        except MODULE.EmptyTypedHashProjectionError:
            rejected += 1
        else:
            raise AssertionError(f"{label}: incomplete or unknown tuple was accepted")
    return 2 + rejected


def _owner_projector(route: str, source: bytes, root: dict[str, Any]) -> Any:
    projector = SimpleNamespace(
        profile=MODULE.PROFILE,
        empty_typed_hash_schema=MODULE.SCHEMA,
        def_field_schema=MODULE.DEF_SCHEMA,
        ast_field_schema=MODULE.AST_SCHEMA,
        visibility_multiline_signature_schema=None,
        method_ivar_generic_parameter_schema=None,
        union_type_schema=None,
        method_ivar_assignment_schema=None,
        index_read_schema=None,
        source=source,
        _active_projection_root=root,
    )
    if route == "inventory":
        projector.visibility_multiline_signature_schema = MODULE.VISIBILITY_SCHEMA
        projector.method_ivar_generic_parameter_schema = MODULE.IVAR_GENERIC_SCHEMA
        projector.union_type_schema = MODULE.UNION_SCHEMA
        projector.method_ivar_assignment_schema = MODULE.IVAR_ASSIGNMENT_SCHEMA
    return projector


def _load_owner_capture(route: str) -> tuple[bytes, dict[str, Any]]:
    capture = OWNER_CAPTURES[route]
    wire_path = FIXTURE_ROOT / capture["wire"]
    wire_bytes = wire_path.read_bytes()
    if hashlib.sha256(wire_bytes).hexdigest() != capture["wire_sha256"]:
        raise AssertionError(f"{route}: immutable candidate wire digest changed")
    wire = json.loads(wire_bytes)
    cases = wire.get("cases")
    if not isinstance(cases, list) or len(cases) != 1 or cases[0].get("status") != "Complete":
        raise AssertionError(f"{route}: expected the authenticated single Complete candidate case")
    tree = cases[0].get("tree")
    if not isinstance(tree, dict) or tree.get("source_sha256") != capture["source_sha256"]:
        raise AssertionError(f"{route}: candidate tree is not bound to the frozen fixture bytes")
    source_path = FIXTURE_ROOT / f"empty_typed_hash_{route}_owner.cr"
    source = source_path.read_bytes()
    if hashlib.sha256(source).hexdigest() != capture["source_sha256"]:
        raise AssertionError(f"{route}: frozen fixture source digest changed")
    return source, tree["root"]


def _owner_plan_checks() -> int:
    checks = 0
    plans: dict[str, tuple[Any, Any, dict[str, Any], bytes]] = {}
    for route in ("snapshot", "inventory"):
        source, root = _load_owner_capture(route)
        projector = _owner_projector(route, source, root)
        plan = MODULE.build_empty_typed_hash_projection_plan(projector, root)
        plan.validate_complete(plan.candidate_refs)
        owner = plan.owner
        if not plan.authenticates_assignment(projector, owner.assignment):
            raise AssertionError(f"{route}: actual captured assignment was not authenticated")
        if not plan.authenticates_hash_value(projector, owner.assignment, owner.value):
            raise AssertionError(f"{route}: actual captured HashLiteral owner edge was not authenticated")
        expected_ivar_permission = route == "inventory"
        if plan.authorizes_instance_variable_assignment(projector, owner.assignment) is not expected_ivar_permission:
            raise AssertionError(f"{route}: instance-variable permission escaped its measured owner route")
        if plan.route != route or len(plan.candidate_refs) != int(
            json.loads((FIXTURE_ROOT / OWNER_CAPTURES[route]["wire"]).read_text())["cases"][0]["tree"]["node_count"]
        ):
            raise AssertionError(f"{route}: owner plan did not bind the complete captured root")
        plans[route] = (plan, projector, root, source)
        checks += 4

    # A plan is bound to one projector, immutable source revision, and exact
    # full-root object graph. These attacks use the actual captured trees.
    plan, projector, root, source = plans["snapshot"]
    foreign = _owner_projector("snapshot", source, root)
    try:
        plan.authenticates_hash_value(foreign, plan.owner.assignment, plan.owner.value)
    except MODULE.EmptyTypedHashProjectionError:
        checks += 1
    else:
        raise AssertionError("foreign projector reused a complete-root owner plan")

    stale_projector = _owner_projector("snapshot", source, root)
    stale_plan = MODULE.build_empty_typed_hash_projection_plan(stale_projector, root)
    stale_projector.source = source + b"\n"
    try:
        stale_plan.authenticates_hash_value(stale_projector, stale_plan.owner.assignment, stale_plan.owner.value)
    except MODULE.EmptyTypedHashProjectionError:
        checks += 1
    else:
        raise AssertionError("stale source revision retained an empty-hash owner grant")

    mutated_root = copy.deepcopy(root)
    mutated_projector = _owner_projector("snapshot", source, mutated_root)
    mutated_plan = MODULE.build_empty_typed_hash_projection_plan(mutated_projector, mutated_root)
    mutated_plan.owner.value["span"][1] -= 1
    try:
        mutated_plan.authenticates_hash_value(mutated_projector, mutated_plan.owner.assignment, mutated_plan.owner.value)
    except MODULE.EmptyTypedHashProjectionError:
        checks += 1
    else:
        raise AssertionError("truncated HashLiteral span retained an owner grant")

    mutated_root = copy.deepcopy(root)
    mutated_projector = _owner_projector("snapshot", source, mutated_root)
    mutated_plan = MODULE.build_empty_typed_hash_projection_plan(mutated_projector, mutated_root)
    mutated_plan.owner.target["name"] = "other"
    try:
        mutated_plan.authenticates_assignment(mutated_projector, mutated_plan.owner.assignment)
    except MODULE.EmptyTypedHashProjectionError:
        checks += 1
    else:
        raise AssertionError("source-stale assignment target retained an owner grant")

    mutated_root = copy.deepcopy(root)
    mutated_projector = _owner_projector("snapshot", source, mutated_root)
    mutated_plan = MODULE.build_empty_typed_hash_projection_plan(mutated_projector, mutated_root)
    mutated_plan.owner.method_body["children"].clear()
    try:
        mutated_plan.authenticates_assignment(mutated_projector, mutated_plan.owner.assignment)
    except (
        MODULE.EmptyTypedHashProjectionError,
        MODULE._load_visibility_helpers().VisibilityMultilineSignatureProjectionError,
    ):
        checks += 1
    else:
        raise AssertionError("detached assignment retained a complete-root owner grant")

    try:
        plan.validate_complete(set(plan.candidate_refs) - {plan.owner.value_ref})
    except MODULE.EmptyTypedHashProjectionError:
        checks += 1
    else:
        raise AssertionError("incomplete projected-ref accounting was accepted")

    # A plan grants permission only while the same exact profile and selector
    # tuple remain active. Mutate each tuple coordinate after plan creation and
    # make every public authorization method prove it revalidates that tuple.
    stale_fields = (
        ("profile", "generic-types-v2"),
        ("empty_typed_hash_schema", None),
        ("def_field_schema", "method-owner-v1"),
        ("ast_field_schema", "call-block-params-v1"),
        ("visibility_multiline_signature_schema", None),
        ("method_ivar_generic_parameter_schema", None),
        ("union_type_schema", None),
        ("method_ivar_assignment_schema", None),
        ("index_read_schema", "index-read-v1"),
    )
    actions = (
        lambda stale_plan, stale_projector: stale_plan.authenticates_assignment(
            stale_projector, stale_plan.owner.assignment
        ),
        lambda stale_plan, stale_projector: stale_plan.authenticates_hash_value(
            stale_projector, stale_plan.owner.assignment, stale_plan.owner.value
        ),
        lambda stale_plan, stale_projector: stale_plan.authorizes_instance_variable_assignment(
            stale_projector, stale_plan.owner.assignment
        ),
    )
    for field, bad_value in stale_fields:
        for action in actions:
            stale_source, stale_root = _load_owner_capture("inventory")
            stale_projector = _owner_projector("inventory", stale_source, stale_root)
            stale_plan = MODULE.build_empty_typed_hash_projection_plan(stale_projector, stale_root)
            setattr(stale_projector, field, bad_value)
            try:
                action(stale_plan, stale_projector)
            except MODULE.EmptyTypedHashProjectionError:
                checks += 1
            else:
                raise AssertionError(
                    f"{field} mutation retained a previously built owner-plan authorization"
                )
    return checks


def main() -> None:
    checks = _schema_checks() + _owner_plan_checks()
    positives = (
        b"{} of Key => Value",
        b"{ } of Key => Value",
        b"{}  of  Key  =>  Value",
        b"{} of Key=>Value",
        b"{}of Key => Value",
        b"{\t}\tof\tKey\t=>\tValue",
    )
    for index, source in enumerate(positives):
        _expect_accept(f"measured-horizontal-{index + 1}", source, _raw_hash(source))
        checks += 1

    unicode_source = "{} of Clé => ValeurΩ".encode("utf-8")
    _expect_accept(
        "unicode-constant-spelling",
        unicode_source,
        _raw_hash(unicode_source, key_name="Clé", value_name="ValeurΩ"),
    )
    checks += 1

    resumed_source = b'# ordinary comment { }\n"plain string { }"\n{} of Key => Value'
    _expect_accept("resume-after-comment-and-plain-string", resumed_source,
                   _raw_hash(resumed_source, start=resumed_source.rindex(b"{")))
    checks += 1

    # These are the two root-discovered REDs: an identifier-prefix child and
    # a complete-looking hash borrowed from inside macro syntax.
    suffix_source = b"{} of Key => ValueSuffix"
    _expect_reject(
        "truncated-value-token",
        suffix_source,
        _raw_hash(suffix_source, value_name="Value", value_end=suffix_source.index(b"Value") + 5),
    )
    checks += 1
    macro_source = b"{{ {} of Key => Value }}"
    _expect_reject("macro-borrow", macro_source, _raw_hash(macro_source, start=3))
    checks += 1

    borrowed_sources = (
        ("line-comment", b"# {} of Key => Value\n"),
        ("plain-string", b'"{} of Key => Value"'),
        ("interpolated-string", b'"#{x} {} of Key => Value"'),
        ("escaped-string", b'"\\n" {} of Key => Value'),
        ("percent-literal", b"%q(x) {} of Key => Value"),
        ("character-literal", b"'x' {} of Key => Value"),
        ("command-literal", b"`x` {} of Key => Value"),
        ("regex-literal", b"/x/ {} of Key => Value"),
        ("heredoc", b"x = <<TAG\nTAG\n{} of Key => Value"),
        ("location-directive", b"#<loc:input.cr:1:1>\n{} of Key => Value"),
        ("bare-cr-comment", b"# comment\r{} of Key => Value"),
    )
    for label, source in borrowed_sources:
        opening = source.rfind(b"{}")
        _expect_reject(label, source, _raw_hash(source, start=opening))
        checks += 1

    newline_source = b"{}\nof Key => Value"
    _expect_reject("newline-separated-markers", newline_source, _raw_hash(newline_source))
    checks += 1

    # Whole-token boundaries are independently discriminated, including UTF-8
    # bytes, rather than relying on the later marker checks to reject a prefix.
    if MODULE._keyword_span_matches(b"KeySuffix", 0, "Key"):
        raise AssertionError("identifier suffix did not invalidate a Path prefix")
    if MODULE._keyword_span_matches(b"XKey", 1, "Key"):
        raise AssertionError("identifier prefix did not invalidate a Path suffix")
    if MODULE._keyword_span_matches("CléSuffix".encode(), 0, "Clé"):
        raise AssertionError("Unicode identifier suffix did not invalidate a Path prefix")
    if not MODULE._keyword_span_matches("Clé".encode(), 0, "Clé"):
        raise AssertionError("valid Unicode constant token was narrowed")
    checks += 4

    malformed = _raw_hash(b"{} of Key => Value")
    wrong_span = {**malformed, "span": [malformed["span"][0], malformed["span"][1] - 1]}
    _expect_reject("hash-span-truncation", b"{} of Key => Value", wrong_span)
    swapped = {**malformed, "children": list(reversed(malformed["children"]))}
    _expect_reject("child-order", b"{} of Key => Value", swapped)
    extra = {**malformed, "children": malformed["children"] + [malformed["children"][0]]}
    _expect_reject("extra-child", b"{} of Key => Value", extra)
    checks += 3

    print(f"PASS empty-typed-hash offline checks={checks}")


if __name__ == "__main__":
    main()
