"""Source-owned rules for Self types and simple type declarations."""

from __future__ import annotations

from typing import Any


def _fail(api: Any, ref: Any, code: str, field: str, reason: str) -> None:
    api.unsupported(ref, code, field, reason)


def _map_self_type(api: Any, ref: Any) -> Any:
    node = api.node(ref)
    api.neutral(ref, except_fields=("value",))
    if api.children(ref) or node["value"] != "self":
        _fail(api, ref, "MalformedSelfType", "value", "SelfType must be the source-owned `self` type with no children")
    start, end = api.span(ref)
    if end - start != 4 or api.source[start:end] != b"self":
        _fail(api, ref, "SelfTypeSourceMismatch", "span", "SelfType span must own the exact ASCII `self` token")
    return api.object(ref, "Self", {
        **api.base_values(ref, location_start=start, end_location=None),
    })


def _map_type_declaration(api: Any, ref: Any) -> Any:
    api.neutral(ref)
    children = api.children(ref)
    if len(children) != 2:
        _fail(api, ref, "UnsupportedTypeDeclaration", "children", "only declarations without an initializer are admitted")
    variable_ref, type_ref = children
    variable_kind = api.node(variable_ref)["kind"]
    if variable_kind not in {"Var", "InstanceVariable"} or api.node(type_ref)["kind"] != "Path":
        _fail(api, ref, "UnsupportedTypeDeclaration", "children", "simple local or instance variable declarations with a Path type are admitted")

    start, end = api.span(ref)
    variable_start, variable_end = api.span(variable_ref)
    type_start, type_end = api.span(type_ref)
    if (
        start != variable_start
        or end != type_end
        or variable_end > type_start
        or api.source[variable_end:type_start] != b" : "
    ):
        _fail(api, ref, "UnsupportedTypeDeclarationCorridor", "span", "type declaration must use the exact source corridor `name : Type`")

    variable = api.map_node(variable_ref)
    declared_type = api.map_node(type_ref)
    if variable.type_name not in {"Crystal::Var", "Crystal::InstanceVar"}:
        _fail(api, ref, "UnsupportedTypeDeclarationVariable", "children", "mapped variable must have a constructor-owned name")
    name = variable.values.get("name")
    if type(name) is not str:
        _fail(api, ref, "MalformedTypeDeclarationVariable", "children", "mapped variable has no string name")
    spelling = api.ascii_bytes(name, ref, "children")

    return api.object(ref, "TypeDeclaration", {
        **api.base_values(
            ref,
            name_size=len(spelling),
            location_start=start,
            end_location=declared_type.values.get("end_location"),
        ),
        "doc": None,
        "var": variable,
        "declared_type": declared_type,
        "value": None,
    })


def map_node(ctx: Any, ref: Any, api: Any) -> Any:
    del ctx
    kind = api.node(ref)["kind"]
    if kind == "SelfType":
        return _map_self_type(api, ref)
    if kind == "TypeDeclaration":
        return _map_type_declaration(api, ref)
    _fail(api, ref, "ConstructorMappingNotImplemented", "kind", f"no type-family mapping is admitted for {kind!r}")
