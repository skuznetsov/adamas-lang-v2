"""Closed, explicit dispatch for candidate schema generations.

This module has no import-time file access. Callers load the fixed schema
modules through their existing bounded module loader, then pass those modules
here for an exact caller-selected route.
"""
from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
from types import ModuleType
from typing import Any


V4_SCHEMA_ID = "adamas-v2-candidate-syntax-graph/v4"
V5_SCHEMA_ID = "adamas-v2-candidate-syntax-graph/v5"


class CandidateSchemaRouteError(ValueError):
    """The caller selected an unknown or mismatched candidate schema route."""


@dataclass(frozen=True, slots=True)
class CandidateSchemaRoute:
    schema_id: str
    version: int
    map_path: str
    wire_schema: str
    view_schema: str
    run_schema: str


_ROUTES = {
    V4_SCHEMA_ID: CandidateSchemaRoute(
        schema_id=V4_SCHEMA_ID,
        version=4,
        map_path="tools/candidate/source_closure_candidate_schema_v4.json",
        wire_schema=V4_SCHEMA_ID,
        view_schema="adamas-v2-verified-source-closure-view/v1",
        run_schema="adamas-v2-candidate-syntax-run/v1",
    ),
    V5_SCHEMA_ID: CandidateSchemaRoute(
        schema_id=V5_SCHEMA_ID,
        version=5,
        map_path="tools/candidate/source_closure_candidate_schema_v5.json",
        wire_schema=V5_SCHEMA_ID,
        view_schema="adamas-v2-verified-source-closure-view/v2",
        run_schema="adamas-v2-candidate-syntax-run/v2",
    ),
}


def select_candidate_schema(candidate_schema_id: str) -> CandidateSchemaRoute:
    if type(candidate_schema_id) is not str:
        raise CandidateSchemaRouteError("candidate schema selector must be exact text")
    route = _ROUTES.get(candidate_schema_id)
    if route is None:
        raise CandidateSchemaRouteError("candidate schema selector is unsupported")
    return route


def load_verified_schema_binding(
    repo_root: Path,
    *,
    candidate_schema_id: str,
    schema_path: Path | None,
    schema_module: ModuleType,
) -> tuple[dict[str, Any], str]:
    """Load one selected binding and reject map identity/version substitution."""
    route = select_candidate_schema(candidate_schema_id)
    load = getattr(schema_module, "load_verified_schema_binding", None)
    if not callable(load):
        raise CandidateSchemaRouteError("selected schema module has no verified binding loader")
    schema, schema_sha256 = load(repo_root, schema_path)
    if (
        type(schema) is not dict
        or schema.get("schema_id") != route.schema_id
        or type(schema.get("version")) is not int
        or schema.get("version") != route.version
        or type(schema_sha256) is not str
        or len(schema_sha256) != 64
        or any(char not in "0123456789abcdef" for char in schema_sha256)
    ):
        raise CandidateSchemaRouteError("loaded schema map differs from the exact caller-selected route")
    return schema, schema_sha256

