#!/usr/bin/env python3
"""Check the synthetic Begin/Rescue refusal at the direct V5 wire seam.

The held Complete TypeAlias artifact is the positive control under the
unchanged V5 map. Each negative control is synthetic: it extends a copied
caller schema in memory and retags the TypeAlias node while preserving the
source bytes, spans, references, topology, and all other fields. This checks
only decoder admission, not parser, producer, source-epoch, or Pin support.
"""
from __future__ import annotations

import copy
import hashlib
import importlib.util
from pathlib import Path
import sys
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
WIRE_PATH = ROOT / "tools/candidate/source_closure_candidate_tree/wire.py"
FIXTURE_ROOT = Path(__file__).resolve().parent / "fixtures/begin_rescue_wire_guard"
BASE_MAP_SHA256 = "5dd920ed94c7058239c7e492e13817dec7eea538f20b101917574aae652f3f13"
BASE_ARTIFACT_SHA256 = "0753d03e33d8581b1e451d649e602afcf7bca74945613c35f265eb72dad93890"
SOURCE_SHA256 = "ce25b94fbd255dcf21246a862bf4ee542b3c016e72b02b50ac68902302b7eb00"
HELD_SCHEMA_MAP_CAP_BYTES = 64 * 1024
V5_ID = "adamas-v2-candidate-syntax-graph/v5"
BEGIN_RESCUE_KINDS = ("BeginRescue", "RescueArm", "RescueTypeList")
EXPECTED_GUARD_ERROR = "Begin/Rescue transport is guard-only in this V5 wire profile"


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def sha256(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def read_regular(path: Path, *, expected_sha256: str | None, label: str) -> bytes:
    require(path.is_absolute(), f"{label}: path must be absolute")
    require(not path.is_symlink() and path.is_file(), f"{label}: absent, aliased, or not a regular file")
    require(path.resolve(strict=True) == path, f"{label}: path is not canonical")
    raw = path.read_bytes()
    if expected_sha256 is not None:
        require(sha256(raw) == expected_sha256, f"{label}: SHA-256 differs from its frozen binding")
    return raw


def load_public_wire(path: Path) -> tuple[Any, str]:
    require(path == WIRE_PATH and path.is_absolute(), "wire path is not the canonical repository path")
    before = read_regular(path, expected_sha256=None, label="current public wire implementation")
    spec = importlib.util.spec_from_file_location("_begin_rescue_public_wire_guard", path)
    require(spec is not None and spec.loader is not None, "current public wire implementation cannot be loaded")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(spec.name, None)
        raise
    require(callable(getattr(module, "validate_artifact_bytes", None)),
            "current public wire implementation has no artifact validator")
    after = read_regular(path, expected_sha256=None, label="current public wire implementation")
    require(before == after, "public wire bytes changed while the checker loaded them")
    return module, sha256(before)


def check() -> None:
    wire, wire_sha256 = load_public_wire(WIRE_PATH)

    map_raw = read_regular(FIXTURE_ROOT / "held_v5_schema_map.json",
                           expected_sha256=BASE_MAP_SHA256, label="held base V5 schema map")
    schema = wire.parse_json(map_raw, cap=HELD_SCHEMA_MAP_CAP_BYTES, label="held base V5 schema map")
    require(type(schema) is dict and schema.get("schema_id") == V5_ID and schema.get("version") == 5,
            "held schema map is not the bound V5 map")
    domains = schema.get("enum_domains")
    require(type(domains) is dict, "held V5 schema has no enum-domain mapping")
    domain = domains.get("SyntaxNodeKind")
    require(type(domain) is list and len(domain) == 77 and
            not any(name in domain for name in BEGIN_RESCUE_KINDS),
            "held V5 kind domain no longer matches its frozen 77-kind baseline")

    artifact_raw = read_regular(FIXTURE_ROOT / "held_type_alias_candidate.json",
                                expected_sha256=BASE_ARTIFACT_SHA256, label="held Complete old-kind artifact")
    artifact = wire.parse_json(artifact_raw, cap=wire.MAX_ARTIFACT_BYTES_EACH,
                               label="held Complete old-kind artifact")
    source_bytes = read_regular(FIXTURE_ROOT / "held_type_alias_source.cr",
                                expected_sha256=SOURCE_SHA256, label="held source member")
    require(artifact.get("schema") == V5_ID and
            artifact.get("parse") == {"status": "Complete", "issue": None} and
            artifact.get("projection") == {"status": "Complete", "issue": None} and
            type(artifact.get("tree")) is dict,
            "held artifact is not a Complete old-kind tree")

    expected_member = artifact.get("member")
    expected_capture = artifact.get("capture")
    require(type(expected_member) is dict and type(expected_capture) is dict,
            "held artifact has no member/capture identity")
    require(expected_member.get("path") ==
            "spec/frontend/fixtures/type_alias_pin_projection/path_alias.cr" and
            expected_member.get("bytes") == len(source_bytes) and
            expected_member.get("sha256") == sha256(source_bytes),
            "held artifact member does not bind the held source bytes")

    # The real, unchanged TypeAlias fixture must remain admissible under V5.
    wire.validate_artifact_bytes(
        artifact_raw,
        expected_sha256=BASE_ARTIFACT_SHA256,
        expected_member=expected_member,
        capture=expected_capture,
        schema=schema,
        source_bytes=source_bytes,
        candidate_schema_id=V5_ID,
    )

    # This is an explicitly synthetic caller domain, not a sealed source epoch.
    synthetic_schema = copy.deepcopy(schema)
    synthetic_schema["enum_domains"]["SyntaxNodeKind"].extend(BEGIN_RESCUE_KINDS)
    require(len(synthetic_schema["enum_domains"]["SyntaxNodeKind"]) == 80,
            "synthetic caller schema is not the intended 80-kind domain")
    synthetic_digest = sha256(wire.canonical_json(synthetic_schema))

    observations: list[str] = []
    for kind in BEGIN_RESCUE_KINDS:
        mutant = copy.deepcopy(artifact)
        aliases = [node for node in mutant["tree"]["nodes"] if node.get("kind") == "TypeAlias"]
        require(len(aliases) == 1, "held fixture must contain exactly one TypeAlias node")
        aliases[0]["kind"] = kind
        mutant["capture"]["schema_sha256"] = synthetic_digest
        caller_capture = copy.deepcopy(expected_capture)
        caller_capture["schema_sha256"] = synthetic_digest
        raw = wire.canonical_json(mutant)
        try:
            wire.validate_artifact_bytes(
                raw,
                expected_sha256=sha256(raw),
                expected_member=expected_member,
                capture=caller_capture,
                schema=synthetic_schema,
                source_bytes=source_bytes,
                candidate_schema_id=V5_ID,
            )
            outcome = "accepted"
        except wire.CandidateWireError as exc:
            outcome = f"refused:{exc}"
        require(outcome == f"refused:{EXPECTED_GUARD_ERROR}",
                f"guard refusal was absent or imprecise for {kind}: {outcome}")
        observations.append(f"{kind}={outcome}")

    print(
        "SYNTHETIC_DIRECT_DECODER_CONTROL "
        f"held_type_alias=accepted current_wire_sha256={wire_sha256} "
        f"base_kind_count=77 synthetic_caller_kind_count=80 "
        f"old_artifact_sha256={BASE_ARTIFACT_SHA256} "
        f"synthetic_schema_sha256={synthetic_digest} "
        + " ".join(observations)
    )


if __name__ == "__main__":
    check()
