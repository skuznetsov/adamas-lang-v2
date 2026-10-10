"""Pinned scanner loading and complete literal-header graph replay."""
from __future__ import annotations
from pathlib import Path
import types
from typing import Any
from _adamas_source_closure_manifest_types import (
    MAX_EDGES, MAX_PINNED_SOURCE_BYTES, MAX_SOURCE_BYTES_EACH,
    MAX_SOURCE_BYTES_TOTAL, ManifestError, PinnedSource, _EXPECTED_PINNED_SOURCE_BASIS,
    _InputFingerprint, _RESOLUTION_STATUS,
)
from _adamas_source_closure_manifest_io import (
    _fingerprint, _integer, _safe_relative_path, _sha256, _string, read_regular_beneath,
)

def _scanner_module(scanner_bytes: bytes, scanner_path: str) -> types.ModuleType:
    try:
        source = scanner_bytes.decode("utf-8", "strict")
        code = compile(source, scanner_path, "exec", dont_inherit=True)
    except (UnicodeDecodeError, SyntaxError, ValueError) as exc:
        raise ManifestError(f"bound scanner source cannot be compiled: {exc}") from exc
    module = types.ModuleType("_bound_compare_source_closure")
    module.__file__ = scanner_path
    try:
        exec(code, module.__dict__)
    except Exception as exc:
        raise ManifestError(f"bound scanner helpers cannot be loaded: {type(exc).__name__}: {exc}") from exc
    required = ("_header_requires", "_canonical_source_path", "EXTERNAL_REQUIRES", "ClosureError")
    if any(not hasattr(module, name) for name in required):
        raise ManifestError("bound scanner is missing a required literal-header helper")
    if type(module.EXTERNAL_REQUIRES) is not set or not all(type(name) is str for name in module.EXTERNAL_REQUIRES):
        raise ManifestError("bound scanner external require inventory is malformed")
    return module

def _source_walk(
    *,
    root: Path,
    root_relative: str,
    pin_prefix: str,
    expected_members: list[dict[str, Any]],
    expected_edges: list[dict[str, Any]],
    member_cap: int,
    scanner: types.ModuleType,
    fingerprints: list[_InputFingerprint],
) -> tuple[list[dict[str, Any]], list[dict[str, Any]], int, int, int, set[str]]:
    source_root = root / "src"
    member_rows: list[dict[str, Any]] = []
    edge_rows: list[dict[str, Any]] = []
    visited: set[str] = set()
    active: set[str] = set()
    pinned_cache: dict[str, PinnedSource] = {}
    external_names: set[str] = set()
    total_bytes = 0

    def visit(relative: str) -> None:
        nonlocal total_bytes
        if relative in active:
            raise ManifestError(f"literal local require cycle is unsupported: {relative}")
        if relative in visited:
            return
        if len(member_rows) >= member_cap:
            raise ManifestError("source graph exceeds profile member cap before traversal")
        data = read_regular_beneath(root, relative, MAX_SOURCE_BYTES_EACH)
        total_bytes += len(data)
        if total_bytes > MAX_SOURCE_BYTES_TOTAL:
            raise ManifestError("source graph exceeds total byte cap during traversal")
        digest = _sha256(data)
        row = {"order": len(member_rows), "path": relative, "bytes": len(data), "sha256": digest}
        member_rows.append(row)
        fingerprints.append(_fingerprint(relative, data, MAX_SOURCE_BYTES_EACH))
        if len(member_rows) > len(expected_members) or row != expected_members[len(member_rows) - 1]:
            raise ManifestError(f"source member roster/order differs at {relative}")
        try:
            source = data.decode("utf-8", "strict")
        except UnicodeDecodeError as exc:
            raise ManifestError(f"source header is not UTF-8: {relative}") from exc
        active.add(relative)
        owner_path = root / relative
        try:
            directives = scanner._header_requires(source, is_root=relative == root_relative)
        except Exception as exc:
            raise ManifestError(f"source require header is ambiguous in {relative}: {exc}") from exc
        if type(directives) is not list or len(directives) > MAX_EDGES:
            raise ManifestError(f"source header directive count is malformed or exceeds cap: {relative}")
        for ordinal, directive in enumerate(directives):
            if type(directive) is not tuple or len(directive) != 2:
                raise ManifestError(f"source header directive is malformed: {relative}")
            line_index, literal = directive
            line_index = _integer(line_index, f"{relative} header line")
            literal = _string(literal, f"{relative} require literal")
            edge_index = len(edge_rows)
            if edge_index >= MAX_EDGES:
                raise ManifestError("source graph exceeds edge cap during traversal")
            if literal.startswith("./") or literal.startswith("../"):
                try:
                    target_path = scanner._canonical_source_path(root, owner_path, literal)
                    target_relative = target_path.relative_to(root).as_posix()
                except Exception as exc:
                    raise ManifestError(f"local require target is invalid from {relative}: {exc}") from exc
                target_relative = _safe_relative_path(target_relative, "resolved local target")
                edge = {
                    "classification": "local",
                    "line": line_index + 1,
                    "literal": literal,
                    "ordinal": ordinal,
                    "owner": relative,
                    "target": target_relative,
                    "walk_order": edge_index,
                }
                edge_rows.append(edge)
                if edge_index >= len(expected_edges) or edge != expected_edges[edge_index]:
                    raise ManifestError(f"literal local edge roster/order differs at {relative}:{line_index + 1}")
                visit(target_relative)
            else:
                if literal not in scanner.EXTERNAL_REQUIRES:
                    raise ManifestError(f"bare require is outside the scanner's pinned external inventory: {literal}")
                external_names.add(literal)
                pinned_path = f"{literal}.cr"
                pinned = pinned_cache.get(pinned_path)
                if pinned is None:
                    pin_relative = f"{pin_prefix}/{pinned_path}"
                    pin_data = read_regular_beneath(root, pin_relative, MAX_PINNED_SOURCE_BYTES)
                    pinned = PinnedSource(
                        len(pin_data),
                        pinned_path,
                        _EXPECTED_PINNED_SOURCE_BASIS,
                        _sha256(pin_data),
                    )
                    pinned_cache[pinned_path] = pinned
                    fingerprints.append(_fingerprint(pin_relative, pin_data, MAX_PINNED_SOURCE_BYTES))
                edge = {
                    "classification": "external",
                    "line": line_index + 1,
                    "literal": literal,
                    "ordinal": ordinal,
                    "owner": relative,
                    "pinned_source": {
                        "bytes": pinned.bytes,
                        "path": pinned.path,
                        "resolution_basis": pinned.resolution_basis,
                        "sha256": pinned.sha256,
                    },
                    "resolution_status": _RESOLUTION_STATUS,
                    "walk_order": edge_index,
                }
                edge_rows.append(edge)
                if edge_index >= len(expected_edges) or edge != expected_edges[edge_index]:
                    raise ManifestError(f"literal external edge roster/order differs at {relative}:{line_index + 1}")
        active.remove(relative)
        visited.add(relative)

    visit(root_relative)
    if len(member_rows) != len(expected_members) or len(edge_rows) != len(expected_edges):
        raise ManifestError("literal-header walk did not consume the complete supplied member and edge rosters")
    return member_rows, edge_rows, total_bytes, len(external_names), len(pinned_cache), external_names
