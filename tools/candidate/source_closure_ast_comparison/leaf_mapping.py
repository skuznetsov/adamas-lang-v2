"""Source and constructor rules for primitive and assignment AST nodes."""

from __future__ import annotations

import re
from typing import Any


_IDENTIFIER = re.compile(rb"[A-Za-z_][A-Za-z0-9_]*\Z")
_LOCAL_IDENTIFIER = re.compile(rb"[a-z_][A-Za-z0-9_]*\Z")


def _fail(api: Any, ref: Any, code: str, field: str, reason: str) -> None:
    api.unsupported(ref, code, field, reason)


def _no_children(api: Any, ref: Any) -> None:
    if api.children(ref):
        _fail(api, ref, "MalformedLeafChildren", "children", "leaf constructor cannot own syntax children")


def _map_identifier(api: Any, ref: Any) -> Any:
    node = api.node(ref)
    api.neutral(ref, except_fields=("name",))
    _no_children(api, ref)
    name = node["name"]
    if type(name) is not str or not name:
        _fail(api, ref, "MalformedIdentifier", "name", "identifier must be a nonempty string")
    spelling = api.ascii_bytes(name, ref, "name")
    if not _LOCAL_IDENTIFIER.fullmatch(spelling):
        _fail(api, ref, "UnsupportedIdentifier", "name", "only simple ASCII local-variable identifiers are admitted")
    start, end = api.span(ref)
    if end - start != len(spelling) or api.source[start:end] != spelling:
        _fail(api, ref, "IdentifierSourceMismatch", "span", "identifier span must own its exact source token")
    return api.object(ref, "Var", {
        **api.base_values(ref, name_size=len(spelling)),
        "name": name,
    })


def _map_instance_variable(api: Any, ref: Any) -> Any:
    node = api.node(ref)
    api.neutral(ref, except_fields=("name",))
    _no_children(api, ref)
    name = node["name"]
    if type(name) is not str or not name.startswith("@"):
        _fail(api, ref, "MalformedInstanceVariable", "name", "instance-variable spelling must include its leading `@`")
    spelling = api.ascii_bytes(name, ref, "name")
    if not _IDENTIFIER.fullmatch(spelling[1:]):
        _fail(api, ref, "UnsupportedInstanceVariable", "name", "only simple ASCII instance-variable names are admitted")
    start, end = api.span(ref)
    if api.source[start:end] != spelling:
        _fail(api, ref, "InstanceVariableSourceMismatch", "span", "instance-variable span must own its exact source token")
    return api.object(ref, "InstanceVar", {
        **api.base_values(ref, name_size=len(spelling)),
        "name": name,
    })


def _map_string(api: Any, ref: Any) -> Any:
    node = api.node(ref)
    api.neutral(ref, except_fields=("value",))
    _no_children(api, ref)
    value = node["value"]
    if type(value) is not str:
        _fail(api, ref, "MalformedStringLiteral", "value", "string-literal value must be a string")
    content = api.ascii_bytes(value, ref, "value")
    if b"\\" in content or b"\n" in content or b"\r" in content or b"#{" in content:
        _fail(api, ref, "UnsupportedStringLiteral", "value", "escaped, multiline, or interpolated string literals are not admitted")
    start, end = api.span(ref)
    if end - start < 2 or api.source[start:end] != b'"' + content + b'"':
        _fail(api, ref, "StringLiteralSourceMismatch", "span", "string span must own one plain double-quoted source literal")
    return api.object(ref, "StringLiteral", {
        **api.base_values(ref),
        "value": value,
    })


def _map_bool(api: Any, ref: Any) -> Any:
    node = api.node(ref)
    api.neutral(ref, except_fields=("value",))
    _no_children(api, ref)
    spelling = node["value"]
    if type(spelling) is not str or spelling not in {"true", "false"}:
        _fail(api, ref, "UnsupportedBoolLiteral", "value", "only exact `true` and `false` spellings are admitted")
    start, end = api.span(ref)
    encoded = spelling.encode("ascii")
    if end - start != len(encoded) or api.source[start:end] != encoded:
        _fail(api, ref, "BoolLiteralSourceMismatch", "span", "boolean span must own its exact source spelling")
    return api.object(ref, "BoolLiteral", {
        **api.base_values(ref),
        "value": spelling == "true",
    })


def _map_require(api: Any, ref: Any) -> Any:
    node = api.node(ref)
    api.neutral(ref, except_fields=("value",))
    _no_children(api, ref)
    value = node["value"]
    if type(value) is not str:
        _fail(api, ref, "MalformedRequire", "value", "require path must be a string")
    content = api.ascii_bytes(value, ref, "value")
    if b"\\" in content or b"\n" in content or b"\r" in content or b"#{" in content:
        _fail(api, ref, "UnsupportedRequire", "value", "only a plain quoted require path is admitted")
    start, end = api.span(ref)
    expected = b'require "' + content + b'"'
    if api.source[start:end] != expected:
        _fail(api, ref, "RequireSourceMismatch", "span", "require span must own exact `require \"path\"` source")
    return api.object(ref, "Require", {
        **api.base_values(ref, end_location=api.location(end - 1) if end > start else None),
        # parse_atomic fills an otherwise-missing start from the `require`
        # keyword after parse_require returns its constructor node.
        "string": value,
    })


def _require_nominal_assignment_owner(api: Any, ref: Any) -> None:
    """Require a constant assignment in its direct class/module nominal body."""
    reason = "Path-target assignment must be a direct member of the final NominalBody child of a ClassDef or ModuleDef"
    body_ref = api.parent(ref)
    if body_ref is None or api.node(body_ref)["kind"] != "NominalBody":
        _fail(api, ref, "UnsupportedAssignmentOwner", "children", reason)
    owner_ref = api.parent(body_ref)
    if owner_ref is None or api.node(owner_ref)["kind"] not in {"ClassDef", "ModuleDef"}:
        _fail(api, ref, "UnsupportedAssignmentOwner", "children", reason)
    if api.last_child(owner_ref) != body_ref:
        _fail(api, ref, "UnsupportedAssignmentOwner", "children", reason)


def _require_simple_constant_path_target(api: Any, ref: Any, target_ref: Any) -> None:
    target = api.node(target_ref)
    path_children = api.children(target_ref)
    if (
        type(target["path_is_absolute"]) is not bool
        or target["path_is_absolute"] is not False
        or len(path_children) != 1
        or api.node(path_children[0])["kind"] != "PathSegment"
    ):
        _fail(
            api,
            ref,
            "UnsupportedAssignmentTarget",
            "children",
            "only a local non-absolute one-segment constant Path is admitted as an assignment target",
        )
    _require_nominal_assignment_owner(api, ref)


def _map_assign(api: Any, ref: Any) -> Any:
    node = api.node(ref)
    api.neutral(ref)
    children = api.children(ref)
    if len(children) != 2:
        _fail(api, ref, "MalformedAssignment", "children", "assignment must own exactly one target and one value")
    target_ref, value_ref = children
    start, end = api.span(ref)
    target_start, target_end = api.span(target_ref)
    value_start, value_end = api.span(value_ref)
    if (
        target_start != start
        or value_end != end
        or target_end > value_start
        or api.source[target_end:value_start] != b" = "
    ):
        _fail(api, ref, "UnsupportedAssignmentSyntax", "span", "only exact `target = value` assignment corridors are admitted")
    target_kind = api.node(target_ref)["kind"]
    if target_kind in {"Var", "InstanceVariable"}:
        pass
    elif target_kind == "Path":
        _require_simple_constant_path_target(api, ref, target_ref)
    else:
        _fail(api, ref, "UnsupportedAssignmentTarget", "children", "only local-variable, instance-variable, or admitted simple constant Path targets are supported")
    mapped_value = api.map_node(value_ref)
    mapped_target = api.map_node(target_ref)
    return api.object(ref, "Assign", {
        **api.base_values(
            ref,
            location_start=start,
            end_location=mapped_value.values.get("end_location"),
        ),
        "doc": None,
        "target": mapped_target,
        "value": mapped_value,
    })


def map_node(ctx: Any, ref: Any, api: Any) -> Any:
    del ctx
    kind = api.node(ref)["kind"]
    if kind == "Var":
        return _map_identifier(api, ref)
    if kind == "InstanceVariable":
        return _map_instance_variable(api, ref)
    if kind == "BoolLiteral":
        return _map_bool(api, ref)
    if kind == "StringLiteral":
        return _map_string(api, ref)
    if kind == "Require":
        return _map_require(api, ref)
    if kind == "Assign":
        return _map_assign(api, ref)
    _fail(api, ref, "ConstructorMappingNotImplemented", "kind", f"no leaf mapping is admitted for {kind!r}")
