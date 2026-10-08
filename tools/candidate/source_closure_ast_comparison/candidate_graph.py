"""Closed graph and candidate-role inventory for authenticated candidate ASTs.

This helper accepts only the document returned by the candidate wire validator.
It performs no artifact I/O and deliberately keeps syntax conversion out of the
graph layer.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any


SEMANTIC_FIELDS = (
    "kind",
    "span",
    "name",
    "value",
    "call_form",
    "name_span",
    "path_is_absolute",
    "is_struct",
    "is_abstract",
    "visibility",
    "end_span",
    "integer_literal",
    "header_span",
    "children",
    "block_parameters",
)

ARTIFACT_FIELDS = (
    "schema",
    "candidate",
    "capture",
    "member",
    "source_unit",
    "parse",
    "projection",
    "tree",
)


class CandidateGraphError(ValueError):
    """The authenticated candidate document cannot form the promised graph."""

    def __init__(self, code: str, path: str, reason: str) -> None:
        super().__init__(reason)
        self.code = code
        self.path = path
        self.reason = reason


@dataclass(frozen=True, order=True)
class NodeRef:
    arena_ref: str
    slot: int


@dataclass(frozen=True)
class CandidateRole:
    """One explicit candidate wire path and its semantic owner, if any."""

    candidate_ref: NodeRef | None
    role: str


@dataclass(frozen=True)
class CandidateGraph:
    document: dict[str, Any]
    root: NodeRef
    nodes: dict[NodeRef, dict[str, Any]]
    by_slot: tuple[NodeRef, ...]
    parent_of: dict[NodeRef, NodeRef | None]
    preorder: tuple[NodeRef, ...]
    transport_roles: tuple[CandidateRole, ...]
    source_roles: tuple[CandidateRole, ...]

    def first_node_preorder(self) -> tuple[NodeRef, dict[str, Any]]:
        ref = self.preorder[0]
        return ref, self.nodes[ref]

    def all_unconsumed_roles(self) -> tuple[CandidateRole, ...]:
        """Return all semantic candidate roles in their stable wire order."""
        return self.source_roles


def _ref(value: Any, where: str) -> NodeRef:
    if type(value) is not dict or set(value) != {"arena_ref", "slot"}:
        raise CandidateGraphError("MalformedCandidateGraph", where, "reference must contain arena_ref and slot")
    arena_ref = value["arena_ref"]
    slot = value["slot"]
    if type(arena_ref) is not str or not arena_ref or type(slot) is not int or slot < 0:
        raise CandidateGraphError("MalformedCandidateGraph", where, "reference has an invalid arena label or slot")
    return NodeRef(arena_ref, slot)


def _node_table(document: dict[str, Any]) -> tuple[dict[str, Any], dict[NodeRef, dict[str, Any]], tuple[NodeRef, ...]]:
    tree = document.get("tree")
    if type(tree) is not dict or type(tree.get("nodes")) is not list:
        raise CandidateGraphError("MalformedCandidateGraph", "tree.nodes", "tree node table is absent")
    by_slot: list[NodeRef] = []
    nodes: dict[NodeRef, dict[str, Any]] = {}
    for ordinal, raw_node in enumerate(tree["nodes"]):
        if type(raw_node) is not dict or set(raw_node) != {"ref", *SEMANTIC_FIELDS}:
            raise CandidateGraphError(
                "MalformedCandidateGraph", f"tree.nodes[{ordinal}]", "node does not contain the closed identity and semantic fields"
            )
        ref = _ref(raw_node["ref"], f"tree.nodes[{ordinal}].ref")
        if ref in nodes:
            raise CandidateGraphError("DuplicateCandidateIdentity", f"tree.nodes[a0:{ref.slot}].ref", "node identity is repeated")
        if ref.slot != ordinal:
            raise CandidateGraphError(
                "CandidateIdentityOrderMismatch", f"tree.nodes[{ordinal}].ref.slot", "node slots are not contiguous array ordinals"
            )
        nodes[ref] = raw_node
        by_slot.append(ref)
    return tree, nodes, tuple(by_slot)


def _enumerate_roles(document: dict[str, Any], by_slot: tuple[NodeRef, ...], nodes: dict[NodeRef, dict[str, Any]]) -> tuple[tuple[CandidateRole, ...], tuple[CandidateRole, ...]]:
    transport: list[CandidateRole] = []
    semantic: list[CandidateRole] = []
    for key in ARTIFACT_FIELDS:
        transport.append(CandidateRole(None, f"artifact.{key}"))
    tree = document["tree"]
    transport.append(CandidateRole(None, "tree"))
    for field in ("revision_ref", "arena_ref", "allocated_node_count"):
        transport.append(CandidateRole(None, f"tree.{field}"))
    transport.append(CandidateRole(None, "tree.nodes"))
    transport.append(CandidateRole(None, "tree.root"))
    transport.append(CandidateRole(None, "tree.root.arena_ref"))
    transport.append(CandidateRole(None, "tree.root.slot"))

    for ref in by_slot:
        node = nodes[ref]
        prefix = f"tree.nodes[a0:{ref.slot}]"
        transport.extend((
            CandidateRole(ref, prefix),
            CandidateRole(ref, f"{prefix}.ref"),
            CandidateRole(ref, f"{prefix}.ref.arena_ref"),
            CandidateRole(ref, f"{prefix}.ref.slot"),
        ))
        semantic.extend(CandidateRole(ref, f"{prefix}.{field}") for field in SEMANTIC_FIELDS)
        children = node["children"]
        if type(children) is not list:
            raise CandidateGraphError("MalformedCandidateGraph", f"{prefix}.children", "children must be an ordered array")
        for ordinal, child in enumerate(children):
            child_ref = _ref(child, f"{prefix}.children[{ordinal}]")
            edge = f"{prefix}.children[{ordinal}]"
            semantic.extend((
                CandidateRole(child_ref, edge),
                CandidateRole(child_ref, f"{edge}.arena_ref"),
                CandidateRole(child_ref, f"{edge}.slot"),
            ))
        parameters = node["block_parameters"]
        if type(parameters) is not list:
            raise CandidateGraphError("MalformedCandidateGraph", f"{prefix}.block_parameters", "block_parameters must be an ordered array")
        for ordinal, parameter in enumerate(parameters):
            if type(parameter) is not dict or set(parameter) != {"name", "name_span"}:
                raise CandidateGraphError(
                    "MalformedCandidateGraph", f"{prefix}.block_parameters[{ordinal}]", "block parameter is not the closed record"
                )
            path = f"{prefix}.block_parameters[{ordinal}]"
            semantic.extend((
                CandidateRole(ref, path),
                CandidateRole(ref, f"{path}.name"),
                CandidateRole(ref, f"{path}.name_span"),
            ))
    return tuple(transport), tuple(semantic)


def _topology(root: NodeRef, nodes: dict[NodeRef, dict[str, Any]], by_slot: tuple[NodeRef, ...]) -> tuple[dict[NodeRef, NodeRef | None], tuple[NodeRef, ...]]:
    if root not in nodes:
        raise CandidateGraphError("DanglingCandidateRoot", "tree.root", "root identity is absent from the node table")
    parent_of: dict[NodeRef, NodeRef | None] = {root: None}
    for parent_ref in by_slot:
        node = nodes[parent_ref]
        children = node["children"]
        if type(children) is not list:
            raise CandidateGraphError("MalformedCandidateGraph", f"tree.nodes[a0:{parent_ref.slot}].children", "children must be an array")
        seen: set[NodeRef] = set()
        for ordinal, raw_child in enumerate(children):
            child_ref = _ref(raw_child, f"tree.nodes[a0:{parent_ref.slot}].children[{ordinal}]")
            if child_ref not in nodes:
                raise CandidateGraphError("DanglingCandidateChild", f"tree.nodes[a0:{parent_ref.slot}].children[{ordinal}]", "child identity is absent")
            if child_ref in seen:
                raise CandidateGraphError("RepeatedChildIdentity", f"tree.nodes[a0:{parent_ref.slot}].children[{ordinal}]", "parent repeats a child identity")
            seen.add(child_ref)
            previous = parent_of.get(child_ref, ...)
            if previous is ...:
                parent_of[child_ref] = parent_ref
            elif previous != parent_ref:
                raise CandidateGraphError("MultipleCandidateParents", f"tree.nodes[a0:{child_ref.slot}]", "candidate node has more than one parent")
            elif child_ref == root:
                raise CandidateGraphError("CandidateRootHasParent", "tree.root", "root identity is referenced as a child")

    preorder: list[NodeRef] = []
    visiting: set[NodeRef] = set()
    visited: set[NodeRef] = set()
    stack: list[tuple[NodeRef, bool]] = [(root, False)]
    while stack:
        ref, exiting = stack.pop()
        if exiting:
            visiting.discard(ref)
            visited.add(ref)
            continue
        if ref in visiting:
            raise CandidateGraphError("CandidateCycle", f"tree.nodes[a0:{ref.slot}]", "candidate child edges contain a cycle")
        if ref in visited:
            continue
        visiting.add(ref)
        preorder.append(ref)
        stack.append((ref, True))
        for raw_child in reversed(nodes[ref]["children"]):
            child_ref = _ref(raw_child, f"tree.nodes[a0:{ref.slot}].children")
            stack.append((child_ref, False))
    if len(visited) != len(nodes):
        missing = next(ref for ref in by_slot if ref not in visited)
        raise CandidateGraphError("UnreachableCandidateNode", f"tree.nodes[a0:{missing.slot}]", "node is not reachable from the root")
    if len(parent_of) != len(nodes):
        missing = next(ref for ref in by_slot if ref not in parent_of)
        raise CandidateGraphError("UnreachableCandidateNode", f"tree.nodes[a0:{missing.slot}]", "node has no parent path from the root")
    return parent_of, tuple(preorder)


def build_candidate_graph(document: dict[str, Any], schema: dict[str, Any]) -> CandidateGraph:
    """Build an identity-preserving graph after the public wire validator ran."""
    del schema  # The wire validator already checked the supplied closed schema.
    if type(document) is not dict or set(document) != set(ARTIFACT_FIELDS):
        raise CandidateGraphError("MalformedCandidateArtifact", "$artifact", "candidate document has unexpected top-level fields")
    tree, nodes, by_slot = _node_table(document)
    if set(tree) != {"revision_ref", "arena_ref", "root", "allocated_node_count", "nodes"}:
        raise CandidateGraphError("MalformedCandidateTree", "tree", "tree envelope is not closed")
    if type(tree["root"]) is not dict:
        raise CandidateGraphError("MalformedCandidateRoot", "tree.root", "root ref is not an object")
    root = _ref(tree["root"], "tree.root")
    parent_of, preorder = _topology(root, nodes, by_slot)
    transport, source = _enumerate_roles(document, by_slot, nodes)
    return CandidateGraph(
        document=document,
        root=root,
        nodes=nodes,
        by_slot=by_slot,
        parent_of=parent_of,
        preorder=preorder,
        transport_roles=transport,
        source_roles=source,
    )
