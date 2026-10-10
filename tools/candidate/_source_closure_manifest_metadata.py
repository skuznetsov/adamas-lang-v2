"""Strict schema and frozen metadata validation."""
from __future__ import annotations
from pathlib import Path
from typing import Any
from _adamas_source_closure_manifest_types import (
    MAX_EDGES, MAX_HISTORICAL_MEMBERS, MAX_MEMBERS, MAX_ORACLE_MANIFEST_BYTES,
    MAX_PINNED_SOURCE_BYTES, MAX_SCANNER_BYTES, MAX_SOURCE_BYTES_EACH,
    MAX_SOURCE_BYTES_TOTAL, ManifestError, SCHEMA, _InputFingerprint,
    _RESOLUTION_STATUS, _SCOPE_EDGE_ORDER, _SCOPE_EXCLUSIONS,
    _SCOPE_EXTERNAL_HANDLING, _SCOPE_FAILURE_POLICY, _SCOPE_LIMITS_BY_SCHEMA,
    _SCOPE_ROOT_ROLE, _SCOPE_WALK,
)
from _adamas_source_closure_manifest_io import (
    _boolean, _digest, _fingerprint, _integer, _object, _safe_relative_path, _string,
)

def _expect_keys(value: Any, keys: set[str], label: str) -> dict[str, Any]:
    return _object(value, keys, label)

def _validate_manifest_metadata(
    document: dict[str, Any],
    *,
    root: Path,
    expected_head: str,
    expected_pin: tuple[str, str, str],
) -> tuple[str, int, str, str, str, str, list[dict[str, Any]], list[dict[str, Any]], dict[str, int], str, str, list[_InputFingerprint]]:
    top_keys = {
        "claim", "comparison_to_prior_scratch", "counts", "cycles", "edges",
        "historical_tool_profile", "members", "pinned_crystal", "repository",
        "scanner", "schema", "scope", "unresolved_inputs",
    }
    _expect_keys(document, top_keys, "manifest")
    schema = document["schema"]
    if type(schema) is not str or schema not in _SCOPE_LIMITS_BY_SCHEMA:
        raise ManifestError("unsupported static local require closure schema")
    member_cap, scope_limits = _SCOPE_LIMITS_BY_SCHEMA[schema]
    if document["claim"] != "bounded static source/header inventory only" or type(document["claim"]) is not str:
        raise ManifestError("manifest claim exceeds the bounded static inventory scope")

    scope = _expect_keys(
        document["scope"],
        {"edge_order", "exclusions", "external_handling", "failure_policy", "limits", "root", "root_role", "walk"},
        "scope",
    )
    if (
        scope["edge_order"] != _SCOPE_EDGE_ORDER
        or scope["external_handling"] != _SCOPE_EXTERNAL_HANDLING
        or scope["failure_policy"] != _SCOPE_FAILURE_POLICY
        or scope["root_role"] != _SCOPE_ROOT_ROLE
        or scope["walk"] != _SCOPE_WALK
        or scope["exclusions"] != list(_SCOPE_EXCLUSIONS)
        or type(scope["exclusions"]) is not list
    ):
        raise ManifestError("manifest scope statement differs from the reviewed literal-header boundary")
    limit_row = _expect_keys(scope["limits"], set(scope_limits), "scope.limits")
    if any(type(limit_row[key]) is not int or limit_row[key] != value for key, value in scope_limits.items()):
        raise ManifestError("manifest source limits differ from the reviewed bounded inventory")
    root_relative = _safe_relative_path(scope["root"], "scope.root")
    if root_relative != "src/adamas_v2.cr":
        raise ManifestError("manifest root is not the current v2 source aggregator")

    repository = _expect_keys(
        document["repository"],
        {"captured_source_bytes_revalidated", "dirty_src_paths", "head", "head_revalidated_after_scan", "root"},
        "repository",
    )
    repo_text = _string(repository["root"], "repository.root")
    if repo_text != str(root):
        raise ManifestError("manifest repository root differs from caller-bound root")
    if _digest(repository["head"], "repository.head", length=40) != expected_head:
        raise ManifestError("manifest HEAD differs from caller-bound HEAD")
    if _boolean(repository["captured_source_bytes_revalidated"], "repository.captured_source_bytes_revalidated") is not True:
        raise ManifestError("manifest did not revalidate captured source bytes")
    if _boolean(repository["head_revalidated_after_scan"], "repository.head_revalidated_after_scan") is not True:
        raise ManifestError("manifest did not revalidate HEAD after its scan")
    if type(repository["dirty_src_paths"]) is not list or repository["dirty_src_paths"]:
        raise ManifestError("manifest contains dirty production source paths")

    scanner = _expect_keys(
        document["scanner"],
        {"bytes", "functions_reused", "historical_profile_enumerator", "path", "sha256"},
        "scanner",
    )
    scanner_path = _safe_relative_path(scanner["path"], "scanner.path")
    if scanner_path != "tools/candidate/compare_source_closure.py":
        raise ManifestError("manifest scanner path is not the reviewed source scanner")
    scanner_bytes = _integer(scanner["bytes"], "scanner.bytes", minimum=1, maximum=MAX_SCANNER_BYTES)
    scanner_sha = _digest(scanner["sha256"], "scanner.sha256")
    if scanner["functions_reused"] != ["_header_requires", "_canonical_source_path"]:
        raise ManifestError("manifest scanner helper roster is not the reviewed pair")
    if type(scanner["functions_reused"]) is not list:
        raise ManifestError("manifest scanner helper roster must be an array")
    if type(scanner["historical_profile_enumerator"]) is not str:
        raise ManifestError("manifest scanner profile note must be a string")

    oracle = _expect_keys(
        document["pinned_crystal"],
        {"commit", "manifest_bytes", "manifest_path", "manifest_sha256", "source_src_root", "tree", "version"},
        "pinned_crystal",
    )
    pin_version, pin_commit, pin_tree = expected_pin
    if (
        _string(oracle["version"], "pinned_crystal.version") != pin_version
        or _digest(oracle["commit"], "pinned_crystal.commit", length=40) != pin_commit
        or _digest(oracle["tree"], "pinned_crystal.tree", length=40) != pin_tree
    ):
        raise ManifestError("manifest Crystal identity differs from caller-bound Pin")
    oracle_manifest_path = _safe_relative_path(oracle["manifest_path"], "pinned_crystal.manifest_path")
    if oracle_manifest_path != "tools/oracle/oracle-manifest.json":
        raise ManifestError("manifest oracle-manifest path is not canonical")
    oracle_manifest_bytes = _integer(oracle["manifest_bytes"], "pinned_crystal.manifest_bytes", minimum=1, maximum=MAX_ORACLE_MANIFEST_BYTES)
    oracle_manifest_sha = _digest(oracle["manifest_sha256"], "pinned_crystal.manifest_sha256")
    pin_prefix = f".cache/oracle/crystal-{pin_commit}/source/src"
    expected_pin_root = str(root / pin_prefix)
    if _string(oracle["source_src_root"], "pinned_crystal.source_src_root") != expected_pin_root:
        raise ManifestError("manifest pinned source root is not the exact local Pin source tree")

    historical = _expect_keys(
        document["historical_tool_profile"],
        {"expected_external_edges", "expected_external_names", "expected_local_edges", "expected_members", "max_source_bytes_total", "name", "status"},
        "historical_tool_profile",
    )
    for key in ("expected_external_edges", "expected_external_names", "expected_local_edges", "expected_members", "max_source_bytes_total"):
        _integer(historical[key], f"historical_tool_profile.{key}")
    if historical["name"] != "project-nominal-source-v1" or historical["status"] != "historical denominator/cap not amended by this read-only inventory":
        raise ManifestError("historical tool profile statement is malformed")

    prior_comparison = _expect_keys(
        document["comparison_to_prior_scratch"],
        {"count_deltas_current_minus_prior", "current_counts", "path_edge_level_comparison", "prior", "root_changed_since_prior"},
        "comparison_to_prior_scratch",
    )
    prior = _expect_keys(
        prior_comparison["prior"],
        {"available", "bytes", "detail_limit", "head", "head_provenance", "path", "reported_counts", "reported_root", "sha256"},
        "comparison_to_prior_scratch.prior",
    )
    if _boolean(prior["available"], "prior.available") is not True:
        raise ManifestError("prior comparison record is not available")
    _integer(prior["bytes"], "prior.bytes", minimum=1)
    _string(prior["detail_limit"], "prior.detail_limit")
    _digest(prior["head"], "prior.head", length=40)
    _string(prior["head_provenance"], "prior.head_provenance")
    _string(prior["path"], "prior.path")
    _digest(prior["sha256"], "prior.sha256")
    prior_counts = _expect_keys(
        prior["reported_counts"],
        {"external_edges", "external_names", "local_edges", "members", "source_bytes"},
        "prior.reported_counts",
    )
    for key, value in prior_counts.items():
        _integer(value, f"prior.reported_counts.{key}")
    prior_root = _expect_keys(prior["reported_root"], {"bytes", "sha256"}, "prior.reported_root")
    _integer(prior_root["bytes"], "prior.reported_root.bytes", minimum=1)
    _digest(prior_root["sha256"], "prior.reported_root.sha256")
    _string(prior_comparison["path_edge_level_comparison"], "comparison.path_edge_level_comparison")
    _boolean(prior_comparison["root_changed_since_prior"], "comparison.root_changed_since_prior")
    delta = _expect_keys(
        prior_comparison["count_deltas_current_minus_prior"],
        {"external_edges", "external_names", "local_edges", "members", "source_bytes"},
        "comparison.count_deltas_current_minus_prior",
    )
    for key, value in delta.items():
        if type(value) is not int:
            raise ManifestError(f"comparison count delta {key} must be an integer")

    counts_obj = _expect_keys(
        document["counts"],
        {"cycle_back_edges", "external_edges", "external_names", "local_edges", "members", "source_bytes", "unresolved_inputs"},
        "counts",
    )
    counts = {key: _integer(value, f"counts.{key}") for key, value in counts_obj.items()}
    current_counts = _expect_keys(
        prior_comparison["current_counts"],
        {"cycle_back_edges", "external_edges", "external_names", "local_edges", "members", "source_bytes", "unresolved_inputs"},
        "comparison.current_counts",
    )
    if {key: _integer(value, f"comparison.current_counts.{key}") for key, value in current_counts.items()} != counts:
        raise ManifestError("prior comparison current counts disagree with manifest counts")
    for key in prior_counts:
        if delta[key] != counts[key] - prior_counts[key]:
            raise ManifestError(f"prior comparison delta is inconsistent for {key}")

    if type(document["cycles"]) is not list or document["cycles"]:
        raise ManifestError("literal-header source graph contains an unsupported cycle record")
    if type(document["unresolved_inputs"]) is not list or document["unresolved_inputs"]:
        raise ManifestError("literal-header inventory has unresolved inputs")

    raw_members = document["members"]
    raw_edges = document["edges"]
    if type(raw_members) is not list or not 1 <= len(raw_members) <= member_cap:
        raise ManifestError(f"manifest member list is outside the {schema} roster size")
    if type(raw_edges) is not list or len(raw_edges) > MAX_EDGES:
        raise ManifestError("manifest edge list is outside the bounded edge size")
    member_rows: list[dict[str, Any]] = []
    member_paths: set[str] = set()
    source_total = 0
    for index, row in enumerate(raw_members):
        _expect_keys(row, {"bytes", "order", "path", "sha256"}, f"members[{index}]")
        order = _integer(row["order"], f"members[{index}].order", maximum=member_cap - 1)
        path = _safe_relative_path(row["path"], f"members[{index}].path")
        byte_count = _integer(row["bytes"], f"members[{index}].bytes", maximum=MAX_SOURCE_BYTES_EACH)
        digest = _digest(row["sha256"], f"members[{index}].sha256")
        if order != index or not path.startswith("src/") or not path.endswith(".cr"):
            raise ManifestError(f"members[{index}] has invalid order or source path")
        if path in member_paths:
            raise ManifestError(f"duplicate source member: {path}")
        member_paths.add(path)
        source_total += byte_count
        if source_total > MAX_SOURCE_BYTES_TOTAL:
            raise ManifestError("manifest member bytes exceed total source cap")
        member_rows.append({"order": order, "path": path, "bytes": byte_count, "sha256": digest})
    if member_rows[0]["path"] != root_relative:
        raise ManifestError("first source member is not the manifest root")

    edge_rows: list[dict[str, Any]] = []
    for index, row in enumerate(raw_edges):
        if type(row) is not dict:
            raise ManifestError(f"edges[{index}] must be an object")
        classification = row.get("classification")
        if classification == "local":
            _expect_keys(row, {"classification", "line", "literal", "ordinal", "owner", "target", "walk_order"}, f"edges[{index}]")
        elif classification == "external":
            _expect_keys(row, {"classification", "line", "literal", "ordinal", "owner", "pinned_source", "resolution_status", "walk_order"}, f"edges[{index}]")
            pinned_row = _expect_keys(row["pinned_source"], {"bytes", "path", "resolution_basis", "sha256"}, f"edges[{index}].pinned_source")
            _integer(pinned_row["bytes"], f"edges[{index}].pinned_source.bytes", maximum=MAX_PINNED_SOURCE_BYTES)
            _safe_relative_path(pinned_row["path"], f"edges[{index}].pinned_source.path")
            _string(pinned_row["resolution_basis"], f"edges[{index}].pinned_source.resolution_basis")
            _digest(pinned_row["sha256"], f"edges[{index}].pinned_source.sha256")
            if row["resolution_status"] != _RESOLUTION_STATUS or type(row["resolution_status"]) is not str:
                raise ManifestError(f"edges[{index}] has unknown external resolution status")
        else:
            raise ManifestError(f"edges[{index}] classification is unsupported")
        walk_order = _integer(row["walk_order"], f"edges[{index}].walk_order", maximum=MAX_EDGES - 1)
        line = _integer(row["line"], f"edges[{index}].line", minimum=1)
        ordinal = _integer(row["ordinal"], f"edges[{index}].ordinal", maximum=MAX_EDGES - 1)
        owner = _safe_relative_path(row["owner"], f"edges[{index}].owner")
        literal = _string(row["literal"], f"edges[{index}].literal")
        if walk_order != index or owner not in member_paths:
            raise ManifestError(f"edges[{index}] has invalid global order or owner")
        edge_copy: dict[str, Any] = {
            "classification": classification,
            "line": line,
            "literal": literal,
            "ordinal": ordinal,
            "owner": owner,
        }
        if classification == "local":
            edge_copy["target"] = _safe_relative_path(row["target"], f"edges[{index}].target")
        else:
            pinned_row = row["pinned_source"]
            edge_copy["pinned_source"] = {
                "bytes": pinned_row["bytes"],
                "path": pinned_row["path"],
                "resolution_basis": pinned_row["resolution_basis"],
                "sha256": pinned_row["sha256"],
            }
            edge_copy["resolution_status"] = row["resolution_status"]
        edge_copy["walk_order"] = walk_order
        edge_rows.append(edge_copy)

    if counts["members"] != len(member_rows) or counts["source_bytes"] != source_total or counts["unresolved_inputs"] != 0 or counts["cycle_back_edges"] != 0:
        raise ManifestError("manifest member/source/unsupported-edge counts are inconsistent")
    if sum(row["classification"] == "local" for row in edge_rows) != counts["local_edges"]:
        raise ManifestError("manifest local edge count is inconsistent")
    if sum(row["classification"] == "external" for row in edge_rows) != counts["external_edges"]:
        raise ManifestError("manifest external edge count is inconsistent")
    external_names = {row["literal"] for row in edge_rows if row["classification"] == "external"}
    if len(external_names) != counts["external_names"] or len(edge_rows) != counts["local_edges"] + counts["external_edges"]:
        raise ManifestError("manifest edge denominator or external name count is inconsistent")

    fingerprint = [
        _InputFingerprint(scanner_path, scanner_bytes, scanner_sha, MAX_SCANNER_BYTES),
        _InputFingerprint(oracle_manifest_path, oracle_manifest_bytes, oracle_manifest_sha, MAX_ORACLE_MANIFEST_BYTES),
    ]
    return (
        schema,
        member_cap,
        root_relative,
        pin_prefix,
        scanner_path,
        oracle_manifest_path,
        member_rows,
        edge_rows,
        counts,
        scanner_sha,
        oracle_manifest_sha,
        fingerprint,
    )

def _verify_prior_delta(document: dict[str, Any], counts: dict[str, int]) -> None:
    prior_counts = document["comparison_to_prior_scratch"]["prior"]["reported_counts"]
    delta = document["comparison_to_prior_scratch"]["count_deltas_current_minus_prior"]
    for key in ("external_edges", "external_names", "local_edges", "members", "source_bytes"):
        if delta[key] != counts[key] - prior_counts[key]:
            raise ManifestError(f"prior comparison delta is inconsistent for {key}")
