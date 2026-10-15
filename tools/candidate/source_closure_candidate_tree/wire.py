"""Strict, bounded validation for candidate per-member wire artifacts.

This module checks the closed transport schema, source/revision/arena labels,
range bounds, allocation refs, reachability, one-parent topology, containment,
and bounded source-authenticated MethodKeywordSeparator, ProcLiteral-family,
Break/Next, V5 TypeAlias, and ordinary left-shift wire shapes. These checks cover their closed
transport topology and source corridors; they do not re-run parser ownership
semantics, type checking, normalization, or AST parity.
"""
from __future__ import annotations

import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import stat
import sys
from typing import Any


WIRE_SCHEMA = "adamas-v2-candidate-syntax-graph/v4"
WIRE_SCHEMA_V5 = "adamas-v2-candidate-syntax-graph/v5"
RUN_SCHEMA = "adamas-v2-candidate-syntax-run/v1"
RUN_SCHEMA_V5 = "adamas-v2-candidate-syntax-run/v2"
VIEW_SCHEMA = "adamas-v2-verified-source-closure-view/v1"
VIEW_SCHEMA_V5 = "adamas-v2-verified-source-closure-view/v2"
CANDIDATE_SCHEMA_ID_V4 = WIRE_SCHEMA
CANDIDATE_SCHEMA_ID_V5 = WIRE_SCHEMA_V5
# These unbound epoch identities are finalized only after the mapped frontend
# source roster and successor map are frozen together.
BEGIN_RESCUE_SUCCESSOR_RAW_SCHEMA_SHA256: str | None = "a8c5077e75af68fad3f20561711025d40e8b12b1c2e4092fa816ad7c01b02fdb"
BEGIN_RESCUE_SUCCESSOR_CANONICAL_SCHEMA_SHA256: str | None = "8970ea20543536788d57e89adc0198b7fe896130b8a4bb19cee98ae134148541"
BEGIN_RESCUE_LEGACY_RAW_SCHEMA_SHA256 = "c29d791c5c57033801a3062f800b4f1a1e2f826c4e8ecd11358360851bf2067c"
BEGIN_RESCUE_LEGACY_CANONICAL_SCHEMA_SHA256 = "6563afcc75304dd810b90035c4a51eac36a4c45c0992af05ca331f67d734c61a"
BEGIN_RESCUE_GUARD_MESSAGE = "Begin/Rescue transport is guard-only in this V5 wire profile"
EXCLUSIVE_INDEX_RANGE_SUCCESSOR_RAW_SCHEMA_SHA256: str | None = "a8c5077e75af68fad3f20561711025d40e8b12b1c2e4092fa816ad7c01b02fdb"
EXCLUSIVE_INDEX_RANGE_SUCCESSOR_CANONICAL_SCHEMA_SHA256: str | None = "8970ea20543536788d57e89adc0198b7fe896130b8a4bb19cee98ae134148541"
EXCLUSIVE_INDEX_RANGE_GUARD_MESSAGE = "RangeLiteral transport is guard-only in this V5 wire profile"
TUPLE_LITERAL_SUCCESSOR_RAW_SCHEMA_SHA256: str | None = "1c65fd0292f09014f6f25e6591e3b725800b0bb1dd4cd495ab0ffa8620140578"
TUPLE_LITERAL_SUCCESSOR_CANONICAL_SCHEMA_SHA256: str | None = "15caf0bb82c188e629f8e3c432a3984580206e8149e0a9b6df8179a32e4f5e9b"
TUPLE_LITERAL_GUARD_MESSAGE = "TupleLiteral transport requires the exact tuple-full-ast-v1 successor map"
MAX_JSON_DEPTH = 64
MAX_VIEW_BYTES = 128 * 1024
MAX_MEMBERS = 256
MAX_STATIC_V1_MEMBERS = 128
STATIC_SCHEMA_V1 = "adamas-v2-static-literal-local-require-closure/v1"
STATIC_SCHEMA_V2 = "adamas-v2-static-literal-local-require-closure/v2"
MAX_SOURCE_BYTES_EACH = 64 * 1024
MAX_SOURCE_BYTES_TOTAL = 2 * 1024 * 1024
MAX_ARTIFACT_BYTES_EACH = 16 * 1024 * 1024
MAX_ARTIFACT_BYTES_TOTAL = 256 * 1024 * 1024
MAX_RUN_INDEX_BYTES = 128 * 1024
MAX_NODES = 100_000
HEX_64 = re.compile(r"[0-9a-f]{64}\Z")
HEX_40 = re.compile(r"[0-9a-f]{40}\Z")
DECIMAL = re.compile(r"(?:0|-[1-9][0-9]*|[1-9][0-9]*)\Z")


class CandidateWireError(ValueError):
    """An artifact violates its schema, binding, topology, or hard cap."""


def _candidate_contract(candidate_schema_id: str) -> tuple[int, str, str, str]:
    if type(candidate_schema_id) is not str:
        raise CandidateWireError("candidate schema selector must be exact text")
    if candidate_schema_id == CANDIDATE_SCHEMA_ID_V4:
        return 4, WIRE_SCHEMA, VIEW_SCHEMA, RUN_SCHEMA
    if candidate_schema_id == CANDIDATE_SCHEMA_ID_V5:
        return 5, WIRE_SCHEMA_V5, VIEW_SCHEMA_V5, RUN_SCHEMA_V5
    raise CandidateWireError("candidate schema selector is unsupported")


def _candidate_schema_map(schema: Any, candidate_schema_id: str) -> tuple[int, str, str, str]:
    contract = _candidate_contract(candidate_schema_id)
    version = contract[0]
    if (
        type(schema) is not dict
        or type(schema.get("schema_id")) is not str
        or schema.get("schema_id") != candidate_schema_id
        or type(schema.get("version")) is not int
        or schema.get("version") != version
    ):
        raise CandidateWireError("candidate schema map differs from the caller-selected identity")
    return contract


def sha256(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def canonical_json(value: Any) -> bytes:
    try:
        return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    except (TypeError, ValueError, UnicodeEncodeError) as exc:
        raise CandidateWireError(f"value cannot be represented by the closed canonical JSON wire: {exc}") from exc


def _scan_depth(raw: bytes, label: str) -> None:
    depth = 0
    in_string = False
    escaped = False
    for byte in raw:
        if in_string:
            if escaped:
                escaped = False
            elif byte == 0x5C:
                escaped = True
            elif byte == 0x22:
                in_string = False
        elif byte == 0x22:
            in_string = True
        elif byte in (0x7B, 0x5B):
            depth += 1
            if depth > MAX_JSON_DEPTH:
                raise CandidateWireError(f"{label} exceeds JSON depth {MAX_JSON_DEPTH}")
        elif byte in (0x7D, 0x5D):
            depth -= 1
            if depth < 0:
                raise CandidateWireError(f"{label} has unbalanced JSON containers")
    if in_string or depth != 0:
        raise CandidateWireError(f"{label} has incomplete JSON text")


def _pairs(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise CandidateWireError(f"duplicate JSON object key: {key}")
        result[key] = value
    return result


def parse_json(raw: bytes, *, cap: int, label: str) -> Any:
    if type(raw) is not bytes or len(raw) > cap:
        raise CandidateWireError(f"{label} exceeds its {cap} byte cap")
    _scan_depth(raw, label)
    try:
        return json.loads(
            raw.decode("utf-8", "strict"),
            object_pairs_hook=_pairs,
            parse_constant=lambda value: (_ for _ in ()).throw(CandidateWireError(f"invalid JSON constant {value}")),
        )
    except CandidateWireError:
        raise
    except (UnicodeDecodeError, json.JSONDecodeError, RecursionError, ValueError) as exc:
        raise CandidateWireError(f"{label} is not strict UTF-8 JSON: {exc}") from exc


def _object(value: Any, keys: set[str], label: str) -> dict[str, Any]:
    if type(value) is not dict or set(value) != keys:
        missing = sorted(keys - set(value) if type(value) is dict else keys)
        extra = sorted(set(value) - keys) if type(value) is dict else []
        raise CandidateWireError(f"{label} fields differ (missing={missing}, extra={extra})")
    return value


def _text(value: Any, label: str, *, empty: bool = False) -> str:
    if type(value) is not str or (not empty and not value):
        raise CandidateWireError(f"{label} must be a {'possibly empty ' if empty else 'non-empty '}string")
    try:
        value.encode("utf-8", "strict")
    except UnicodeEncodeError as exc:
        raise CandidateWireError(f"{label} contains an invalid Unicode scalar") from exc
    return value


def _integer(value: Any, label: str, minimum: int, maximum: int) -> int:
    if type(value) is not int or value < minimum or value > maximum:
        raise CandidateWireError(f"{label} is outside [{minimum}, {maximum}]")
    return value


def _digest(value: Any, label: str, length: int = 64) -> str:
    pattern = HEX_64 if length == 64 else HEX_40
    if type(value) is not str or pattern.fullmatch(value) is None:
        raise CandidateWireError(f"{label} is not a lowercase digest")
    return value


def _safe_path(value: Any, label: str) -> str:
    text = _text(value, label)
    if text.startswith("/") or "\\" in text or "\x00" in text or any(part in ("", ".", "..") for part in text.split("/")):
        raise CandidateWireError(f"{label} is not a normalized relative path")
    return text


def _validate_pin(value: Any, expected: dict[str, str] | None = None) -> dict[str, str]:
    pin = _object(value, {"version", "commit", "tree"}, "Pin identity")
    result = {
        "version": _text(pin["version"], "Pin version"),
        "commit": _digest(pin["commit"], "Pin commit", 40),
        "tree": _digest(pin["tree"], "Pin tree", 40),
    }
    if expected is not None and result != expected:
        raise CandidateWireError("Pin identity differs from caller-bound values")
    return result


def _capture_identity(value: Any, *, manifest_sha256: str, closure_sha256: str, head: str,
                      pin: dict[str, str], schema_sha256: str,
                      candidate_schema_id: str = CANDIDATE_SCHEMA_ID_V4) -> dict[str, Any]:
    version, _, _, _ = _candidate_contract(candidate_schema_id)
    keys = {"manifest_sha256", "closure_sha256", "head", "pin", "schema_sha256"}
    if candidate_schema_id == CANDIDATE_SCHEMA_ID_V5:
        keys |= {"candidate_schema_id", "candidate_schema_version"}
    capture = _object(value, keys, "capture identity")
    if candidate_schema_id == CANDIDATE_SCHEMA_ID_V5 and (
        type(capture["candidate_schema_id"]) is not str
        or capture["candidate_schema_id"] != candidate_schema_id
        or type(capture["candidate_schema_version"]) is not int
        or capture["candidate_schema_version"] != version
    ):
        raise CandidateWireError("capture candidate schema identity differs from the caller-selected route")
    if _digest(capture["manifest_sha256"], "capture manifest digest") != manifest_sha256:
        raise CandidateWireError("capture manifest digest differs from caller-bound input")
    if _digest(capture["closure_sha256"], "capture closure digest") != closure_sha256:
        raise CandidateWireError("capture closure digest differs from caller-bound input")
    if _digest(capture["head"], "capture HEAD", 40) != head:
        raise CandidateWireError("capture HEAD differs from caller-bound input")
    if _digest(capture["schema_sha256"], "capture schema-map digest") != schema_sha256:
        raise CandidateWireError("capture schema-map digest differs from caller-bound input")
    _validate_pin(capture["pin"], pin)
    return capture


def _validate_expected_capture(value: Any, *, candidate_schema_id: str) -> dict[str, Any]:
    """Validate the caller's complete expected capture identity for one route."""
    _candidate_contract(candidate_schema_id)
    keys = {"manifest_sha256", "closure_sha256", "head", "pin", "schema_sha256"}
    if candidate_schema_id == CANDIDATE_SCHEMA_ID_V5:
        keys |= {"candidate_schema_id", "candidate_schema_version"}
    capture = _object(value, keys, "caller-bound capture identity")
    pin = _validate_pin(capture["pin"])
    return _capture_identity(
        capture,
        manifest_sha256=capture["manifest_sha256"],
        closure_sha256=capture["closure_sha256"],
        head=capture["head"],
        pin=pin,
        schema_sha256=capture["schema_sha256"],
        candidate_schema_id=candidate_schema_id,
    )


def validate_verified_view(raw: bytes, *, expected_sha256: str, expected_manifest_sha256: str,
                           expected_closure_sha256: str, expected_head: str,
                           expected_pin: dict[str, str], expected_schema_sha256: str,
                           candidate_schema_id: str = CANDIDATE_SCHEMA_ID_V4) -> dict[str, Any]:
    """Validate the sealed handoff emitted by the manifest verifier helper."""
    if sha256(raw) != expected_sha256:
        raise CandidateWireError("verified source view bytes differ from caller-bound digest")
    wrapper = parse_json(raw, cap=MAX_VIEW_BYTES, label="verified source view")
    _, _, selected_view_schema, _ = _candidate_contract(candidate_schema_id)
    wrapper_keys = {
        "schema", "manifest_sha256", "closure_sha256", "head", "pin", "schema_sha256",
        "source_unit_key_policy", "view",
    }
    if candidate_schema_id == CANDIDATE_SCHEMA_ID_V5:
        wrapper_keys |= {"candidate_schema_id", "candidate_schema_version"}
    wrapper = _object(wrapper, wrapper_keys, "verified source view")
    if wrapper["schema"] != selected_view_schema:
        raise CandidateWireError("verified source view schema is unsupported")
    if candidate_schema_id == CANDIDATE_SCHEMA_ID_V5 and (
        type(wrapper["candidate_schema_id"]) is not str
        or wrapper["candidate_schema_id"] != candidate_schema_id
        or type(wrapper["candidate_schema_version"]) is not int
        or wrapper["candidate_schema_version"] != 5
    ):
        raise CandidateWireError("verified view candidate schema identity differs from the caller-selected route")
    capture_fields = ("manifest_sha256", "closure_sha256", "head", "pin", "schema_sha256")
    capture_value = {key: wrapper[key] for key in capture_fields}
    if candidate_schema_id == CANDIDATE_SCHEMA_ID_V5:
        capture_value.update({
            "candidate_schema_id": wrapper["candidate_schema_id"],
            "candidate_schema_version": wrapper["candidate_schema_version"],
        })
    capture = _capture_identity(
        capture_value,
        manifest_sha256=expected_manifest_sha256,
        closure_sha256=expected_closure_sha256,
        head=expected_head,
        pin=expected_pin,
        schema_sha256=expected_schema_sha256,
        candidate_schema_id=candidate_schema_id,
    )
    policy = _object(wrapper["source_unit_key_policy"], {
        "workspace_id", "uri_template", "resolution_root_template", "envelope_fields",
    }, "SourceUnitKey derivation policy")
    if policy != {
        "workspace_id": "adamas-v2-source-closure",
        "uri_template": "source-closure://{manifest_sha256}/{member_path}",
        "resolution_root_template": "closure:{closure_sha256}",
        "envelope_fields": ["workspace_id", "uri", "resolution_root_id"],
    }:
        raise CandidateWireError("SourceUnitKey derivation policy is not the reviewed explicit policy")
    view = _object(wrapper["view"], {
        "schema", "root", "head", "pin", "members", "edges", "counts", "closure_sha256", "manifest_sha256",
    }, "verified view payload")
    if view["schema"] == STATIC_SCHEMA_V1:
        member_cap = MAX_STATIC_V1_MEMBERS
    elif view["schema"] == STATIC_SCHEMA_V2:
        member_cap = MAX_MEMBERS
    else:
        raise CandidateWireError("verified manifest schema is unsupported")
    if view["head"] != capture["head"] or view["pin"] != capture["pin"]:
        raise CandidateWireError("verified view identity differs from its wrapper")
    if view["manifest_sha256"] != capture["manifest_sha256"] or view["closure_sha256"] != capture["closure_sha256"]:
        raise CandidateWireError("verified view digests differ from their wrapper")
    if _safe_path(view["root"], "verified root") != "src/adamas_v2.cr":
        raise CandidateWireError("verified view root is not the current aggregator")
    members = view["members"]
    counts = view["counts"]
    if type(members) is not list or not 1 <= len(members) <= member_cap:
        raise CandidateWireError("verified member roster exceeds its profile bound")
    counts = _object(counts, {
        "cycle_back_edges", "external_edges", "external_names", "local_edges", "members", "source_bytes", "unresolved_inputs",
    }, "verified counts")
    validated_counts = {key: _integer(value, f"verified counts.{key}", 0, 2_147_483_647) for key, value in counts.items()}
    if validated_counts["cycle_back_edges"] != 0 or validated_counts["unresolved_inputs"] != 0:
        raise CandidateWireError("verified closure contains cycles or unresolved source edges")
    if _integer(counts["members"], "verified member count", 1, member_cap) != len(members):
        raise CandidateWireError("verified member count disagrees with roster")
    total_source = 0
    paths: set[str] = set()
    validated_members: list[dict[str, Any]] = []
    for index, row in enumerate(members):
        row = _object(row, {"order", "path", "bytes", "sha256"}, f"verified member[{index}]")
        if _integer(row["order"], f"member[{index}].order", 0, member_cap - 1) != index:
            raise CandidateWireError("verified member order is not contiguous")
        path = _safe_path(row["path"], f"member[{index}].path")
        if not path.startswith("src/") or not path.endswith(".cr") or path in paths:
            raise CandidateWireError("verified member path is invalid or duplicated")
        paths.add(path)
        size = _integer(row["bytes"], f"member[{index}].bytes", 0, MAX_SOURCE_BYTES_EACH)
        digest = _digest(row["sha256"], f"member[{index}].sha256")
        total_source += size
        if total_source > MAX_SOURCE_BYTES_TOTAL:
            raise CandidateWireError("verified member sources exceed the total source cap")
        validated_members.append({"order": index, "path": path, "bytes": size, "sha256": digest})
    if members[0]["path"] != view["root"] or total_source != validated_counts["source_bytes"]:
        raise CandidateWireError("verified member root or byte count disagrees with manifest")
    edges = view["edges"]
    if type(edges) is not list or len(edges) > 2048:
        raise CandidateWireError("verified edge roster is not an array within its bound")
    member_paths = {row["path"] for row in validated_members}
    ordinal_by_owner: dict[str, int] = {}
    validated_edges: list[dict[str, Any]] = []
    local = 0
    external = 0
    external_names: set[str] = set()
    for index, edge in enumerate(edges):
        if type(edge) is not dict:
            raise CandidateWireError(f"verified edge[{index}] is not an object")
        classification = edge.get("classification")
        if classification == "local":
            edge = _object(edge, {"classification", "line", "literal", "ordinal", "owner", "target", "walk_order"}, f"verified edge[{index}]")
            target = _safe_path(edge["target"], f"verified edge[{index}].target")
            if target not in member_paths:
                raise CandidateWireError(f"verified local edge[{index}] targets a member outside the roster")
            normalized = {"classification": "local", "line": _integer(edge["line"], f"edge[{index}].line", 1, 2_147_483_647),
                          "literal": _text(edge["literal"], f"edge[{index}].literal"),
                          "ordinal": _integer(edge["ordinal"], f"edge[{index}].ordinal", 0, 2047),
                          "owner": _safe_path(edge["owner"], f"edge[{index}].owner"), "target": target,
                          "walk_order": _integer(edge["walk_order"], f"edge[{index}].walk_order", 0, 2047)}
            local += 1
        elif classification == "external":
            edge = _object(edge, {"classification", "line", "literal", "ordinal", "owner", "pinned_source", "resolution_status", "walk_order"}, f"verified edge[{index}]")
            pinned = _object(edge["pinned_source"], {"bytes", "path", "resolution_basis", "sha256"}, f"verified edge[{index}].pinned_source")
            literal = _text(edge["literal"], f"verified edge[{index}].literal")
            if edge["resolution_status"] != "pinned_crystal_stdlib":
                raise CandidateWireError(f"verified external edge[{index}] has an unknown resolution status")
            pinned_bytes = _integer(pinned["bytes"], f"edge[{index}].pinned_source.bytes", 0, 64 * 1024)
            pinned_path = _safe_path(pinned["path"], f"edge[{index}].pinned_source.path")
            if pinned_path != f"{literal}.cr" or pinned["resolution_basis"] != "exact literal path under pinned Crystal source/src with .cr suffix":
                raise CandidateWireError(f"verified external edge[{index}] has an inconsistent Pin path")
            pinned_sha = _digest(pinned["sha256"], f"edge[{index}].pinned_source.sha256")
            normalized = {"classification": "external", "line": _integer(edge["line"], f"edge[{index}].line", 1, 2_147_483_647),
                          "literal": literal,
                          "ordinal": _integer(edge["ordinal"], f"edge[{index}].ordinal", 0, 2047),
                          "owner": _safe_path(edge["owner"], f"edge[{index}].owner"),
                          "pinned_source": {"bytes": pinned_bytes, "path": pinned_path,
                                            "resolution_basis": pinned["resolution_basis"], "sha256": pinned_sha},
                          "resolution_status": "pinned_crystal_stdlib",
                          "walk_order": _integer(edge["walk_order"], f"edge[{index}].walk_order", 0, 2047)}
            external += 1
            external_names.add(literal)
        else:
            raise CandidateWireError(f"verified edge[{index}] has unknown classification")
        if normalized["walk_order"] != index or normalized["owner"] not in member_paths:
            raise CandidateWireError(f"verified edge[{index}] has invalid order or owner")
        expected_ordinal = ordinal_by_owner.get(normalized["owner"], 0)
        if normalized["ordinal"] != expected_ordinal:
            raise CandidateWireError(f"verified edge[{index}] owner-local ordinal is not contiguous")
        ordinal_by_owner[normalized["owner"]] = expected_ordinal + 1
        validated_edges.append(normalized)
    if local != validated_counts["local_edges"] or external != validated_counts["external_edges"] or len(external_names) != validated_counts["external_names"] or local + external != len(edges):
        raise CandidateWireError("verified edge roster disagrees with manifest counts")
    closure_record = {"root": view["root"], "members": validated_members, "edges": validated_edges,
                      "counts": validated_counts}
    if sha256(canonical_json(closure_record)) != capture["closure_sha256"]:
        raise CandidateWireError("verified view graph does not reproduce the caller-bound closure digest")
    return wrapper


def _validate_range(value: Any, *, source_bytes: bytes, revision_ref: str, typed: bool, label: str) -> dict[str, Any]:
    keys = {"revision_ref", "start_byte", "end_byte"}
    if typed:
        keys.add("type")
    item = _object(value, keys, label)
    if item["revision_ref"] != revision_ref:
        raise CandidateWireError(f"{label} references a foreign revision")
    if typed:
        if type(item["type"]) is not str or item["type"] not in {"SourceSpan", "RawByteRange"}:
            raise CandidateWireError(f"{label} has an unknown range type")
    start = _integer(item["start_byte"], f"{label}.start_byte", 0, len(source_bytes))
    end = _integer(item["end_byte"], f"{label}.end_byte", start, len(source_bytes))
    if (not typed or item["type"] == "SourceSpan") and (
        not _utf8_boundary(source_bytes, start) or not _utf8_boundary(source_bytes, end)
    ):
        raise CandidateWireError(f"{label} splits a UTF-8 scalar in its authenticated source bytes")
    return item


def _utf8_boundary(source_bytes: bytes, offset: int) -> bool:
    return offset == 0 or offset == len(source_bytes) or (source_bytes[offset] & 0xC0) != 0x80


def _validate_ref(value: Any, *, arena_ref: str, node_count: int, parent_slot: int | None, label: str) -> int:
    ref = _object(value, {"arena_ref", "slot"}, label)
    if ref["arena_ref"] != arena_ref:
        raise CandidateWireError(f"{label} belongs to a foreign arena")
    slot = _integer(ref["slot"], f"{label}.slot", 0, max(0, node_count - 1))
    if parent_slot is not None and slot >= parent_slot:
        raise CandidateWireError(f"{label} does not point to an earlier allocation")
    return slot


def _validate_integer_literal(value: Any, kinds: set[str], label: str) -> None:
    payload = _object(value, {"kind", "raw_spelling", "value"}, label)
    if type(payload["kind"]) is not str or payload["kind"] not in kinds:
        raise CandidateWireError(f"{label}.kind is unknown")
    _text(payload["raw_spelling"], f"{label}.raw_spelling")
    numeric = _object(payload["value"], {"type", "decimal"}, f"{label}.value")
    number_type = _text(numeric["type"], f"{label}.value.type")
    decimal = _text(numeric["decimal"], f"{label}.value.decimal")
    if DECIMAL.fullmatch(decimal) is None:
        raise CandidateWireError(f"{label}.value.decimal is not an exact base-10 integer")
    integer = int(decimal, 10)
    if number_type == "Int64":
        if not -(1 << 63) <= integer <= (1 << 63) - 1:
            raise CandidateWireError(f"{label}.value exceeds Int64")
    elif number_type == "UInt64":
        if not 0 <= integer <= (1 << 64) - 1:
            raise CandidateWireError(f"{label}.value exceeds UInt64")
    else:
        raise CandidateWireError(f"{label}.value has unknown integer type")
    if payload["kind"] in {"Decimal", "HexUInt8"} and number_type != "Int64":
        raise CandidateWireError(f"{label} {payload['kind']} payload must retain Int64 type")
    if payload["kind"] == "DecimalUInt64" and number_type != "UInt64":
        raise CandidateWireError(f"{label} DecimalUInt64 payload must retain UInt64 type")
    if payload["kind"] == "HexUInt8" and not 0 <= integer <= 255:
        raise CandidateWireError(f"{label} HexUInt8 exceeds its value domain")


def _begin_rescue_helper():
    module_name = "_adamas_candidate_begin_rescue_wire"
    module = sys.modules.get(module_name)
    if module is None:
        helper_path = Path(__file__).with_name("begin_rescue_wire.py")
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise CandidateWireError("The fixed Begin/Rescue source validator cannot be loaded")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except BaseException:
            sys.modules.pop(module_name, None)
            raise
    return module


def _exclusive_index_range_helper():
    module_name = "_adamas_candidate_exclusive_index_range_wire"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    try:
        helper_path = Path(__file__).with_name("exclusive_index_range_wire.py")
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise CandidateWireError("The fixed exclusive-index-range wire validator cannot be loaded")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(module_name, None)
        raise
    if not callable(getattr(module, "validate_exclusive_index_range_wire", None)):
        sys.modules.pop(module_name, None)
        raise CandidateWireError("The fixed exclusive-index-range wire validator has no entry point")
    return module


def _tuple_literal_projection_helper():
    module_name = "_adamas_candidate_tuple_literal_projection"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    try:
        helper_path = Path(__file__).parents[1] / "tuple_literal_projection.py"
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise CandidateWireError("The fixed TupleLiteral source validator cannot be loaded")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(module_name, None)
        raise
    if not callable(getattr(module, "validate_wire_tuple_literals", None)):
        sys.modules.pop(module_name, None)
        raise CandidateWireError("The fixed TupleLiteral source validator has no entry point")
    return module


def _validate_tree(value: Any, *, source_bytes: bytes, schema: dict[str, Any],
                   candidate_schema_id: str = CANDIDATE_SCHEMA_ID_V4,
                   verified_schema_sha256: str | None = None,
                   capture_schema_sha256: str | None = None) -> None:
    tree = _object(value, {"revision_ref", "arena_ref", "root", "allocated_node_count", "nodes"}, "tree")
    revision_ref = _text(tree["revision_ref"], "tree revision ref")
    arena_ref = _text(tree["arena_ref"], "tree arena ref")
    if revision_ref != "r0" or arena_ref != "a0":
        raise CandidateWireError("tree transport refs must be row-local r0/a0 labels")
    nodes = tree["nodes"]
    if type(nodes) is not list or not 1 <= len(nodes) <= MAX_NODES:
        raise CandidateWireError("tree node table is outside its bound")
    if _integer(tree["allocated_node_count"], "tree allocated node count", 1, MAX_NODES) != len(nodes):
        raise CandidateWireError("tree node table differs from its allocated node count")
    root_slot = _validate_ref(tree["root"], arena_ref=arena_ref, node_count=len(nodes), parent_slot=None, label="tree root")
    if root_slot != len(nodes) - 1:
        raise CandidateWireError("tree root is not the final allocation")
    try:
        begin_helper = _begin_rescue_helper()
        begin_inventory = begin_helper.inventory_begin_rescue_source(source_bytes)
    except CandidateWireError:
        raise
    except Exception as exc:
        raise CandidateWireError(f"Begin source inventory is invalid: {exc}") from exc
    family_kinds = {"BeginRescue", "RescueArm", "RescueTypeList"}
    has_family_tag = any(type(node) is dict and node.get("kind") in family_kinds for node in nodes)
    has_begin_source = bool(begin_inventory.get("begin_spans"))
    has_begin_rescue = has_family_tag or has_begin_source
    if has_begin_rescue:
        active_authenticated = (
            candidate_schema_id == CANDIDATE_SCHEMA_ID_V5
            and type(BEGIN_RESCUE_SUCCESSOR_RAW_SCHEMA_SHA256) is str
            and type(BEGIN_RESCUE_SUCCESSOR_CANONICAL_SCHEMA_SHA256) is str
            and verified_schema_sha256 == BEGIN_RESCUE_SUCCESSOR_RAW_SCHEMA_SHA256
            and capture_schema_sha256 == BEGIN_RESCUE_SUCCESSOR_RAW_SCHEMA_SHA256
        )
        if active_authenticated:
            try:
                active_authenticated = (
                    sha256(canonical_json(schema))
                    == BEGIN_RESCUE_SUCCESSOR_CANONICAL_SCHEMA_SHA256
                )
            except CandidateWireError:
                active_authenticated = False
        legacy_authenticated = (
            candidate_schema_id == CANDIDATE_SCHEMA_ID_V5
            and verified_schema_sha256 == BEGIN_RESCUE_LEGACY_RAW_SCHEMA_SHA256
            and capture_schema_sha256 == BEGIN_RESCUE_LEGACY_RAW_SCHEMA_SHA256
        )
        if legacy_authenticated:
            try:
                legacy_authenticated = (
                    sha256(canonical_json(schema))
                    == BEGIN_RESCUE_LEGACY_CANONICAL_SCHEMA_SHA256
                )
            except CandidateWireError:
                legacy_authenticated = False
        tuple_successor_authenticated = (
            candidate_schema_id == CANDIDATE_SCHEMA_ID_V5
            and verified_schema_sha256 == TUPLE_LITERAL_SUCCESSOR_RAW_SCHEMA_SHA256
            and capture_schema_sha256 == TUPLE_LITERAL_SUCCESSOR_RAW_SCHEMA_SHA256
        )
        if tuple_successor_authenticated:
            try:
                tuple_successor_authenticated = (
                    sha256(canonical_json(schema))
                    == TUPLE_LITERAL_SUCCESSOR_CANONICAL_SCHEMA_SHA256
                )
            except CandidateWireError:
                tuple_successor_authenticated = False
        if not (active_authenticated or legacy_authenticated or tuple_successor_authenticated):
            raise CandidateWireError(BEGIN_RESCUE_GUARD_MESSAGE)
    range_family_kinds = {"RangeLiteral"}
    has_range = any(type(node) is dict and node.get("kind") in range_family_kinds for node in nodes)
    if has_range:
        authenticated = (
            candidate_schema_id == CANDIDATE_SCHEMA_ID_V5
            and type(EXCLUSIVE_INDEX_RANGE_SUCCESSOR_RAW_SCHEMA_SHA256) is str
            and type(EXCLUSIVE_INDEX_RANGE_SUCCESSOR_CANONICAL_SCHEMA_SHA256) is str
            and verified_schema_sha256 == EXCLUSIVE_INDEX_RANGE_SUCCESSOR_RAW_SCHEMA_SHA256
            and capture_schema_sha256 == EXCLUSIVE_INDEX_RANGE_SUCCESSOR_RAW_SCHEMA_SHA256
        )
        if authenticated:
            try:
                authenticated = (
                    sha256(canonical_json(schema))
                    == EXCLUSIVE_INDEX_RANGE_SUCCESSOR_CANONICAL_SCHEMA_SHA256
                )
            except CandidateWireError:
                authenticated = False
        tuple_successor_authenticated = (
            candidate_schema_id == CANDIDATE_SCHEMA_ID_V5
            and verified_schema_sha256 == TUPLE_LITERAL_SUCCESSOR_RAW_SCHEMA_SHA256
            and capture_schema_sha256 == TUPLE_LITERAL_SUCCESSOR_RAW_SCHEMA_SHA256
        )
        if tuple_successor_authenticated:
            try:
                tuple_successor_authenticated = (
                    sha256(canonical_json(schema))
                    == TUPLE_LITERAL_SUCCESSOR_CANONICAL_SCHEMA_SHA256
                )
            except CandidateWireError:
                tuple_successor_authenticated = False
        if not (authenticated or tuple_successor_authenticated):
            raise CandidateWireError(EXCLUSIVE_INDEX_RANGE_GUARD_MESSAGE)
    tuple_family_kinds = {"TupleLiteral"}
    has_tuple_literal = any(type(node) is dict and node.get("kind") in tuple_family_kinds for node in nodes)
    if has_tuple_literal:
        authenticated = (
            candidate_schema_id == CANDIDATE_SCHEMA_ID_V5
            and verified_schema_sha256 == TUPLE_LITERAL_SUCCESSOR_RAW_SCHEMA_SHA256
            and capture_schema_sha256 == TUPLE_LITERAL_SUCCESSOR_RAW_SCHEMA_SHA256
        )
        if authenticated:
            try:
                authenticated = (
                    sha256(canonical_json(schema))
                    == TUPLE_LITERAL_SUCCESSOR_CANONICAL_SCHEMA_SHA256
                )
            except CandidateWireError:
                authenticated = False
        if not authenticated:
            raise CandidateWireError(TUPLE_LITERAL_GUARD_MESSAGE)
    kinds = set(schema["enum_domains"]["SyntaxNodeKind"])
    call_forms = set(schema["enum_domains"]["CallForm"])
    visibility = set(schema["enum_domains"]["DeclarationVisibility"])
    literal_kinds = set(schema["enum_domains"]["IntegerLiteralKind"])
    required = {
        "ref", "kind", "span", "name", "value", "call_form", "name_span", "path_is_absolute",
        "is_struct", "is_abstract", "visibility", "end_span", "integer_literal", "header_span",
        "children", "block_parameters",
    }
    parent_count = [0] * len(nodes)
    child_slots: list[list[int]] = [[] for _ in nodes]
    spans: list[tuple[int, int]] = []
    for index, node in enumerate(nodes):
        node = _object(node, required, f"nodes[{index}]")
        if _validate_ref(node["ref"], arena_ref=arena_ref, node_count=len(nodes), parent_slot=None, label=f"nodes[{index}].ref") != index:
            raise CandidateWireError(f"nodes[{index}].ref slot differs from its allocation index")
        if type(node["kind"]) is not str or node["kind"] not in kinds:
            raise CandidateWireError(f"nodes[{index}] has an unknown SyntaxNodeKind")
        node_span = _validate_range(
            node["span"], source_bytes=source_bytes, revision_ref=revision_ref,
            typed=False, label=f"nodes[{index}].span",
        )
        spans.append((node_span["start_byte"], node_span["end_byte"]))
        if node["kind"] == "MethodKeywordSeparator":
            _validate_method_keyword_separator(node, node_span, source_bytes, f"nodes[{index}]")
        for field in ("name", "value"):
            if node[field] is not None:
                _text(node[field], f"nodes[{index}].{field}", empty=True)
        if node["call_form"] is not None and (type(node["call_form"]) is not str or node["call_form"] not in call_forms):
            raise CandidateWireError(f"nodes[{index}].call_form is unknown")
        for field in ("name_span", "end_span", "header_span"):
            if node[field] is not None:
                _validate_range(node[field], source_bytes=source_bytes, revision_ref=revision_ref, typed=False, label=f"nodes[{index}].{field}")
        for field in ("path_is_absolute", "is_struct", "is_abstract"):
            if type(node[field]) is not bool:
                raise CandidateWireError(f"nodes[{index}].{field} must be explicitly boolean")
        if node["visibility"] is not None and (type(node["visibility"]) is not str or node["visibility"] not in visibility):
            raise CandidateWireError(f"nodes[{index}].visibility is unknown")
        if node["integer_literal"] is not None:
            _validate_integer_literal(node["integer_literal"], literal_kinds, f"nodes[{index}].integer_literal")
        if type(node["children"]) is not list:
            raise CandidateWireError(f"nodes[{index}].children must be an ordered array")
        for edge_index, ref in enumerate(node["children"]):
            child = _validate_ref(ref, arena_ref=arena_ref, node_count=len(nodes), parent_slot=index, label=f"nodes[{index}].children[{edge_index}]")
            child_slots[index].append(child)
            parent_count[child] += 1
            if parent_count[child] > 1:
                raise CandidateWireError("tree node has more than one incoming child edge")
        parameters = node["block_parameters"]
        if type(parameters) is not list:
            raise CandidateWireError(f"nodes[{index}].block_parameters must be an ordered array")
        for parameter_index, parameter in enumerate(parameters):
            parameter = _object(parameter, {"name", "name_span"}, f"nodes[{index}].block_parameters[{parameter_index}]")
            _text(parameter["name"], f"nodes[{index}].block_parameters[{parameter_index}].name")
            _validate_range(parameter["name_span"], source_bytes=source_bytes, revision_ref=revision_ref, typed=False, label=f"nodes[{index}].block_parameters[{parameter_index}].name_span")

    if parent_count[root_slot] != 0:
        raise CandidateWireError("tree root has an incoming edge")
    if any(parent_count[index] != 1 for index in range(len(nodes)) if index != root_slot):
        raise CandidateWireError("tree contains a missing parent or orphan node")
    reachable: set[int] = set()
    pending = [root_slot]
    while pending:
        current = pending.pop()
        if current in reachable:
            raise CandidateWireError("tree contains a cycle or repeated path")
        reachable.add(current)
        pending.extend(child_slots[current])
    if len(reachable) != len(nodes):
        raise CandidateWireError("tree contains an unreachable allocation")
    # Match SyntaxTreeValidator's parent-containment law. Child order is kept
    # exactly as authored, but is not constrained here because postfix-control
    # nodes have a deliberate exception to the generic ordering rule.
    for parent_slot, children in enumerate(child_slots):
        parent_start, parent_end = spans[parent_slot]
        for child_slot in children:
            child_start, child_end = spans[child_slot]
            if child_start < parent_start or child_end > parent_end:
                raise CandidateWireError("tree child span is outside its parent span")
    if has_range:
        try:
            _exclusive_index_range_helper().validate_exclusive_index_range_wire(
                nodes, child_slots, spans, source_bytes,
            )
        except CandidateWireError:
            raise
        except Exception as exc:
            raise CandidateWireError(f"Exclusive IndexRead range transport is invalid: {exc}") from exc
    if has_tuple_literal:
        try:
            _tuple_literal_projection_helper().validate_wire_tuple_literals(
                nodes, child_slots, spans, source_bytes,
            )
        except Exception as exc:
            raise CandidateWireError(f"TupleLiteral transport is invalid: {exc}") from exc
    protected_begin_call_indices: set[int] = set()
    if has_begin_rescue:
        try:
            protected_begin_call_indices = begin_helper.validate_begin_rescue_wire(
                nodes, child_slots, spans, source_bytes, inventory=begin_inventory,
            )
        except CandidateWireError:
            raise
        except Exception as exc:
            raise CandidateWireError(f"Begin/Rescue transport is invalid: {exc}") from exc
    _validate_proc_literal_family(nodes, child_slots, spans, source_bytes)
    _validate_loop_transfer_family(nodes, child_slots, spans, source_bytes)
    _validate_floor_division_family(nodes, child_slots, spans, source_bytes)
    _validate_assignment_rhs_if_family(nodes, child_slots, spans, source_bytes)
    _validate_elsif_chain_family(nodes, child_slots, spans, source_bytes)
    _validate_receiver_brace_control_family(nodes, child_slots, spans, source_bytes)
    _validate_named_call_arguments_family(
        nodes, child_slots, spans, source_bytes,
        begin_protected_call_indices=protected_begin_call_indices,
    )
    _validate_case_visibility_family(nodes, child_slots, spans, source_bytes)
    _validate_type_alias_family(nodes, child_slots, spans, source_bytes)
    _validate_left_shift_family(nodes, child_slots, spans, source_bytes)


def _validate_proc_literal_family(nodes, child_slots, spans, source_bytes):
    proc_kinds = {
        "ProcLiteral",
        "ProcLiteralArrow",
        "ProcLiteralParameter",
        "ProcLiteralBody",
    }
    if not any(node.get("kind") in proc_kinds for node in nodes):
        return

    helper_path = Path(__file__).with_name("proc_literal_wire.py")
    spec = importlib.util.spec_from_file_location("_adamas_candidate_proc_literal_wire", helper_path)
    if spec is None or spec.loader is None:
        raise CandidateWireError("The fixed ProcLiteral wire validator cannot be loaded")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    validate = getattr(module, "validate_proc_literal_wire", None)
    if not callable(validate):
        raise CandidateWireError("The fixed ProcLiteral wire validator has no entry point")
    try:
        validate(nodes, child_slots, spans, source_bytes)
    except ValueError as exc:
        raise CandidateWireError(f"ProcLiteral transport is invalid: {exc}") from exc


def _validate_loop_transfer_family(nodes, child_slots, spans, source_bytes):
    if not any(node.get("kind") in {"Break", "Next"} for node in nodes):
        return

    helper_path = Path(__file__).with_name("loop_transfer_wire.py")
    spec = importlib.util.spec_from_file_location("_adamas_candidate_loop_transfer_wire", helper_path)
    if spec is None or spec.loader is None:
        raise CandidateWireError("The fixed Break/Next wire validator cannot be loaded")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    validate = getattr(module, "validate_loop_transfer_wire", None)
    if not callable(validate):
        raise CandidateWireError("The fixed Break/Next wire validator has no entry point")
    try:
        validate(nodes, child_slots, spans, source_bytes)
    except ValueError as exc:
        raise CandidateWireError(f"Break/Next transport is invalid: {exc}") from exc


def _validate_floor_division_family(nodes, child_slots, spans, source_bytes):
    helper_path = Path(__file__).with_name("floor_division_validation.py")
    spec = importlib.util.spec_from_file_location("_adamas_candidate_floor_division_validation", helper_path)
    if spec is None or spec.loader is None:
        raise CandidateWireError("The fixed floor-division wire validator cannot be loaded")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    validate = getattr(module, "validate_floor_division_wire", None)
    if not callable(validate):
        raise CandidateWireError("The fixed floor-division wire validator has no entry point")
    try:
        validate(nodes, child_slots, spans, source_bytes)
    except ValueError as exc:
        raise CandidateWireError(f"floor-division transport is invalid: {exc}") from exc


def _validate_elsif_chain_family(nodes, child_slots, spans, source_bytes):
    # This guard is deliberately unconditional: selector choice and candidate
    # node tags cannot hide an authored source marker from the closed wire.
    helper_path = Path(__file__).with_name("elsif_chain_validation.py")
    module_name = "_adamas_candidate_elsif_chain_validation"
    module = sys.modules.get(module_name)
    if module is None:
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise CandidateWireError("The fixed If-chain source validator cannot be loaded")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except BaseException:
            sys.modules.pop(module_name, None)
            raise
    validate = getattr(module, "validate_elsif_chain_wire", None)
    if not callable(validate):
        raise CandidateWireError("The fixed If-chain source validator has no entry point")
    try:
        validate(nodes, child_slots, spans, source_bytes)
    except ValueError as exc:
        raise CandidateWireError(f"If/elsif transport is invalid: {exc}") from exc


def _validate_assignment_rhs_if_family(nodes, child_slots, spans, source_bytes):
    # Authored local ``= if`` facts are discovered regardless of candidate
    # tags and selector state, so omission cannot turn this into an opt-in guard.
    helper_path = Path(__file__).with_name("assignment_rhs_if_validation.py")
    module_name = "_adamas_candidate_assignment_rhs_if_validation"
    module = sys.modules.get(module_name)
    if module is None:
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise CandidateWireError("The fixed assignment-RHS If source validator cannot be loaded")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except BaseException:
            sys.modules.pop(module_name, None)
            raise
    validate = getattr(module, "validate_assignment_rhs_if_wire", None)
    if not callable(validate):
        raise CandidateWireError("The fixed assignment-RHS If source validator has no entry point")
    try:
        validate(nodes, child_slots, spans, source_bytes)
    except ValueError as exc:
        raise CandidateWireError(f"Assignment-RHS If transport is invalid: {exc}") from exc


def _validate_receiver_brace_control_family(nodes, child_slots, spans, source_bytes):
    # This check is unconditional. Authored postfix receiver-brace controls
    # must not disappear when a candidate retags or removes their subtree.
    helper_path = Path(__file__).with_name("receiver_brace_control_validation.py")
    module_name = "_adamas_candidate_receiver_brace_control_validation"
    module = sys.modules.get(module_name)
    if module is None:
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise CandidateWireError("The fixed receiver-brace source validator cannot be loaded")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except BaseException:
            sys.modules.pop(module_name, None)
            raise
    validate = getattr(module, "validate_receiver_brace_control_wire", None)
    if not callable(validate):
        raise CandidateWireError("The fixed receiver-brace source validator has no entry point")
    try:
        validate(nodes, child_slots, spans, source_bytes)
    except ValueError as exc:
        raise CandidateWireError(f"Receiver-brace control transport is invalid: {exc}") from exc


def _validate_named_call_arguments_family(nodes, child_slots, spans, source_bytes,
                                          *, begin_protected_call_indices=frozenset()):
    # This guard is unconditional. Source-authored named call keys cannot be
    # hidden by omitting or retagging every candidate NamedArgument node.
    helper_path = Path(__file__).with_name("named_call_arguments_validation.py")
    module_name = "_adamas_candidate_named_call_arguments_validation"
    module = sys.modules.get(module_name)
    if module is None:
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise CandidateWireError("The fixed named-call argument source validator cannot be loaded")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except Exception as exc:
            sys.modules.pop(module_name, None)
            raise CandidateWireError(f"The fixed named-call argument source validator failed to load: {exc}") from exc
    validate = getattr(module, "validate_named_call_arguments_wire", None)
    if not callable(validate):
        raise CandidateWireError("The fixed named-call argument source validator has no entry point")
    try:
        validate(
            nodes, child_slots, spans, source_bytes,
            begin_protected_call_indices=begin_protected_call_indices,
        )
    except CandidateWireError:
        raise
    except Exception as exc:
        raise CandidateWireError(f"Named call argument transport is invalid: {exc}") from exc


def _validate_case_visibility_family(nodes, child_slots, spans, source_bytes):
    # This guard is unconditional. Source-authored visibility Cases cannot be
    # hidden by omitting or retagging every candidate Case node.
    helper_path = Path(__file__).with_name("case_when_visibility_validation.py")
    module_name = "_adamas_candidate_case_when_visibility_validation"
    module = sys.modules.get(module_name)
    if module is None:
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise CandidateWireError("The fixed Case-visibility source validator cannot be loaded")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except BaseException:
            sys.modules.pop(module_name, None)
            raise
    validate = getattr(module, "validate_case_visibility_wire", None)
    if not callable(validate):
        raise CandidateWireError("The fixed Case-visibility source validator has no entry point")
    try:
        validate(nodes, child_slots, spans, source_bytes)
    except CandidateWireError:
        raise
    except Exception as exc:
        raise CandidateWireError(f"Case visibility transport is invalid: {exc}") from exc


def _validate_type_alias_family(nodes, child_slots, spans, source_bytes):
    # This validates represented Alias rows only. Exact candidate-to-Pin
    # normalization remains responsible for detecting omitted declarations.
    if not any(node.get("kind") == "TypeAlias" for node in nodes):
        return
    helper_path = Path(__file__).with_name("type_alias_wire.py")
    module_name = "_adamas_candidate_type_alias_wire"
    module = sys.modules.get(module_name)
    if module is None:
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise CandidateWireError("The fixed TypeAlias wire validator cannot be loaded")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except BaseException:
            sys.modules.pop(module_name, None)
            raise
    validate = getattr(module, "validate_type_alias_wire", None)
    if not callable(validate):
        raise CandidateWireError("The fixed TypeAlias wire validator has no entry point")
    try:
        validate(nodes, child_slots, spans, source_bytes)
    except CandidateWireError:
        raise
    except Exception as exc:
        raise CandidateWireError(f"TypeAlias transport is invalid: {exc}") from exc


def _validate_left_shift_family(nodes, child_slots, spans, source_bytes):
    # This guard is unconditional. Authored ordinary infix << tokens must not
    # disappear when a candidate omits or retags their Call/Operator nodes.
    helper_path = Path(__file__).with_name("left_shift_wire_validation.py")
    module_name = "_adamas_candidate_left_shift_wire_validation"
    module = sys.modules.get(module_name)
    if module is None:
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise CandidateWireError("The fixed left-shift source validator cannot be loaded")
        module = importlib.util.module_from_spec(spec)
        # The helper uses dataclasses, which consult sys.modules while its
        # annotations are being evaluated. Register before executing it.
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except BaseException:
            sys.modules.pop(module_name, None)
            raise
    validate = getattr(module, "validate_left_shift_wire", None)
    if not callable(validate):
        raise CandidateWireError("The fixed left-shift source validator has no entry point")
    try:
        validate(nodes, child_slots, spans, source_bytes)
    except CandidateWireError:
        raise
    except Exception as exc:
        raise CandidateWireError(f"left-shift transport is invalid: {exc}") from exc


def _validate_method_keyword_separator(node: dict[str, Any], span: dict[str, Any],
                                       source_bytes: bytes, label: str) -> None:
    start = span["start_byte"]
    end = span["end_byte"]
    if end != start + 1 or source_bytes[start:end] != b"*":
        raise CandidateWireError(f"{label} MethodKeywordSeparator is not the exact source `*` byte")
    if (
        node["name"] is not None
        or node["value"] is not None
        or node["call_form"] is not None
        or node["name_span"] is not None
        or node["path_is_absolute"] is not False
        or node["is_struct"] is not False
        or node["is_abstract"] is not False
        or node["visibility"] is not None
        or node["end_span"] is not None
        or node["integer_literal"] is not None
        or node["header_span"] is not None
        or node["children"] != []
        or node["block_parameters"] != []
    ):
        raise CandidateWireError(f"{label} MethodKeywordSeparator must be a metadata-free leaf")


def validate_artifact_bytes(raw: bytes, *, expected_sha256: str, expected_member: dict[str, Any],
                            capture: dict[str, Any], schema: dict[str, Any], source_bytes: bytes,
                            cap: int = MAX_ARTIFACT_BYTES_EACH,
                            candidate_schema_id: str = CANDIDATE_SCHEMA_ID_V4,
                            verified_schema_sha256: str | None = None) -> dict[str, Any]:
    if type(cap) is not int or cap <= 0 or type(raw) is not bytes or len(raw) > cap:
        raise CandidateWireError(f"candidate member artifact exceeds {cap} byte cap")
    if sha256(raw) != expected_sha256:
        raise CandidateWireError("candidate member artifact digest mismatch")
    _, selected_wire_schema, _, _ = _candidate_schema_map(schema, candidate_schema_id)
    expected_capture = _validate_expected_capture(capture, candidate_schema_id=candidate_schema_id)
    document = parse_json(raw, cap=cap, label="candidate member artifact")
    document = _object(document, {"schema", "candidate", "capture", "member", "source_unit", "parse", "projection", "tree"}, "candidate member artifact")
    if type(document["schema"]) is not str or document["schema"] != selected_wire_schema or type(document["candidate"]) is not str or document["candidate"] != "AdamasV2":
        raise CandidateWireError("candidate wire identity is unsupported")
    if type(source_bytes) is not bytes or len(source_bytes) != expected_member["bytes"] or sha256(source_bytes) != expected_member["sha256"]:
        raise CandidateWireError("authenticated member bytes differ from the verified source roster")
    actual_capture = _capture_identity(
        document["capture"],
        manifest_sha256=expected_capture["manifest_sha256"],
        closure_sha256=expected_capture["closure_sha256"],
        head=expected_capture["head"],
        pin=expected_capture["pin"],
        schema_sha256=expected_capture["schema_sha256"],
        candidate_schema_id=candidate_schema_id,
    )
    member = _object(document["member"], {"order", "path", "bytes", "sha256"}, "candidate member")
    normalized_member = {
        "order": _integer(member["order"], "candidate member order", 0, MAX_MEMBERS - 1),
        "path": _safe_path(member["path"], "candidate member path"),
        "bytes": _integer(member["bytes"], "candidate member bytes", 0, MAX_SOURCE_BYTES_EACH),
        "sha256": _digest(member["sha256"], "candidate member digest"),
    }
    if normalized_member != expected_member:
        raise CandidateWireError("candidate member identity/order differs from verified source roster")
    expected_unit = {
        "workspace_id": "adamas-v2-source-closure",
        "uri": f"source-closure://{capture['manifest_sha256']}/{member['path']}",
        "resolution_root_id": f"closure:{capture['closure_sha256']}",
    }
    if _object(document["source_unit"], set(expected_unit), "source unit key") != expected_unit:
        raise CandidateWireError("source unit key is not derived from the verified manifest and member")

    parse = _object(document["parse"], {"status", "issue"}, "parse result")
    statuses = set(schema["parse_result"]["statuses"])
    if type(parse["status"]) is not str or parse["status"] not in statuses:
        raise CandidateWireError("parse result has an unknown status")
    projection = _object(document["projection"], {"status", "issue"}, "projection result")
    if type(projection["status"]) is not str or projection["status"] not in {"NotAttempted", "Complete", "Unsupported", "Rejected", "BudgetExceeded"}:
        raise CandidateWireError("projection result has an unknown status")
    if parse["status"] == "Complete":
        if parse["issue"] is not None:
            raise CandidateWireError("Complete parse result must have a null issue")
        if projection["status"] == "NotAttempted":
            raise CandidateWireError("Complete parse result must attempt projection")
        if projection["status"] == "Complete":
            if projection["issue"] is not None or document["tree"] is None:
                raise CandidateWireError("Complete projection must publish a tree and no issue")
            _validate_tree(
                document["tree"], source_bytes=source_bytes, schema=schema,
                candidate_schema_id=candidate_schema_id,
                verified_schema_sha256=verified_schema_sha256,
                capture_schema_sha256=actual_capture["schema_sha256"],
            )
        else:
            if document["tree"] is not None:
                raise CandidateWireError("non-Complete projection cannot publish a partial tree")
            if type(projection["issue"]) is not dict or set(projection["issue"]) != {"code", "message"}:
                raise CandidateWireError("non-Complete projection requires one typed issue")
            _text(projection["issue"]["code"], "projection issue code")
            _text(projection["issue"]["message"], "projection issue message", empty=True)
    else:
        if parse["issue"] is None or document["tree"] is not None:
            raise CandidateWireError("non-Complete parse requires an issue and no tree")
        if projection != {"status": "NotAttempted", "issue": None}:
            raise CandidateWireError("non-Complete parse cannot claim a projection result")
        issue = _object(parse["issue"], {"code", "message", "range"}, "parse issue")
        if type(issue["code"]) is not str or issue["code"] not in set(schema["enum_domains"]["ParseIssueCode"]):
            raise CandidateWireError("parse issue code is unknown")
        status = parse["status"]
        code = issue["code"]
        budget_codes = {"NestingLimit", "NodeLimit", "AstDepthLimit"}
        raw_range_codes = {"InvalidEncoding", "LexicalError", "LeadingZeroInteger", "IntegerOutOfRange"}
        if status == "Unsupported" and code != "UnsupportedSyntax":
            raise CandidateWireError("Unsupported parse status must retain UnsupportedSyntax")
        if status == "BudgetExceeded" and code not in budget_codes:
            raise CandidateWireError("BudgetExceeded parse status has a non-budget issue code")
        if status == "Rejected" and (code == "UnsupportedSyntax" or code in budget_codes):
            raise CandidateWireError("Rejected parse status has an issue code owned by another status")
        expected_range_type = "RawByteRange" if code in raw_range_codes else "SourceSpan"
        range_item = _object(issue["range"], {"type", "revision_ref", "start_byte", "end_byte"}, "parse issue range")
        if type(range_item["type"]) is not str or range_item["type"] != expected_range_type:
            raise CandidateWireError("parse issue range variant differs from its parser-owned issue code")
        _text(issue["message"], "parse issue message", empty=True)
        _validate_range(issue["range"], source_bytes=source_bytes, revision_ref="r0", typed=True, label="parse issue range")
    return document


def _read_artifact(path: Path, cap: int, label: str) -> bytes:
    if type(cap) is not int or cap <= 0:
        raise CandidateWireError(f"{label} cap must be a positive integer")
    if not path.is_absolute() or len(path.parts) < 2:
        raise CandidateWireError(f"{label} path must be absolute")
    parent = _open_absolute_directory(path.parent, label)
    try:
        return _read_regular_at(parent, path.name, cap, label)
    finally:
        os.close(parent)


def _open_absolute_directory(path: Path, label: str) -> int:
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    directory = getattr(os, "O_DIRECTORY", 0)
    if not (nofollow and directory):
        raise CandidateWireError("platform lacks no-follow directory opens")
    if not path.is_absolute() or Path(os.path.normpath(str(path))) != path:
        raise CandidateWireError(f"{label} directory path must be canonical and absolute")
    fd = -1
    try:
        fd = os.open("/", os.O_RDONLY | directory | nofollow | getattr(os, "O_CLOEXEC", 0))
        for component in path.parts[1:]:
            if component in ("", ".", ".."):
                raise CandidateWireError(f"{label} directory path has an unsafe component")
            next_fd = os.open(
                component,
                os.O_RDONLY | directory | nofollow | getattr(os, "O_CLOEXEC", 0),
                dir_fd=fd,
            )
            os.close(fd)
            fd = next_fd
        return fd
    except CandidateWireError:
        if fd >= 0:
            os.close(fd)
        raise
    except OSError as exc:
        if fd >= 0:
            os.close(fd)
        raise CandidateWireError(f"cannot open nonsymlink {label} directory: {exc}") from exc


def _read_regular_at(parent_fd: int, name: str, cap: int, label: str) -> bytes:
    if type(cap) is not int or cap <= 0:
        raise CandidateWireError(f"{label} cap must be a positive integer")
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    nonblocking = getattr(os, "O_NONBLOCK", 0)
    if not (nofollow and nonblocking):
        raise CandidateWireError("platform lacks no-follow/nonblocking file opens")
    if type(name) is not str or not name or "/" in name or name in {".", ".."}:
        raise CandidateWireError(f"{label} is not a safe filename")
    fd = -1
    try:
        fd = os.open(
            name,
            os.O_RDONLY | nofollow | nonblocking | getattr(os, "O_CLOEXEC", 0),
            dir_fd=parent_fd,
        )
        before = os.fstat(fd)
        if not stat.S_ISREG(before.st_mode) or before.st_size < 0 or before.st_size > cap:
            raise CandidateWireError(f"{label} is not a regular file within its cap")
        chunks: list[bytes] = []
        size = 0
        while True:
            part = os.read(fd, min(65536, cap + 1 - size))
            if not part:
                break
            size += len(part)
            if size > cap:
                raise CandidateWireError(f"{label} exceeded its cap while reading")
            chunks.append(part)
        after = os.fstat(fd)
        identity = lambda row: (row.st_dev, row.st_ino, row.st_size, row.st_mtime_ns, row.st_ctime_ns)
        if identity(before) != identity(after) or size != before.st_size:
            raise CandidateWireError(f"{label} changed while being read")
        return b"".join(chunks)
    except CandidateWireError:
        raise
    except OSError as exc:
        raise CandidateWireError(f"cannot read {label} as a regular nonsymlink file: {exc}") from exc
    finally:
        if fd >= 0:
            os.close(fd)


def _read_source_beneath(repo_root: Path, relative: str, cap: int) -> bytes:
    """Open a source member beneath the canonical root without following links."""
    if type(cap) is not int or cap < 0 or cap > MAX_SOURCE_BYTES_EACH:
        raise CandidateWireError("source member cap is outside its exact integer bound")
    relative = _safe_path(relative, "source member path")
    if not relative.startswith("src/") or not relative.endswith(".cr"):
        raise CandidateWireError("source member path is outside the literal src closure")
    try:
        root = repo_root.resolve(strict=True)
    except OSError as exc:
        raise CandidateWireError(f"repository root cannot be resolved: {exc}") from exc
    if root != repo_root or not root.is_dir():
        raise CandidateWireError("repository root must be canonical and absolute")
    parent = _open_absolute_directory(root, "repository root")
    try:
        parts = relative.split("/")
        for part in parts[:-1]:
            next_fd = os.open(
                part,
                os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0),
                dir_fd=parent,
            )
            os.close(parent)
            parent = next_fd
        return _read_regular_at(parent, parts[-1], cap, relative)
    except CandidateWireError:
        raise
    except OSError as exc:
        raise CandidateWireError(f"cannot read source member {relative} without following links: {exc}") from exc
    finally:
        os.close(parent)


def _directory_names(directory_fd: int) -> set[str]:
    try:
        return set(os.listdir(directory_fd))
    except OSError as exc:
        raise CandidateWireError(f"cannot enumerate candidate run directory: {exc}") from exc


def validate_run_directory(run_dir: Path, *, expected_index_sha256: str,
                           verified_view: dict[str, Any], schema: dict[str, Any],
                           repo_root: Path,
                           candidate_schema_id: str = CANDIDATE_SCHEMA_ID_V4,
                           verified_schema_sha256: str | None = None) -> dict[str, Any]:
    """Replay a no-clobber capture directory against the exact verified roster."""
    run_fd = _open_absolute_directory(run_dir, "candidate run")
    try:
        return _validate_run_directory_fd(
            run_fd,
            expected_index_sha256=expected_index_sha256,
            verified_view=verified_view,
            schema=schema,
            repo_root=repo_root,
            candidate_schema_id=candidate_schema_id,
            verified_schema_sha256=verified_schema_sha256,
        )
    finally:
        os.close(run_fd)


def _validate_run_directory_fd(run_fd: int, *, expected_index_sha256: str,
                                verified_view: dict[str, Any], schema: dict[str, Any],
                                repo_root: Path,
                                candidate_schema_id: str = CANDIDATE_SCHEMA_ID_V4,
                                verified_schema_sha256: str | None = None) -> dict[str, Any]:
    version, _, selected_view_schema, selected_run_schema = _candidate_schema_map(schema, candidate_schema_id)
    if type(verified_view) is not dict:
        raise CandidateWireError("verified view is not an object")
    if candidate_schema_id == CANDIDATE_SCHEMA_ID_V5:
        if (
            type(verified_view.get("schema")) is not str
            or verified_view.get("schema") != selected_view_schema
        ):
            raise CandidateWireError("verified view differs from the caller-selected candidate schema route")
    elif "schema" in verified_view and (
        type(verified_view["schema"]) is not str
        or verified_view["schema"] != selected_view_schema
    ):
        raise CandidateWireError("verified view differs from the caller-selected candidate schema route")
    if candidate_schema_id == CANDIDATE_SCHEMA_ID_V5:
        if (
            type(verified_view.get("candidate_schema_id")) is not str
            or verified_view.get("candidate_schema_id") != candidate_schema_id
            or type(verified_view.get("candidate_schema_version")) is not int
            or verified_view.get("candidate_schema_version") != version
        ):
            raise CandidateWireError("verified view identity differs from the caller-selected candidate schema route")
    elif "candidate_schema_id" in verified_view or "candidate_schema_version" in verified_view:
        raise CandidateWireError("v4 verified view cannot carry v5 identity fields")
    view = verified_view["view"]
    capture = {
        "manifest_sha256": verified_view["manifest_sha256"],
        "closure_sha256": verified_view["closure_sha256"],
        "head": verified_view["head"],
        "pin": verified_view["pin"],
        "schema_sha256": verified_view["schema_sha256"],
    }
    if candidate_schema_id == CANDIDATE_SCHEMA_ID_V5:
        capture.update({
            "candidate_schema_id": verified_view["candidate_schema_id"],
            "candidate_schema_version": verified_view["candidate_schema_version"],
        })
    index_raw = _read_regular_at(run_fd, "run-index.json", MAX_RUN_INDEX_BYTES, "candidate run index")
    if _digest(expected_index_sha256, "expected run-index digest") != sha256(index_raw):
        raise CandidateWireError("run-index bytes differ from caller-bound digest")
    index = parse_json(index_raw, cap=MAX_RUN_INDEX_BYTES, label="candidate run index")
    index = _object(index, {"schema", "capture", "status", "member_count", "members", "stop"}, "candidate run index")
    if index["schema"] != selected_run_schema:
        raise CandidateWireError("candidate run index schema is unsupported")
    _capture_identity(
        index["capture"],
        manifest_sha256=capture["manifest_sha256"],
        closure_sha256=capture["closure_sha256"],
        head=capture["head"],
        pin=capture["pin"],
        schema_sha256=capture["schema_sha256"],
        candidate_schema_id=candidate_schema_id,
    )
    if type(index["status"]) is not str or index["status"] not in {"Complete", "BudgetExceeded", "WriteRejected"}:
        raise CandidateWireError("candidate run index has an unknown terminal status")
    roster = view["members"]
    if view.get("schema") == STATIC_SCHEMA_V1:
        member_cap = MAX_STATIC_V1_MEMBERS
    elif view.get("schema") == STATIC_SCHEMA_V2:
        member_cap = MAX_MEMBERS
    else:
        raise CandidateWireError("run index source profile is unsupported")
    if not 1 <= len(roster) <= member_cap:
        raise CandidateWireError("run index verified roster exceeds its profile bound")
    if _integer(index["member_count"], "run member count", 0, member_cap) != len(roster):
        raise CandidateWireError("run index member count differs from verified roster")
    rows = index["members"]
    if type(rows) is not list or len(rows) != len(roster):
        raise CandidateWireError("run index does not classify every verified member")
    total_bytes = len(index_raw)
    stop_seen = False
    expected_files = {"run-index.json"}
    for position, (row, source) in enumerate(zip(rows, roster, strict=True)):
        row = _object(row, {
            "order", "path", "source_sha256", "capture_status", "artifact", "artifact_bytes",
            "artifact_sha256", "parse_status", "projection_status",
        }, f"run index member[{position}]")
        if (
            _integer(row["order"], f"run index member[{position}].order", 0, member_cap - 1) != position
            or type(row["path"]) is not str or row["path"] != source["path"]
            or _digest(row["source_sha256"], f"run index member[{position}].source_sha256") != source["sha256"]
        ):
            raise CandidateWireError("run member order/path/source digest differs from verified roster")
        status = row["capture_status"]
        if type(status) is not str:
            raise CandidateWireError("run member capture status is not text")
        if status == "NotAttempted":
            if not stop_seen or any(row[field] is not None for field in ("artifact", "artifact_bytes", "artifact_sha256", "parse_status", "projection_status")):
                raise CandidateWireError("unattempted member is inconsistent with terminal row")
            continue
        if stop_seen:
            raise CandidateWireError("capture continued after its terminal member")
        if status not in {"Published", "BudgetExceeded", "WriteRejected"}:
            raise CandidateWireError("run member has an unknown capture status")
        if status == "WriteRejected":
            if any(row[field] is not None for field in ("artifact", "artifact_bytes", "artifact_sha256", "parse_status", "projection_status")):
                raise CandidateWireError("write-rejected row must not claim a published artifact")
            stop_seen = True
            continue
        if status == "BudgetExceeded":
            if any(row[field] is not None for field in ("artifact", "artifact_bytes", "artifact_sha256", "parse_status", "projection_status")):
                raise CandidateWireError("budget-exceeded row cannot publish an artifact or unsealed status")
            stop_seen = True
            continue
        expected_filename = f"member-{position:06d}.json"
        if type(row["artifact"]) is not str or row["artifact"] != expected_filename:
            raise CandidateWireError("member artifact filename is not its deterministic ordinal")
        expected_bytes = _integer(row["artifact_bytes"], f"member[{position}].artifact_bytes", 1, MAX_ARTIFACT_BYTES_EACH)
        if total_bytes + expected_bytes > MAX_ARTIFACT_BYTES_TOTAL:
            raise CandidateWireError("candidate run artifacts would exceed the 256 MiB total cap")
        expected_hash = _digest(row["artifact_sha256"], f"member[{position}].artifact_sha256")
        expected_files.add(expected_filename)
        raw = _read_regular_at(run_fd, expected_filename, MAX_ARTIFACT_BYTES_EACH, expected_filename)
        if len(raw) != expected_bytes:
            raise CandidateWireError("member artifact byte count differs from run index")
        total_bytes += len(raw)
        document = validate_artifact_bytes(
            raw,
            expected_sha256=expected_hash,
            expected_member=source,
            capture=capture,
            schema=schema,
            source_bytes=_read_source_beneath(repo_root, source["path"], MAX_SOURCE_BYTES_EACH),
            candidate_schema_id=candidate_schema_id,
            verified_schema_sha256=verified_schema_sha256,
        )
        if row["parse_status"] != document["parse"]["status"] or row["projection_status"] != document["projection"]["status"]:
            raise CandidateWireError("run index status differs from member artifact")
        if index["status"] == "Complete" and status != "Published":
            raise CandidateWireError("Complete run contains a non-published member")
    if index["stop"] is not None and type(index["stop"]) is not dict:
        raise CandidateWireError("run stop record has an invalid JSON type")
    if index["status"] == "Complete":
        if stop_seen or index["stop"] is not None or any(row["capture_status"] != "Published" for row in rows):
            raise CandidateWireError("Complete run has an incomplete member or stop record")
    else:
        terminal = next((row for row in rows if row["capture_status"] in {"BudgetExceeded", "WriteRejected"}), None)
        if terminal is None or type(index["stop"]) is not dict:
            raise CandidateWireError("incomplete run lacks one terminal row and stop record")
        stop = _object(index["stop"], {"order", "path", "reason"}, "run stop record")
        if (
            _integer(stop["order"], "run stop order", 0, member_cap - 1) != terminal["order"]
            or type(stop["path"]) is not str or stop["path"] != terminal["path"]
            or type(stop["reason"]) is not str or not stop["reason"]
        ):
            raise CandidateWireError("run stop record disagrees with terminal member")
        if (index["status"], terminal["capture_status"]) not in {("BudgetExceeded", "BudgetExceeded"), ("WriteRejected", "WriteRejected")}:
            raise CandidateWireError("run terminal status differs from its stop member")
        terminal_order = terminal["order"]
        if any(row["capture_status"] != "NotAttempted" for row in rows[terminal_order + 1:]):
            raise CandidateWireError("run continued after its terminal stop member")
    if _directory_names(run_fd) != expected_files:
        raise CandidateWireError("run directory contains missing or unexpected artifacts")
    if total_bytes > MAX_ARTIFACT_BYTES_TOTAL:
        raise CandidateWireError("candidate run artifacts exceed the 256 MiB total cap")
    return index
