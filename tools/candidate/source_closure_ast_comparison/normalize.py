"""Authenticated candidate-to-Pin AST normalization boundary.

Only the reviewed constructor subset is mapped. Unknown syntax and source
geometry fail closed with an explicit role partition and no partial tree.
"""

from __future__ import annotations

from dataclasses import dataclass
import importlib.util
from pathlib import Path
import sys
from typing import Any, Literal


NormalizationStatus = Literal["Complete", "Unsupported", "NotAttempted", "Rejected"]
CANDIDATE_SCHEMA_ID_V4 = "adamas-v2-candidate-syntax-graph/v4"
CANDIDATE_SCHEMA_ID_V5 = "adamas-v2-candidate-syntax-graph/v5"


@dataclass(frozen=True)
class NormalizationIssue:
    code: str
    path: str
    reason: str
    details: Any = None


@dataclass(frozen=True)
class GeneratedNode:
    pin_kind: str
    role: str
    source_refs: tuple[Any, ...]


@dataclass(frozen=True)
class NormalizationProvenance:
    artifact_sha256: str | None
    source_sha256: str | None
    candidate_node_count: int
    transport_wrappers: tuple[Any, ...]
    consumed_source_roles: tuple[Any, ...]
    unconsumed_candidate_roles: tuple[Any, ...]
    generated_constructor_nodes: tuple[GeneratedNode, ...]


@dataclass(frozen=True)
class NormalizationResult:
    candidate_parse_status: str | None
    candidate_parse_issue: NormalizationIssue | None
    candidate_projection_status: str | None
    candidate_projection_issue: NormalizationIssue | None
    normalization_status: NormalizationStatus
    tree: dict[str, Any] | None
    issue: NormalizationIssue | None
    provenance: NormalizationProvenance


def _load_file_module(module_name: str, path: Path) -> Any:
    """Load one explicitly bound local helper without ambient import paths."""
    existing = sys.modules.get(module_name)
    if existing is not None:
        existing_file = getattr(existing, "__file__", None)
        if existing_file is not None and Path(existing_file).resolve() == path.resolve():
            return existing
        raise RuntimeError(f"module name {module_name!r} is already bound to another file")
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"could not load bound module {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(module_name, None)
        raise
    return module


_MODULE_DIR = Path(__file__).resolve().parent
_CANDIDATE_DIR = _MODULE_DIR.parent / "source_closure_candidate_tree"
_graph = _load_file_module(
    "_adamas_source_closure_candidate_graph", _MODULE_DIR / "candidate_graph.py"
)
_locations = _load_file_module(
    "_adamas_source_closure_locations", _MODULE_DIR / "locations.py"
)
_mapping = _load_file_module(
    "_adamas_source_closure_constructor_mapping", _MODULE_DIR / "constructor_mapping.py"
)
_wire = _load_file_module(
    "_adamas_source_closure_candidate_wire", _CANDIDATE_DIR / "wire.py"
)
_named_calls = _load_file_module(
    "_adamas_source_span_named_call_projection",
    _MODULE_DIR.parent / "source_span_named_call_arguments_projection.py",
)


def _wire_issue(value: Any, path: str) -> NormalizationIssue | None:
    if value is None:
        return None
    if type(value) is not dict:
        return NormalizationIssue("MalformedAuthenticatedIssue", path, "validated issue is not an object")
    return NormalizationIssue(
        code=str(value.get("code", "UnknownIssue")),
        path=path,
        reason=str(value.get("message", "")),
        details=value.get("range"),
    )


def _empty_provenance() -> NormalizationProvenance:
    return NormalizationProvenance(None, None, 0, (), (), (), ())


def _rejected_artifact(reason: str) -> NormalizationResult:
    return NormalizationResult(
        candidate_parse_status=None,
        candidate_parse_issue=None,
        candidate_projection_status=None,
        candidate_projection_issue=None,
        normalization_status="Rejected",
        tree=None,
        issue=NormalizationIssue("CandidateArtifactInvalid", "$artifact", reason),
        provenance=_empty_provenance(),
    )


def normalize_member(
    artifact_bytes: bytes,
    *,
    expected_artifact_sha256: str,
    expected_member: dict[str, Any],
    capture: dict[str, Any],
    candidate_schema: dict[str, Any],
    source_bytes: bytes,
    pin_schema: dict[str, Any],
    candidate_schema_id: str = CANDIDATE_SCHEMA_ID_V4,
    named_call_arguments_schema: str | None = None,
    candidate_route: Any = None,
    candidate_schema_sha256: str | None = None,
    candidate_schema_bytes: bytes | None = None,
) -> NormalizationResult:
    """Authenticate a candidate member, then normalize only admitted roles.

    `pin_schema` is accepted as the closed field/type-order contract. This
    boundary never reads a Pin artifact or an expected paired tree.
    """
    try:
        document = _wire.validate_artifact_bytes(
            artifact_bytes,
            expected_sha256=expected_artifact_sha256,
            expected_member=expected_member,
            capture=capture,
            schema=candidate_schema,
            source_bytes=source_bytes,
            candidate_schema_id=candidate_schema_id,
        )
    except (_wire.CandidateWireError, KeyError, TypeError, ValueError) as exc:
        return _rejected_artifact(f"{type(exc).__name__}: {exc}")

    parse = document["parse"]
    projection = document["projection"]
    parse_issue = _wire_issue(parse["issue"], "$parse")
    projection_issue = _wire_issue(projection["issue"], "$projection")
    provenance = NormalizationProvenance(
        artifact_sha256=expected_artifact_sha256,
        source_sha256=expected_member["sha256"],
        candidate_node_count=0,
        transport_wrappers=(),
        consumed_source_roles=(),
        unconsumed_candidate_roles=(),
        generated_constructor_nodes=(),
    )

    if parse["status"] != "Complete":
        return NormalizationResult(
            candidate_parse_status=parse["status"],
            candidate_parse_issue=parse_issue,
            candidate_projection_status=projection["status"],
            candidate_projection_issue=projection_issue,
            normalization_status="NotAttempted",
            tree=None,
            issue=None,
            provenance=provenance,
        )
    if projection["status"] != "Complete":
        return NormalizationResult(
            candidate_parse_status=parse["status"],
            candidate_parse_issue=parse_issue,
            candidate_projection_status=projection["status"],
            candidate_projection_issue=projection_issue,
            normalization_status="NotAttempted",
            tree=None,
            issue=None,
            provenance=provenance,
        )

    if named_call_arguments_schema is not None and (
        type(named_call_arguments_schema) is not str
        or named_call_arguments_schema != _named_calls.NAMED_CALL_ARGUMENTS_SCHEMA
    ):
        return NormalizationResult(
            candidate_parse_status=parse["status"],
            candidate_parse_issue=parse_issue,
            candidate_projection_status=projection["status"],
            candidate_projection_issue=projection_issue,
            normalization_status="Unsupported",
            tree=None,
            issue=NormalizationIssue(
                "UnsupportedNamedCallSelector",
                "$selector",
                "named-call projection selector is not in the fixed active selector domain",
            ),
            provenance=provenance,
        )

    has_route_authority = any(value is not None for value in (
        candidate_route, candidate_schema_sha256, candidate_schema_bytes,
    ))
    named_call_plan = None
    if candidate_schema_id == CANDIDATE_SCHEMA_ID_V5:
        try:
            _named_calls.validate_active_named_call_arguments_route(
                selector=named_call_arguments_schema,
                candidate_schema_id=candidate_schema_id,
                candidate_route=candidate_route,
                candidate_schema=candidate_schema,
                candidate_schema_sha256=candidate_schema_sha256,
                candidate_schema_bytes=candidate_schema_bytes,
                capture=capture,
            )
            source_index = _named_calls.discover_source_index(source_bytes)
        except _named_calls.NamedCallProjectionError as exc:
            status = "Rejected" if exc.code == "CandidateSchemaRouteMismatch" else "Unsupported"
            return NormalizationResult(
                candidate_parse_status=parse["status"],
                candidate_parse_issue=parse_issue,
                candidate_projection_status=projection["status"],
                candidate_projection_issue=projection_issue,
                normalization_status=status,
                tree=None,
                issue=NormalizationIssue(exc.code, exc.path, exc.reason),
                provenance=provenance,
            )
        if named_call_arguments_schema is None and source_index.occurrences:
            return NormalizationResult(
                candidate_parse_status=parse["status"],
                candidate_parse_issue=parse_issue,
                candidate_projection_status=projection["status"],
                candidate_projection_issue=projection_issue,
                normalization_status="Unsupported",
                tree=None,
                issue=NormalizationIssue(
                    "NamedCallSelectorRequired",
                    "$selector",
                    "source-owned parenthesized named-call arguments require their explicit V5 selector",
                ),
                provenance=provenance,
            )
    elif named_call_arguments_schema is not None:
        if has_route_authority:
            try:
                _named_calls.validate_active_named_call_arguments_route(
                    selector=named_call_arguments_schema,
                    candidate_schema_id=candidate_schema_id,
                    candidate_route=candidate_route,
                    candidate_schema=candidate_schema,
                    candidate_schema_sha256=candidate_schema_sha256,
                    candidate_schema_bytes=candidate_schema_bytes,
                    capture=capture,
                )
            except _named_calls.NamedCallProjectionError as exc:
                return NormalizationResult(
                    candidate_parse_status=parse["status"],
                    candidate_parse_issue=parse_issue,
                    candidate_projection_status=projection["status"],
                    candidate_projection_issue=projection_issue,
                    normalization_status="Rejected",
                    tree=None,
                    issue=NormalizationIssue(exc.code, exc.path, exc.reason),
                    provenance=provenance,
                )
        return NormalizationResult(
            candidate_parse_status=parse["status"],
            candidate_parse_issue=parse_issue,
            candidate_projection_status=projection["status"],
            candidate_projection_issue=projection_issue,
            normalization_status="Unsupported",
            tree=None,
            issue=NormalizationIssue(
                "NamedCallSchemaUnsupported",
                "$candidate_schema",
                "named-call AST mapping requires the authenticated V5 candidate schema",
            ),
            provenance=provenance,
        )
    elif has_route_authority:
        try:
            _named_calls.validate_active_named_call_arguments_route(
                selector=None,
                candidate_schema_id=candidate_schema_id,
                candidate_route=candidate_route,
                candidate_schema=candidate_schema,
                candidate_schema_sha256=candidate_schema_sha256,
                candidate_schema_bytes=candidate_schema_bytes,
                capture=capture,
            )
        except _named_calls.NamedCallProjectionError as exc:
            status = "Rejected" if exc.code == "CandidateSchemaRouteMismatch" else "Unsupported"
            return NormalizationResult(
                candidate_parse_status=parse["status"],
                candidate_parse_issue=parse_issue,
                candidate_projection_status=projection["status"],
                candidate_projection_issue=projection_issue,
                normalization_status=status,
                tree=None,
                issue=NormalizationIssue(exc.code, exc.path, exc.reason),
                provenance=provenance,
            )

    try:
        graph = _graph.build_candidate_graph(document, candidate_schema)
    except _graph.CandidateGraphError as exc:
        return NormalizationResult(
            candidate_parse_status=parse["status"],
            candidate_parse_issue=parse_issue,
            candidate_projection_status=projection["status"],
            candidate_projection_issue=projection_issue,
            normalization_status="Rejected",
            tree=None,
            issue=NormalizationIssue(exc.code, exc.path, exc.reason),
            provenance=provenance,
        )

    if candidate_schema_id == CANDIDATE_SCHEMA_ID_V5:
        try:
            named_call_plan = _named_calls.build_authenticated_named_call_plan(source_bytes, graph)
        except _named_calls.NamedCallProjectionError as exc:
            return NormalizationResult(
                candidate_parse_status=parse["status"],
                candidate_parse_issue=parse_issue,
                candidate_projection_status=projection["status"],
                candidate_projection_issue=projection_issue,
                normalization_status="Rejected",
                tree=None,
                issue=NormalizationIssue(exc.code, exc.path, exc.reason),
                provenance=provenance,
            )

    provenance = NormalizationProvenance(
        artifact_sha256=expected_artifact_sha256,
        source_sha256=expected_member["sha256"],
        candidate_node_count=len(graph.nodes),
        transport_wrappers=graph.transport_roles,
        consumed_source_roles=(),
        unconsumed_candidate_roles=graph.all_unconsumed_roles(),
        generated_constructor_nodes=(),
    )
    try:
        source_index = _locations.SourceIndex(source_bytes)
    except _locations.SourceGeometryError as exc:
        return NormalizationResult(
            candidate_parse_status=parse["status"],
            candidate_parse_issue=parse_issue,
            candidate_projection_status=projection["status"],
            candidate_projection_issue=projection_issue,
            normalization_status="Unsupported",
            tree=None,
            issue=NormalizationIssue(exc.code, exc.path, exc.reason),
            provenance=provenance,
        )

    try:
        mapped = _mapping._map_authenticated_graph(
            graph,
            source_bytes,
            pin_schema,
            expected_member["path"],
            source_index,
            named_call_plan,
        )
    except _mapping.MappingUnsupported as exc:
        consumed = set(exc.consumed_source_roles)
        provenance = NormalizationProvenance(
            artifact_sha256=expected_artifact_sha256,
            source_sha256=expected_member["sha256"],
            candidate_node_count=len(graph.nodes),
            transport_wrappers=graph.transport_roles,
            consumed_source_roles=tuple(
                role for role in graph.source_roles if role in consumed
            ),
            unconsumed_candidate_roles=tuple(
                role for role in graph.source_roles if role not in consumed
            ),
            generated_constructor_nodes=tuple(
                GeneratedNode(node.pin_kind, node.role, node.source_refs)
                for node in exc.generated_constructor_nodes
            ),
        )
        return NormalizationResult(
            candidate_parse_status=parse["status"],
            candidate_parse_issue=parse_issue,
            candidate_projection_status=projection["status"],
            candidate_projection_issue=projection_issue,
            normalization_status="Unsupported",
            tree=None,
            issue=NormalizationIssue(exc.code, exc.path, exc.reason),
            provenance=provenance,
        )

    provenance = NormalizationProvenance(
        artifact_sha256=expected_artifact_sha256,
        source_sha256=expected_member["sha256"],
        candidate_node_count=len(graph.nodes),
        transport_wrappers=graph.transport_roles,
        consumed_source_roles=mapped.consumed_source_roles,
        unconsumed_candidate_roles=(),
        generated_constructor_nodes=tuple(
            GeneratedNode(node.pin_kind, node.role, node.source_refs)
            for node in mapped.generated_constructor_nodes
        ),
    )
    return NormalizationResult(
        candidate_parse_status=parse["status"],
        candidate_parse_issue=parse_issue,
        candidate_projection_status=projection["status"],
        candidate_projection_issue=projection_issue,
        normalization_status="Complete",
        tree=mapped.tree,
        issue=None,
        provenance=provenance,
    )
