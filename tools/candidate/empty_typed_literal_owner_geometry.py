"""Selector-neutral source/tree facts for the measured inventory owner route.

This module discovers only the direct ModuleDef -> private ClassDef wrapper ->
NominalBody -> visibility-wrapped receiver-free MethodDef corridor.  It does
not know about a projector, comparison profile, selector tuple, or permission
plan.  Callers must bind these facts to their own exact capability.
"""

from __future__ import annotations

from dataclasses import dataclass
import importlib.util
from pathlib import Path
import sys
from typing import Any


class LiteralOwnerGeometryError(ValueError):
    """The requested node is outside the measured source-owned owner route."""


@dataclass(frozen=True, slots=True)
class InventoryMethodGeometry:
    root: dict[str, Any]
    module_body: dict[str, Any]
    class_wrapper: dict[str, Any]
    declaration: dict[str, Any]
    class_body: dict[str, Any]
    method_wrapper: dict[str, Any]
    method: dict[str, Any]
    method_body: dict[str, Any]
    class_visibility: str
    method_visibility: str


def _visibility_helpers() -> Any:
    module_name = "_adamas_empty_literal_visibility_geometry"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    path = Path(__file__).with_name("visibility_multiline_signature_projection.py")
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise LiteralOwnerGeometryError("cannot load the reviewed source-span geometry helpers")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(module_name, None)
        raise
    return module


def _kind(node: Any) -> str | None:
    return node.get("kind") if isinstance(node, dict) else None


def _children(geometry: Any, node: dict[str, Any]) -> list[dict[str, Any]]:
    return geometry._children(node)


def _validated_geometry_call(geometry: Any, operation: Any, *args: Any) -> Any:
    """Normalize only the visibility helper's expected source refusals.

    The helper is loaded under this module's private import name, so resolve
    its exception class from that exact module. Import/setup failures and
    programming errors remain visible to callers.
    """
    try:
        return operation(*args)
    except geometry.VisibilityMultilineSignatureProjectionError as error:
        raise LiteralOwnerGeometryError(str(error)) from error


def _exact_edge(
    parent: dict[str, Any],
    index: int,
    child: dict[str, Any],
    parents: dict[int, tuple[dict[str, Any], int]],
) -> bool:
    """Check both tree indexes by object identity, never mapping equality."""
    if type(index) is not int:
        return False
    children = parent.get("children")
    if not isinstance(children, list) or not 0 <= index < len(children):
        return False
    reverse = parents.get(id(child))
    return (
        children[index] is child and reverse is not None and reverse[0] is parent and
        type(reverse[1]) is int and reverse[1] == index
    )


def _validate_private_class_wrapper(
    source: bytes,
    wrapper: dict[str, Any],
    declaration: dict[str, Any],
    geometry: Any,
) -> None:
    if (
        set(wrapper) != geometry._VISIBILITY_FIELDS or
        _kind(wrapper) != "VisibilityModifier" or
        wrapper.get("visibility") != "Private" or
        len(_children(geometry, wrapper)) != 1 or _children(geometry, wrapper)[0] is not declaration
    ):
        raise LiteralOwnerGeometryError("inventory owner requires the exact private ClassDef wrapper")
    if any(wrapper.get(flag) is not False for flag in ("path_is_absolute", "is_struct", "is_abstract")):
        raise LiteralOwnerGeometryError("private ClassDef wrapper carries unrelated flags")
    wrapper_start, wrapper_end = geometry._span(source, wrapper)
    declaration_start, declaration_end = geometry._span(source, declaration)
    keyword_end = geometry._keyword(source, wrapper_start, b"private", "private ClassDef visibility")
    geometry._horizontal_gap(source, keyword_end, declaration_start, "private-to-class gap", nonempty=True)
    if wrapper_end != declaration_end or declaration_start < keyword_end:
        raise LiteralOwnerGeometryError("private ClassDef wrapper must contain its exact declaration")


def authenticate_inventory_method(
    source: bytes,
    root: dict[str, Any],
    method: dict[str, Any],
    method_body: dict[str, Any],
    parents: dict[int, tuple[dict[str, Any], int]],
    nodes: dict[int, dict[str, Any]],
) -> InventoryMethodGeometry:
    """Revalidate the measured inventory owner path and return identity facts.

    ``parents`` and ``nodes`` must come from the caller's complete-tree
    inspection.  This function repeats source and edge validation each time it
    is called; returned facts are descriptive and grant no projection rights.
    """
    if type(source) is not bytes or _kind(root) != "ModuleDef":
        raise LiteralOwnerGeometryError("inventory owner route requires immutable source and a ModuleDef root")
    geometry = _visibility_helpers()
    if nodes.get(id(root)) is not root or nodes.get(id(method)) is not method or nodes.get(id(method_body)) is not method_body:
        raise LiteralOwnerGeometryError("inventory owner nodes are not members of the inspected complete root")

    _, module_body = _validated_geometry_call(
        geometry, geometry._validate_declaration, source, root
    )
    if nodes.get(id(module_body)) is not module_body or not _exact_edge(root, 1, module_body, parents):
        raise LiteralOwnerGeometryError("ModuleDef lost its exact NominalBody edge")

    method_children = _children(geometry, method)
    if (
        nodes.get(id(method)) is not method or nodes.get(id(method_body)) is not method_body or
        _kind(method) != "MethodDef" or len(method_children) != 2 or method_children[1] is not method_body
    ):
        raise LiteralOwnerGeometryError("inventory owner requires a receiver-free MethodDef with its exact body")
    if not _exact_edge(method, 1, method_body, parents):
        raise LiteralOwnerGeometryError("MethodBody lost its exact MethodDef edge")

    method_parent = parents.get(id(method))
    if method_parent is None or type(method_parent[1]) is not int or method_parent[1] != 0 or _kind(method_parent[0]) != "VisibilityModifier":
        raise LiteralOwnerGeometryError("inventory MethodDef requires its direct visibility wrapper")
    method_wrapper = method_parent[0]
    method_wrapper_children = _children(geometry, method_wrapper)
    if nodes.get(id(method_wrapper)) is not method_wrapper or len(method_wrapper_children) != 1 or method_wrapper_children[0] is not method:
        raise LiteralOwnerGeometryError("inventory MethodDef wrapper must own exactly its MethodDef")
    if not _exact_edge(method_wrapper, 0, method, parents):
        raise LiteralOwnerGeometryError("inventory MethodDef wrapper lost its exact child edge")
    method_visibility, _ = _validated_geometry_call(
        geometry, geometry._validate_receiver_free_method, source, method_wrapper, method
    )

    method_wrapper_parent = parents.get(id(method_wrapper))
    if method_wrapper_parent is None or type(method_wrapper_parent[1]) is not int or _kind(method_wrapper_parent[0]) != "NominalBody":
        raise LiteralOwnerGeometryError("inventory MethodDef wrapper must be a direct nominal member")
    class_body = method_wrapper_parent[0]
    if nodes.get(id(class_body)) is not class_body or not _exact_edge(class_body, method_wrapper_parent[1], method_wrapper, parents):
        raise LiteralOwnerGeometryError("inventory MethodDef wrapper lost its exact NominalBody edge")
    declaration_parent = parents.get(id(class_body))
    if declaration_parent is None or type(declaration_parent[1]) is not int or declaration_parent[1] != 1 or _kind(declaration_parent[0]) != "ClassDef":
        raise LiteralOwnerGeometryError("inventory method must belong to a ClassDef NominalBody")
    declaration = declaration_parent[0]
    if nodes.get(id(declaration)) is not declaration or not _exact_edge(declaration, 1, class_body, parents):
        raise LiteralOwnerGeometryError("inventory ClassDef lost its exact NominalBody edge")
    _, checked_class_body = _validated_geometry_call(
        geometry, geometry._validate_declaration, source, declaration
    )
    if checked_class_body is not class_body:
        raise LiteralOwnerGeometryError("ClassDef no longer owns the exact method NominalBody")

    class_parent = parents.get(id(declaration))
    if class_parent is None or type(class_parent[1]) is not int or class_parent[1] != 0 or _kind(class_parent[0]) != "VisibilityModifier":
        raise LiteralOwnerGeometryError("inventory ClassDef requires its direct private wrapper")
    class_wrapper = class_parent[0]
    if nodes.get(id(class_wrapper)) is not class_wrapper or not _exact_edge(class_wrapper, 0, declaration, parents):
        raise LiteralOwnerGeometryError("inventory ClassDef wrapper lost its exact child edge")
    _validated_geometry_call(
        geometry, _validate_private_class_wrapper, source, class_wrapper, declaration, geometry
    )
    class_wrapper_parent = parents.get(id(class_wrapper))
    if class_wrapper_parent is None or class_wrapper_parent[0] is not module_body:
        raise LiteralOwnerGeometryError("private ClassDef wrapper must be a direct ModuleDef member")
    if not _exact_edge(module_body, class_wrapper_parent[1], class_wrapper, parents):
        raise LiteralOwnerGeometryError("private ClassDef wrapper lost its exact ModuleDef member edge")

    return InventoryMethodGeometry(
        root=root,
        module_body=module_body,
        class_wrapper=class_wrapper,
        declaration=declaration,
        class_body=class_body,
        method_wrapper=method_wrapper,
        method=method,
        method_body=method_body,
        class_visibility="Private",
        method_visibility=method_visibility,
    )
