#!/usr/bin/env python3
"""Validate a pinned Crystal Parser/MemberSerializer RangeLiteral artifact.

The input artifact is produced by the bounded private probe used by the final
gate. This checks the represented RangeLiteral row through the public V5 wire
entry point. It does not claim VerifiedView/CaptureRunner provenance or full
AST/Pin equality; detecting omitted syntax remains a normalization obligation.
"""
from __future__ import annotations

import argparse
import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import sys
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
SCHEMA_PATH = ROOT / "tools/candidate/source_closure_candidate_schema_v5.json"
SCHEMA_LOADER_PATH = ROOT / "tools/candidate/source_closure_candidate_schema_v5.py"
WIRE_PATH = ROOT / "tools/candidate/source_closure_candidate_tree/wire.py"
HISTORICAL_MAP_PATH = ROOT / "tools/candidate/schema_history/source_closure_candidate_schema_v5.c29d791c5c57033801a3062f800b4f1a1e2f826c4e8ecd11358360851bf2067c.json"
V5_ID = "adamas-v2-candidate-syntax-graph/v5"
HISTORICAL_MAP_SHA256 = "c29d791c5c57033801a3062f800b4f1a1e2f826c4e8ecd11358360851bf2067c"
HISTORICAL_CANONICAL_SHA256 = "6563afcc75304dd810b90035c4a51eac36a4c45c0992af05ca331f67d734c61a"
MANIFEST = "a" * 64
CLOSURE = "b" * 64
HEAD = "c" * 40
PIN = {"version": "1.21.1", "commit": "d" * 40, "tree": "e" * 40}
MEMBER_PATH = "spec/frontend/fixtures/exclusive_index_range_public_wire.cr"
SOURCE_CAP = 65_536
ARTIFACT_CAP = 16 * 1024 * 1024


class CheckError(RuntimeError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckError(message)


def sha256(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def read_regular(path: Path, cap: int, label: str) -> bytes:
    require(path.is_absolute(), f"{label} path must be absolute")
    require(not path.is_symlink() and path.is_file(), f"{label} must be a regular non-symlink file")
    require(path.resolve(strict=True) == path, f"{label} path must be canonical")
    raw = path.read_bytes()
    require(len(raw) <= cap, f"{label} exceeds its {cap}-byte cap")
    return raw


def load_module(path: Path, name: str) -> Any:
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise CheckError(f"cannot load fixed module: {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(name, None)
        raise
    return module


def load_active_schema() -> tuple[Any, dict[str, Any], str]:
    loader = load_module(SCHEMA_LOADER_PATH, "_exclusive_index_range_public_schema_loader")
    load = getattr(loader, "load_verified_schema_binding", None)
    require(callable(load), "active schema loader has no verified binding entry point")
    schema, digest = load(ROOT, SCHEMA_PATH)
    require(type(schema) is dict and schema.get("schema_id") == V5_ID and schema.get("version") == 5,
            "active schema loader did not return the selected V5 map")
    require(type(digest) is str and digest == sha256(read_regular(SCHEMA_PATH, ARTIFACT_CAP, "V5 schema map")),
            "active schema loader returned a digest different from raw map bytes")
    kinds = schema.get("enum_domains", {}).get("SyntaxNodeKind")
    require(type(kinds) is list and len(kinds) == 82
            and kinds[80:] == ["RangeLiteral", "TupleLiteral"],
            "active V5 map does not have the append-only 82-kind TupleLiteral domain")
    return loader, schema, digest


def caller_capture(schema_digest: str) -> dict[str, Any]:
    return {
        "manifest_sha256": MANIFEST,
        "closure_sha256": CLOSURE,
        "head": HEAD,
        "pin": PIN,
        "schema_sha256": schema_digest,
        "candidate_schema_id": V5_ID,
        "candidate_schema_version": 5,
    }


def validate(wire: Any, raw: bytes, source: bytes, schema: dict[str, Any], schema_digest: str) -> dict[str, Any]:
    member = {"order": 0, "path": MEMBER_PATH, "bytes": len(source), "sha256": sha256(source)}
    return wire.validate_artifact_bytes(
        raw,
        expected_sha256=sha256(raw),
        expected_member=member,
        capture=caller_capture(schema_digest),
        schema=schema,
        source_bytes=source,
        candidate_schema_id=V5_ID,
        verified_schema_sha256=schema_digest,
    )


def validate_document(wire: Any, document: dict[str, Any], source: bytes,
                      schema: dict[str, Any], schema_digest: str) -> dict[str, Any]:
    rebound = copy.deepcopy(document)
    rebound["capture"]["schema_sha256"] = schema_digest
    raw = json.dumps(rebound, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return validate(wire, raw, source, schema, schema_digest)


def expect_range_epoch_refusal(wire: Any, document: dict[str, Any], source: bytes,
                               schema: dict[str, Any], schema_digest: str,
                               label: str) -> None:
    try:
        validate_document(wire, document, source, schema, schema_digest)
    except wire.CandidateWireError as error:
        expected = getattr(wire, "EXCLUSIVE_INDEX_RANGE_GUARD_MESSAGE", None)
        require(type(expected) is str and str(error) == expected,
                f"{label} was refused outside the exact RangeLiteral epoch guard: {error}")
    else:
        raise CheckError(f"public V5 wire accepted a RangeLiteral in {label}")


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--artifact", required=True, type=Path,
                        help="raw stdout bytes from the pinned Parser/MemberSerializer probe")
    parser.add_argument("--source", required=True, type=Path,
                        help="exact source bytes passed to the pinned Crystal Parser")
    args = parser.parse_args(argv)

    source = read_regular(args.source, SOURCE_CAP, "source fixture")
    raw = read_regular(args.artifact, ARTIFACT_CAP, "serialized member artifact")
    _loader, schema, digest = load_active_schema()
    wire = load_module(WIRE_PATH, "_exclusive_index_range_public_wire")
    require(callable(getattr(wire, "validate_artifact_bytes", None)),
            "public V5 wire has no artifact-byte validation entry point")

    document = validate(wire, raw, source, schema, digest)
    tree = document.get("tree")
    require(type(tree) is dict and type(tree.get("nodes")) is list,
            "public validator did not return a complete syntax tree")
    nodes = tree["nodes"]
    ranges = [node for node in nodes if type(node) is dict and node.get("kind") == "RangeLiteral"]
    require(len(ranges) == 1, "Parser/MemberSerializer artifact must contain exactly one represented RangeLiteral")
    range_node = ranges[0]
    require(range_node.get("value") == "...", "serialized RangeLiteral lost its exclusive operator value")
    children = range_node.get("children")
    require(type(children) is list and len(children) == 2,
            "serialized RangeLiteral must preserve its two ordered endpoint edges")
    slots = []
    for child in children:
        require(type(child) is dict and set(child) == {"arena_ref", "slot"} and child.get("arena_ref") == "a0",
                "RangeLiteral endpoint edge is malformed after public validation")
        slot = child.get("slot")
        require(type(slot) is int and 0 <= slot < len(nodes), "RangeLiteral endpoint is outside the node arena")
        slots.append(slot)
    lower, upper = (nodes[slot] for slot in slots)
    require(type(lower) is dict and lower.get("kind") == "Var" and lower.get("name") == "lower"
            and type(upper) is dict and upper.get("kind") == "Var" and upper.get("name") == "upper",
            "serialized RangeLiteral endpoint order differs from the source fixture")
    span = range_node.get("span")
    require(type(span) is dict and type(span.get("start_byte")) is int and type(span.get("end_byte")) is int,
            "serialized RangeLiteral has no checked source span")
    require(source[span["start_byte"]:span["end_byte"]] == b"lower...upper",
            "serialized RangeLiteral span does not own the exact exclusive source spelling")

    # This mutation exercises the public wire integration route, not only the
    # helper in isolation: a represented RangeLiteral with a forged operator
    # must fail in the Range ownership guard.
    forged = copy.deepcopy(document)
    forged_range = next(node for node in forged["tree"]["nodes"] if node.get("kind") == "RangeLiteral")
    forged_range["value"] = ".."
    try:
        validate_document(wire, forged, source, schema, digest)
    except wire.CandidateWireError as error:
        require("RangeLiteral" in str(error),
                f"public-wire falsifier was rejected outside the RangeLiteral guard: {error}")
    else:
        raise CheckError("public V5 wire accepted a forged exclusive RangeLiteral operator")

    # Rebind both caller metadata and the artifact capture field to a coherent
    # but caller-extended domain. This reaches the dedicated epoch guard rather
    # than failing earlier because the capture digest disagrees.
    extended = copy.deepcopy(schema)
    extended["enum_domains"]["SyntaxNodeKind"].append("UnreviewedCallerKind")
    extended["coverage"]["enum_domains"]["SyntaxNodeKind"].append("UnreviewedCallerKind")
    extended_digest = sha256(wire.canonical_json(extended))
    expect_range_epoch_refusal(
        wire, document, source, extended, extended_digest, "caller-extended V5 kind domain"
    )

    # The exact closed c29d predecessor remains a historical Begin/Rescue
    # bridge only. A RangeLiteral artifact must not be rebound to it.
    historical_raw = read_regular(HISTORICAL_MAP_PATH, ARTIFACT_CAP, "closed c29d history map")
    require(sha256(historical_raw) == HISTORICAL_MAP_SHA256,
            "closed c29d history map raw digest changed")
    historical = json.loads(historical_raw.decode("utf-8", "strict"))
    historical_canonical = sha256(wire.canonical_json(historical))
    require(historical_canonical == HISTORICAL_CANONICAL_SHA256,
            "closed c29d history map canonical digest changed")
    expect_range_epoch_refusal(
        wire, document, source, historical, HISTORICAL_MAP_SHA256,
        "closed c29d historical V5 epoch",
    )

    print(
        "PASS Parser/MemberSerializer RangeLiteral artifact through public V5 wire "
        f"range_rows={len(ranges)} artifact_bytes={len(raw)} artifact_sha256={sha256(raw)} "
        "operator_mutation=refused caller_domain_extension=refused historical_c29d=refused "
        "omission_scope=normalization-required"
    )
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main(sys.argv[1:]))
    except CheckError as error:
        print(f"FAIL {error}", file=sys.stderr)
        raise SystemExit(1)
