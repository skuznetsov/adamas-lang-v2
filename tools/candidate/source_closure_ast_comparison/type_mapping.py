"""Source-owned rules for Self, simple type declarations, and module TypeAliases."""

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


def _type_alias_owner(api: Any, ref: Any) -> tuple[Any, Any]:
    """Require an Alias directly in the final body of its ModuleDef owner."""
    body_ref = api.parent(ref)
    if body_ref is None or api.node(body_ref).get("kind") != "NominalBody":
        _fail(
            api,
            ref,
            "UnsupportedTypeAliasOwner",
            "children",
            "TypeAlias must be a direct NominalBody member",
        )

    module_ref = api.parent(body_ref)
    if (
        module_ref is None
        or api.node(module_ref).get("kind") != "ModuleDef"
        or api.last_child(module_ref) != body_ref
    ):
        _fail(
            api,
            ref,
            "UnsupportedTypeAliasOwner",
            "children",
            "TypeAlias NominalBody must be the final direct ModuleDef child",
        )
    return body_ref, module_ref


def _map_type_alias(api: Any, ref: Any) -> Any:
    # Check ownership before inspecting or mapping children so a lookalike
    # Alias-shaped node cannot acquire ModuleDef authority from its shape.
    _type_alias_owner(api, ref)
    api.neutral(ref)
    children = api.children(ref)
    if len(children) != 2:
        _fail(
            api,
            ref,
            "UnsupportedTypeAlias",
            "children",
            "TypeAlias must own ordered [name Path, value Path|UnionType] children",
        )
    name_ref, value_ref = children
    if (
        api.node(name_ref).get("kind") != "Path"
        or api.node(value_ref).get("kind") not in {"Path", "UnionType"}
    ):
        _fail(
            api,
            ref,
            "UnsupportedTypeAlias",
            "children",
            "TypeAlias admits a Path name and Path or flat Path-union RHS",
        )

    name_node = api.node(name_ref)
    name_segments = api.children(name_ref)
    if (
        name_node.get("path_is_absolute") is not False
        or len(name_segments) != 1
        or api.node(name_segments[0]).get("kind") != "PathSegment"
    ):
        _fail(
            api,
            ref,
            "UnsupportedTypeAliasName",
            "children",
            "selected TypeAlias mapping requires one unqualified PathSegment name",
        )

    start, end = api.span(ref)
    name_start, name_end = api.span(name_ref)
    value_start, value_end = api.span(value_ref)
    if (
        start + len(b"alias") >= name_start
        or api.source[start:start + len(b"alias")] != b"alias"
        or api.source[start + len(b"alias"):name_start] != b" "
        or name_end > value_start
        or api.source[name_end:value_start] != b" = "
        or end != value_end
    ):
        _fail(
            api,
            ref,
            "UnsupportedTypeAliasCorridor",
            "span",
            "TypeAlias must own the exact admitted source corridor `alias Name = RHS`",
        )

    name = api.map_node(name_ref)
    value = api.map_node(value_ref)
    return api.object(ref, "Alias", {
        **api.base_values(ref),
        "name": name,
        "value": value,
    })


def _map_alias_union(api: Any, ref: Any) -> Any:
    alias_ref = api.parent(ref)
    if alias_ref is None or api.node(alias_ref).get("kind") != "TypeAlias":
        _fail(
            api,
            ref,
            "UnsupportedTypeAliasUnionOwner",
            "children",
            "UnionType is admitted only as a direct TypeAlias RHS",
        )
    alias_children = api.children(alias_ref)
    if len(alias_children) != 2 or alias_children[1] != ref:
        _fail(
            api,
            ref,
            "UnsupportedTypeAliasUnionOwner",
            "children",
            "UnionType must be the ordered value child of its TypeAlias",
        )

    # Recheck the complete owner chain at this seam as well; callers cannot
    # grant UnionType authority by invoking this family mapper directly.
    _type_alias_owner(api, alias_ref)
    api.neutral(ref)
    arms = api.children(ref)
    if len(arms) != 2 or any(api.node(arm).get("kind") != "Path" for arm in arms):
        _fail(
            api,
            ref,
            "UnsupportedTypeAliasUnion",
            "children",
            "the selected Alias mapper admits exactly two ordered Path arms",
        )

    start, end = api.span(ref)
    left_start, left_end = api.span(arms[0])
    right_start, right_end = api.span(arms[1])
    if (
        (start, end) != (left_start, right_end)
        or left_end > right_start
        or api.source[left_end:right_start] != b" | "
    ):
        _fail(
            api,
            ref,
            "UnsupportedTypeAliasUnionCorridor",
            "span",
            "selected Alias union must own two ordered Paths separated by one source ` | `",
        )

    mapped_arms = [api.map_node(arm) for arm in arms]
    return api.object(ref, "Union", {
        **api.base_values(ref),
        "types": api.sequence("Array(ASTNode)", mapped_arms),
        "parens": False,
    })


def map_node(ctx: Any, ref: Any, api: Any) -> Any:
    del ctx
    kind = api.node(ref)["kind"]
    if kind == "SelfType":
        return _map_self_type(api, ref)
    if kind == "TypeDeclaration":
        return _map_type_declaration(api, ref)
    if kind == "TypeAlias":
        return _map_type_alias(api, ref)
    if kind == "UnionType":
        return _map_alias_union(api, ref)
    _fail(api, ref, "ConstructorMappingNotImplemented", "kind", f"no type-family mapping is admitted for {kind!r}")
