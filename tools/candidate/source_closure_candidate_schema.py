#!/usr/bin/env python3
"""Closed source/schema binding for the current candidate syntax wire.

This module deliberately audits a small, versioned field map.  It does not
normalize syntax or compare the candidate tree with Pin.
"""
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import re
import stat
from typing import Any


SCHEMA_ID = "adamas-v2-candidate-syntax-graph/v2"
SCHEMA_MAP = "tools/candidate/source_closure_candidate_schema_v2.json"
MAX_SCHEMA_BYTES = 256 * 1024
MAX_SOURCE_BYTES_EACH = 64 * 1024
MAX_SOURCE_BYTES_TOTAL = 2 * 1024 * 1024

EXPECTED_SOURCE_BINDINGS = {
    "src/adamas_v2/frontend/syntax_node.cr": "7d2af22368d759f5f8087da610ff4dda0d24b4626ad332de9c6845c934f07034",
    "src/adamas_v2/frontend/syntax_tree.cr": "59802f49f724421a6ebf20e83800d3b3275e2abb8394a83bdfde9a4f8bef4576",
    "src/adamas_v2/frontend/syntax_tree_validator.cr": "4edb8e6c4cdc526d157c0a3d0a3c2de81a30b6c67a93289381bc7290be09e84f",
    "src/adamas_v2/frontend/node_ref.cr": "82096e23a9b2ad396467ef1a5953e2e4d1f14ef6a36c19146f146b3d689b8fa8",
    "src/adamas_v2/frontend/source_span.cr": "b3f51e35521a268f9e0c4266450dd2bc33bd6067b936e9a05761ad6093d923ad",
    "src/adamas_v2/frontend/raw_byte_range.cr": "416566bdbafb5e7526eae5571299df5393186febf309b4dfccff2bd5b9a87de1",
    "src/adamas_v2/frontend/source_revision.cr": "76be7bc929b004b8a9c8e3d98c88bc35dd5a3c84da2d3bea8482cd867ab7959f",
    "src/adamas_v2/frontend/parser_types.cr": "34b22ec435790cd5f89f029fc63e0f53824ab3167b4dc11aaf71af5470d62f34",
    "src/adamas_v2/frontend/parser.cr": "ebb86a7d3738e298138b48249f0960962cd3bceee3febe6146f499f2bb9bf3a0",
    "src/adamas_v2/frontend/source_span_syntax_payloads.cr": "87866307d6151203e13feeb6d991d6928d3d14f0b44bff92955cbee5c14b531b",
    "src/adamas_v2/frontend/block_parameter_metadata.cr": "6c29e417cfd79db1efa03325766eead9baddf1f14b07e5ad1476eb05cfffd1ff",
    "src/adamas_v2/frontend/assignment_brace_call_block_parser.cr": "c061fd8ab694f06f65f2fe5790997f9ecf0ac12aeba5a5100244ceb5f3f774fb",
    "src/adamas_v2/frontend/block_parameter_parser.cr": "9084f14681a9d10d3d644b385e49f90b58ea20453cb9bca64a7a4e94f3772fce",
    "src/adamas_v2/frontend/expression_parser.cr": "bbc6dd0ac39b612a195eb48bb62200c0c36f5f54c814b5715f3287f3aaeee6a3",
    "src/adamas_v2/frontend/parenthesized_brace_call_block_owner_validator.cr": "3699beec8598b89893b5444ce691c81b8ac1258188a41d7e64036db9f0753e4d",
    "src/adamas_v2/frontend/parse_session.cr": "89405860bbf35c2ac65ca36755a10cd55733fffa5438aa6d78bd59ba9fb11908",
    "src/adamas_v2/frontend/syntax_node_expression_validator.cr": "fa62a5504b971e7b0640a70a240398adab885ab0c97d8a2b8b62eeeb6a559b45",
    "src/adamas_v2.cr": "6182107c7dbf420fe53b1659caf369f9b79471f0a2bb1e86d017ac30473c46f2",
    "src/adamas_v2/frontend/lex_scan_candidate.cr": "f37afd720549a4ed1eb005edb469a0bcec20c8565ac584c5537ed470128ef228",
    "src/adamas_v2/frontend/token_cursor.cr": "44dc52754e4edbd4b0b88c8fa07abe3ed099999c824ab5f218f0754ab1f69a9e",
    "src/adamas_v2/frontend/lex_scan_engine.cr": "9a450c069210e10ab88196466aac62524042d7cb5635b57a95a30647dc615182",
}


class CandidateSchemaError(ValueError):
    """The closed candidate wire map or one of its source bindings is stale."""


def _sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _reject_duplicate_keys(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise CandidateSchemaError(f"duplicate JSON key: {key}")
        result[key] = value
    return result


def _open_absolute_directory(path: Path, label: str) -> int:
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    directory = getattr(os, "O_DIRECTORY", 0)
    cloexec = getattr(os, "O_CLOEXEC", 0)
    if not (nofollow and directory):
        raise CandidateSchemaError("platform lacks no-follow directory opens")
    if not path.is_absolute() or Path(os.path.normpath(str(path))) != path:
        raise CandidateSchemaError(f"{label} path must be canonical and absolute")
    fd = -1
    try:
        fd = os.open("/", os.O_RDONLY | directory | nofollow | cloexec)
        for component in path.parts[1:]:
            if component in ("", ".", ".."):
                raise CandidateSchemaError(f"{label} path has a noncanonical component")
            next_fd = os.open(component, os.O_RDONLY | directory | nofollow | cloexec, dir_fd=fd)
            os.close(fd)
            fd = next_fd
        return fd
    except CandidateSchemaError:
        if fd >= 0:
            os.close(fd)
        raise
    except OSError as exc:
        if fd >= 0:
            os.close(fd)
        raise CandidateSchemaError(f"cannot open nonsymlink {label} directory: {exc}") from exc


def _read_regular_at(parent_fd: int, name: str, cap: int, label: str) -> bytes:
    if type(cap) is not int or cap < 0 or cap > MAX_SOURCE_BYTES_TOTAL:
        raise CandidateSchemaError(f"{label} cap must be an exact integer within the schema audit bound")
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    nonblocking = getattr(os, "O_NONBLOCK", 0)
    if not (nofollow and nonblocking):
        raise CandidateSchemaError("platform lacks no-follow/nonblocking file opens")
    if type(name) is not str or not name or "/" in name or name in {".", ".."}:
        raise CandidateSchemaError(f"{label} is not a single safe filename")
    fd = -1
    try:
        fd = os.open(name, os.O_RDONLY | nofollow | nonblocking | getattr(os, "O_CLOEXEC", 0), dir_fd=parent_fd)
        before = os.fstat(fd)
        if not stat.S_ISREG(before.st_mode) or before.st_size < 0 or before.st_size > cap:
            raise CandidateSchemaError(f"{label} is not a regular file within its {cap} byte cap")
        parts: list[bytes] = []
        size = 0
        while True:
            part = os.read(fd, min(65536, cap + 1 - size))
            if not part:
                break
            size += len(part)
            if size > cap:
                raise CandidateSchemaError(f"{label} exceeded its {cap} byte cap while reading")
            parts.append(part)
        after = os.fstat(fd)
        identity = lambda row: (row.st_dev, row.st_ino, row.st_size, row.st_mtime_ns, row.st_ctime_ns)
        if identity(before) != identity(after) or size != before.st_size:
            raise CandidateSchemaError(f"{label} changed while it was read")
        return b"".join(parts)
    except CandidateSchemaError:
        raise
    except OSError as exc:
        raise CandidateSchemaError(f"cannot read {label} as a regular nonsymlink file: {exc}") from exc
    finally:
        if fd >= 0:
            os.close(fd)


def _read_regular(path: Path, cap: int, label: str) -> bytes:
    if not path.is_absolute() or len(path.parts) < 2:
        raise CandidateSchemaError(f"{label} path must be absolute")
    parent = _open_absolute_directory(path.parent, label)
    try:
        return _read_regular_at(parent, path.name, cap, label)
    finally:
        os.close(parent)


def _read_source_beneath(root: Path, relative: str) -> bytes:
    if type(relative) is not str or not relative.startswith("src/") or "\\" in relative:
        raise CandidateSchemaError("coverage source path is not canonical")
    parts = relative.split("/")
    if any(part in ("", ".", "..") for part in parts):
        raise CandidateSchemaError("coverage source path has an unsafe component")
    parent = _open_absolute_directory(root, "repository root")
    try:
        for part in parts[:-1]:
            next_fd = os.open(
                part,
                os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0),
                dir_fd=parent,
            )
            os.close(parent)
            parent = next_fd
        return _read_regular_at(parent, parts[-1], MAX_SOURCE_BYTES_EACH, relative)
    except CandidateSchemaError:
        raise
    except OSError as exc:
        raise CandidateSchemaError(f"cannot traverse coverage source without following links: {relative}: {exc}") from exc
    finally:
        os.close(parent)


def _strict_json(raw: bytes, label: str) -> Any:
    try:
        text = raw.decode("utf-8", "strict")
        return json.loads(text, object_pairs_hook=_reject_duplicate_keys, parse_constant=lambda value: (_ for _ in ()).throw(CandidateSchemaError(f"invalid JSON constant {value}")))
    except CandidateSchemaError:
        raise
    except (UnicodeDecodeError, json.JSONDecodeError, RecursionError, ValueError) as exc:
        raise CandidateSchemaError(f"{label} is not strict UTF-8 JSON: {exc}") from exc


def _read_enum(source: str, enum_name: str, label: str) -> list[str]:
    match = re.search(
        rf"^\s*enum\s+{re.escape(enum_name)}\s*\n(?P<body>.*?)^\s*end\s*$",
        source,
        re.MULTILINE | re.DOTALL,
    )
    if match is None:
        raise CandidateSchemaError(f"{label} is missing enum {enum_name}")
    values = re.findall(r"^\s{4}([A-Za-z][A-Za-z0-9_]*)\s*$", match.group("body"), re.MULTILINE)
    if not values or len(values) != len(set(values)):
        raise CandidateSchemaError(f"{label}.{enum_name} is empty or duplicated")
    return values


def _field_rows(value: Any, label: str) -> list[dict[str, Any]]:
    if type(value) is not list or any(type(row) is not dict for row in value):
        raise CandidateSchemaError(f"{label} must be an array of objects")
    return value


def load_verified_schema(repo_root: Path, schema_path: Path | None = None) -> dict[str, Any]:
    """Load the closed map and fail on source, field, or enum drift."""
    return load_verified_schema_binding(repo_root, schema_path)[0]


def load_verified_schema_binding(repo_root: Path, schema_path: Path | None = None) -> tuple[dict[str, Any], str]:
    """Load the closed map and return its exact caller-bindable byte digest."""
    root = repo_root.resolve(strict=True)
    if root != repo_root or not root.is_dir():
        raise CandidateSchemaError("repository root must be canonical and absolute")
    path = schema_path or (root / SCHEMA_MAP)
    if not path.is_absolute():
        raise CandidateSchemaError("schema map path must be absolute")
    raw = _read_regular(path, MAX_SCHEMA_BYTES, "candidate schema map")
    document = _strict_json(raw, "candidate schema map")
    if type(document) is not dict or set(document) != {
        "capture_limits", "coverage", "coverage_sources", "enum_domains", "parse_result",
        "schema_id", "source_unit_key_policy", "tree_contract", "version",
    } or document.get("schema_id") != SCHEMA_ID or type(document.get("version")) is not int or document.get("version") != 2:
        raise CandidateSchemaError("candidate schema map identity is unsupported")

    limits = document["capture_limits"]
    expected_limits = {
        "artifact_bytes_per_member": 16 * 1024 * 1024,
        "artifact_bytes_per_run": 256 * 1024 * 1024,
        "run_index_bytes": 128 * 1024,
        "members": 128,
        "source_bytes_per_member": MAX_SOURCE_BYTES_EACH,
        "source_bytes_per_run": MAX_SOURCE_BYTES_TOTAL,
        "verified_view_bytes": 128 * 1024,
    }
    if (
        type(limits) is not dict
        or set(limits) != set(expected_limits)
        or any(type(limits[key]) is not int or limits[key] != expected for key, expected in expected_limits.items())
    ):
        raise CandidateSchemaError("candidate capture caps differ from the reviewed hard limits")
    source_unit_policy = document["source_unit_key_policy"]
    if type(source_unit_policy) is not dict or source_unit_policy != {
        "workspace_id": "adamas-v2-source-closure",
        "uri_template": "source-closure://{manifest_sha256}/{member_path}",
        "resolution_root_template": "closure:{closure_sha256}",
        "envelope_fields": ["workspace_id", "uri", "resolution_root_id"],
    }:
        raise CandidateSchemaError("SourceUnitKey derivation policy changed")

    source_rows = _field_rows(document.get("coverage_sources"), "coverage_sources")
    if len(source_rows) != len(EXPECTED_SOURCE_BINDINGS):
        raise CandidateSchemaError("coverage source roster length changed")
    observed_bindings: dict[str, str] = {}
    source_bytes: dict[str, bytes] = {}
    total = 0
    for row in source_rows:
        if set(row) != {"path", "lines", "sha256"}:
            raise CandidateSchemaError("coverage source row has unknown or missing fields")
        relative = row["path"]
        if type(relative) is not str or relative in observed_bindings:
            raise CandidateSchemaError("coverage source path is duplicated or malformed")
        if type(row["lines"]) is not str or not row["lines"]:
            raise CandidateSchemaError(f"coverage source line citation is malformed: {relative}")
        data = _read_source_beneath(root, relative)
        digest = _sha256(data)
        if type(row["sha256"]) is not str or re.fullmatch(r"[0-9a-f]{64}", row["sha256"]) is None or digest != row["sha256"]:
            raise CandidateSchemaError(f"coverage source drift: {relative}")
        observed_bindings[relative] = digest
        source_bytes[relative] = data
        total += len(data)
        if total > MAX_SOURCE_BYTES_TOTAL:
            raise CandidateSchemaError("coverage source files exceed the 2 MiB audit cap")
    if observed_bindings != EXPECTED_SOURCE_BINDINGS:
        raise CandidateSchemaError("coverage source roster or caller-bound source hashes changed")

    try:
        sources = {path: data.decode("utf-8", "strict") for path, data in source_bytes.items()}
    except UnicodeDecodeError as exc:
        raise CandidateSchemaError(f"coverage source is not UTF-8: {exc}") from exc
    enum_sources = {
        "SyntaxNodeKind": ("src/adamas_v2/frontend/syntax_node.cr", "syntax_node.cr"),
        "CallForm": ("src/adamas_v2/frontend/syntax_node.cr", "syntax_node.cr"),
        "DeclarationVisibility": ("src/adamas_v2/frontend/syntax_node.cr", "syntax_node.cr"),
        "IntegerLiteralKind": ("src/adamas_v2/frontend/source_span_syntax_payloads.cr", "source_span_syntax_payloads.cr"),
        "ParseStatus": ("src/adamas_v2/frontend/parser_types.cr", "parser_types.cr"),
        "ParseIssueCode": ("src/adamas_v2/frontend/parser_types.cr", "parser_types.cr"),
    }
    enum_domains = document.get("enum_domains")
    coverage_enum_domains = document.get("coverage", {}).get("enum_domains") if type(document.get("coverage")) is dict else None
    if (
        type(enum_domains) is not dict
        or set(enum_domains) != set(enum_sources)
        or type(coverage_enum_domains) is not dict
        or coverage_enum_domains != enum_domains
    ):
        raise CandidateSchemaError("closed enum domain roster changed")
    for enum_name, (source_path, label) in enum_sources.items():
        expected = enum_domains[enum_name]
        observed = _read_enum(sources[source_path], enum_name, label)
        if type(expected) is not list or expected != observed:
            raise CandidateSchemaError(f"closed enum values drifted for {enum_name}")

    coverage = document.get("coverage")
    if type(coverage) is not dict or set(coverage) != {
        "completeness_rule", "enum_domains", "getter_inventory", "nested_payloads",
        "source_range_contract", "syntax_node_semantic_facts", "transport_identity",
        "transport_identity_fact",
    }:
        raise CandidateSchemaError("coverage contract is missing")
    properties = _field_rows(coverage.get("getter_inventory"), "coverage.getter_inventory")
    property_names = [row.get("wire_name") for row in properties]
    if len(property_names) != 15 or len(set(property_names)) != 15:
        raise CandidateSchemaError("candidate semantic property contract must contain exactly 15 unique facts")
    if set(property_names) != {
        "kind", "span", "name", "value", "call_form", "name_span", "path_is_absolute",
        "is_struct", "is_abstract", "visibility", "end_span", "integer_literal",
        "header_span", "children", "block_parameters",
    }:
        raise CandidateSchemaError("candidate semantic property roster changed")

    node_source = sources["src/adamas_v2/frontend/syntax_node.cr"]
    declared_getters = {
        name: re.sub(r"\s+", "", type_text)
        for name, type_text in re.findall(r"^\s*getter\s+([A-Za-z_][A-Za-z0-9_]*)\s*:\s*([^\n#]+)", node_source, re.MULTILINE)
    }
    method_properties = {
        name: re.sub(r"\s+", "", type_text)
        for name, type_text in re.findall(r"^\s*def\s+(children|block_parameters)\s*:\s*([^\n]+)", node_source, re.MULTILINE)
    }
    declared_properties = {row["wire_name"]: re.sub(r"\s+", "", row["crystal_type"]) for row in properties}
    expected_ref = coverage.get("transport_identity")
    if type(expected_ref) is not dict or expected_ref.get("wire_name") != "ref" or expected_ref.get("crystal_type") != "NodeRef":
        raise CandidateSchemaError("transport identity must preserve the NodeRef property")
    declared_getters["ref"] = declared_getters.pop("ref", "")
    if declared_properties != {key: value for key, value in {**declared_getters, **method_properties}.items() if key != "ref"}:
        raise CandidateSchemaError("candidate field map does not match all declared SyntaxNode accessors")
    if declared_getters.get("ref") != "NodeRef" or len(declared_getters) != 14 or method_properties != {
        "children": "Array(NodeRef)", "block_parameters": "Array(BlockParameterMetadata)"
    }:
        raise CandidateSchemaError("SyntaxNode getter or computed-property declaration set changed")

    parse_result = document["parse_result"]
    if type(parse_result) is not dict or set(parse_result) != {
        "citations", "invariant", "issue_fields", "properties", "range_variants", "statuses",
    } or parse_result["statuses"] != document["enum_domains"]["ParseStatus"] or parse_result["range_variants"] != ["SourceSpan", "RawByteRange"] or parse_result["issue_fields"] != ["code", "message", "range"]:
        raise CandidateSchemaError("parse result contract differs from the reviewed issue/status alternatives")
    tree_contract = document["tree_contract"]
    if type(tree_contract) is not dict or set(tree_contract) != {
        "citations", "edge_rule", "exact_object_check", "raw_graph_policy", "source_ownership", "table_order", "topology",
    }:
        raise CandidateSchemaError("tree graph contract is missing or has an unknown field")
    return document, _sha256(raw)
