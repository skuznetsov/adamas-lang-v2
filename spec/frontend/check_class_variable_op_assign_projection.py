#!/usr/bin/env python3
"""Adversarially check the SourceSpan OpAssign wire projection boundary."""
from __future__ import annotations

import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import sys


ROOT = Path(__file__).resolve().parents[2]
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
spec = importlib.util.spec_from_file_location("source_span_pin_normalizer", NORMALIZER_PATH)
if spec is None or spec.loader is None:
    raise SystemExit("cannot load SourceSpan pin normalizer")
normalizer = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = normalizer
spec.loader.exec_module(normalizer)


def find_op_assign(node: dict) -> dict:
    if node.get("kind") == "OpAssign":
        return node
    for child in node.get("children", []):
        try:
            return find_op_assign(child)
        except LookupError:
            pass
    raise LookupError("Complete wire contains no OpAssign")


def main() -> int:
    if len(sys.argv) != 3:
        print("usage: check_class_variable_op_assign_projection.py COMPLETE_WIRE FIXTURE", file=sys.stderr)
        return 2

    wire_path = Path(sys.argv[1]).resolve()
    fixture_path = Path(sys.argv[2]).resolve()
    wire_bytes = wire_path.read_bytes()
    fixture_bytes = fixture_path.read_bytes()
    wire = json.loads(wire_bytes)
    fixture = json.loads(fixture_bytes)

    # The unmodified Complete wire must still project to the exact frozen pin AST.
    control = normalizer.compare_files(wire_path, fixture_path)
    if control["projected_node_count"] != fixture["pin"]["node_count"]:
        raise AssertionError("green control projected an unexpected pin node count")

    source = fixture["source"].encode("utf-8")
    tree = wire["cases"][0]["tree"]
    if tree["source_sha256"] != hashlib.sha256(source).hexdigest():
        raise AssertionError("Complete wire source identity differs from the fixture")
    op_assign = find_op_assign(tree["root"])

    mutations = {
        "value": lambda node: node.update(value="ignored"),
        "integer_literal": lambda node: node.update(integer_literal={
            "kind": "Decimal", "raw_spelling": "1", "value": 1,
        }),
        "call_form": lambda node: node.update(call_form="Ordinary"),
        "path_is_absolute": lambda node: node.update(path_is_absolute=True),
        "is_struct": lambda node: node.update(is_struct=True),
        "is_abstract": lambda node: node.update(is_abstract=True),
        "visibility": lambda node: node.update(visibility="Private"),
        "end_span": lambda node: node.update(end_span=[61, 62]),
    }

    results = []
    for field, mutate in mutations.items():
        candidate_root = copy.deepcopy(tree["root"])
        mutate(find_op_assign(candidate_root))
        projector = normalizer.SourceSpanProjector(source)
        try:
            projector.project(candidate_root)
        except normalizer.ProjectionError as error:
            message = str(error)
            expected = "ClassVariable OpAssign carries unrelated payload or metadata"
            if message != expected:
                raise AssertionError(f"{field}: wrong rejection: {message}") from error
            results.append({"field": field, "verdict": "rejected", "guard": message})
        else:
            raise AssertionError(f"{field}: projection accepted unrelated OpAssign metadata")

    print(json.dumps({
        "verdict": "PASS",
        "green_control": "exact SourceSpan AST and reference accounting passed",
        "green_pin_nodes": control["projected_node_count"],
        "green_candidate_refs": control["candidate_refs_seen"],
        "mutants_rejected": len(results),
        "mutations": results,
        "wire_path": str(wire_path),
        "wire_sha256": hashlib.sha256(wire_bytes).hexdigest(),
        "fixture_path": str(fixture_path),
        "fixture_sha256": hashlib.sha256(fixture_bytes).hexdigest(),
        "source_sha256": tree["source_sha256"],
    }, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
