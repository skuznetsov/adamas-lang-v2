#!/usr/bin/env python3
"""Attack the And source-span projection using actual Complete candidate wires."""
from __future__ import annotations

import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[2]
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
spec = importlib.util.spec_from_file_location("source_span_pin_normalizer", NORMALIZER_PATH)
if spec is None or spec.loader is None:
    raise SystemExit("cannot load SourceSpan pin normalizer")
normalizer = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = normalizer
spec.loader.exec_module(normalizer)


def find_nodes(node: dict, kind: str) -> list[dict]:
    found = [node] if node.get("kind") == kind else []
    for child in node.get("children", []):
        found.extend(find_nodes(child, kind))
    return found


def only_and(root: dict) -> dict:
    nodes = find_nodes(root, "And")
    if len(nodes) != 1:
        raise AssertionError(f"expected one And in Complete wire, found {len(nodes)}")
    return nodes[0]


def must_project_reject(name: str, source: bytes, root: dict, expected: str) -> str:
    projector = normalizer.SourceSpanProjector(source)
    try:
        projector.project(root)
    except normalizer.ProjectionError as error:
        if str(error) != expected:
            raise AssertionError(f"{name}: wrong rejection: {error}") from error
        return str(error)
    raise AssertionError(f"{name}: projection accepted the mutant")


def must_compare_reject(name: str, wire: dict, fixture_path: Path, expected: str) -> str:
    with tempfile.TemporaryDirectory(prefix="logical-and-wire-") as directory:
        candidate_path = Path(directory) / "candidate.json"
        candidate_path.write_text(json.dumps(wire, sort_keys=True))
        try:
            normalizer.compare_files(candidate_path, fixture_path)
        except normalizer.ProjectionError as error:
            if str(error) != expected:
                raise AssertionError(f"{name}: wrong rejection: {error}") from error
            return str(error)
    raise AssertionError(f"{name}: comparison accepted the mutant")


def load_pair(wire_path: Path, fixture_path: Path) -> tuple[dict, dict, bytes, dict]:
    wire_bytes = wire_path.read_bytes()
    fixture_bytes = fixture_path.read_bytes()
    wire = json.loads(wire_bytes)
    fixture = json.loads(fixture_bytes)
    result = normalizer.compare_files(wire_path, fixture_path)
    if result["projected_node_count"] != fixture["pin"]["node_count"]:
        raise AssertionError("unmodified Complete wire did not preserve the pin node count")
    tree = wire["cases"][0]["tree"]
    source = fixture["source"].encode("utf-8")
    source_hash = hashlib.sha256(source).hexdigest()
    if tree["source_sha256"] != source_hash or fixture["source_sha256"] != source_hash:
        raise AssertionError("wire/fixture source identity mismatch")
    return wire, fixture, source, tree["root"]


def main() -> int:
    if len(sys.argv) != 5:
        print(
            "usage: check_logical_and_projection.py PATH_WIRE PATH_FIXTURE COMMENT_WIRE COMMENT_FIXTURE",
            file=sys.stderr,
        )
        return 2

    path_wire_path, path_fixture_path, comment_wire_path, comment_fixture_path = map(Path, sys.argv[1:])
    path_wire, path_fixture, path_source, path_root = load_pair(path_wire_path, path_fixture_path)
    comment_wire, comment_fixture, comment_source, comment_root = load_pair(comment_wire_path, comment_fixture_path)
    path_and = only_and(path_root)
    comment_and = only_and(comment_root)
    exact_error = "And requires two operands and no unrelated payload or metadata"
    layout_error = "And requires nonempty ordered operands around an exact source-owned && with valid trivia"

    guards: list[dict[str, str]] = []

    def guard(name: str, source: bytes, root: dict, expected: str) -> None:
        message = must_project_reject(name, source, root, expected)
        guards.append({"case": name, "guard": message})

    # Invalid expression-family roles and malformed topology must be stopped
    # before recursive projection can reinterpret them as another AST family.
    for role in ("Nop", "TypeName"):
        mutant = copy.deepcopy(path_root)
        changed = only_and(mutant)["children"][1]
        changed["kind"] = role
        guard(f"right_operand_{role}", path_source, mutant, exact_error)

    mutant = copy.deepcopy(path_root)
    only_and(mutant)["children"].append(copy.deepcopy(only_and(mutant)["children"][1]))
    guard("extra_child", path_source, mutant, exact_error)

    mutant = copy.deepcopy(path_root)
    children = only_and(mutant)["children"]
    children[0], children[1] = children[1], children[0]
    guard("swapped_operands", path_source, mutant, layout_error)

    mutant = copy.deepcopy(path_root)
    children = only_and(mutant)["children"]
    children[1] = copy.deepcopy(children[0])
    guard("duplicated_operand", path_source, mutant, layout_error)

    mutant = copy.deepcopy(path_root)
    only_and(mutant)["span"][1] -= 1
    guard("altered_parent_span", path_source, mutant, layout_error)

    mutant = copy.deepcopy(path_root)
    only_and(mutant)["children"][0]["span"][1] -= 1
    guard("altered_operand_span", path_source, mutant, layout_error)

    mutant = copy.deepcopy(path_root)
    and_node = only_and(mutant)
    and_node["children"][1]["ref"] = and_node["children"][0]["ref"]
    guard(
        "duplicate_foreign_ref",
        path_source,
        mutant,
        f"candidate node ref {and_node['children'][0]['ref']} is repeated in the tree",
    )

    metadata_mutations = {
        "name": lambda node: node.update(name="ignored"),
        "value": lambda node: node.update(value="ignored"),
        "integer_literal": lambda node: node.update(integer_literal={"kind": "Decimal", "raw_spelling": "1", "value": 1}),
        "call_form": lambda node: node.update(call_form="Ordinary"),
        "name_span": lambda node: node.update(name_span=[0, 1]),
        "path_is_absolute": lambda node: node.update(path_is_absolute=True),
        "is_struct": lambda node: node.update(is_struct=True),
        "is_abstract": lambda node: node.update(is_abstract=True),
        "visibility": lambda node: node.update(visibility="Private"),
        "end_span": lambda node: node.update(end_span=list(node["span"])),
    }
    for field, mutate in metadata_mutations.items():
        mutant = copy.deepcopy(path_root)
        mutate(only_and(mutant))
        guard(f"unrelated_metadata_{field}", path_source, mutant, exact_error)

    # Source bytes are independently authoritative: preserve byte positions but
    # change the authored operator, or move the right token into comment text.
    operator_at = path_source.find(b"&&")
    if operator_at < 0 or path_source.find(b"&&", operator_at + 2) >= 0:
        raise AssertionError("path fixture must contain exactly one And operator")
    for label, replacement in (("operator_to_or", b"||"), ("operator_to_single_bitwise", b"& ")):
        changed_source = path_source[:operator_at] + replacement + path_source[operator_at + 2 :]
        guard(label, changed_source, copy.deepcopy(path_root), layout_error)

    marker = b"\n      false"
    if comment_source.count(marker) != 1:
        raise AssertionError("comment fixture lacks one frozen newline/right-operand boundary")
    clipped_comment_source = comment_source.replace(marker, b"       false", 1)
    guard("right_operand_inside_comment", clipped_comment_source, copy.deepcopy(comment_root), layout_error)

    # An And->Or kind mutation takes the older Or projection branch. Its
    # rejection is the final full-AST parity comparison, not an And guard.
    mutant_wire = copy.deepcopy(path_wire)
    changed_and = only_and(mutant_wire["cases"][0]["tree"]["root"])
    changed_and["kind"] = "Or"
    with tempfile.TemporaryDirectory(prefix="logical-and-parity-") as directory:
        candidate_path = Path(directory) / "candidate.json"
        candidate_path.write_text(json.dumps(mutant_wire, sort_keys=True))
        try:
            normalizer.compare_files(candidate_path, path_fixture_path)
        except normalizer.ProjectionError as error:
            parity_error = str(error)
            if "Crystal::Or" not in parity_error or "Crystal::And" not in parity_error:
                raise AssertionError(f"And-to-Or mutation failed outside the exact-AST comparison: {error}") from error
        else:
            raise AssertionError("And-to-Or kind mutation matched the frozen And pin AST")

    revision_wire = copy.deepcopy(path_wire)
    revision_wire["cases"][0]["tree"]["source_sha256"] = "0" * 64
    revision_error = must_compare_reject(
        "foreign_revision",
        revision_wire,
        path_fixture_path,
        "candidate tree source identity differs from the frozen fixture",
    )

    print(json.dumps({
        "verdict": "PASS",
        "green_controls": [
            {"fixture": str(path_fixture_path), "pin_nodes": path_fixture["pin"]["node_count"],
             "candidate_refs": path_wire["cases"][0]["tree"]["node_count"]},
            {"fixture": str(comment_fixture_path), "pin_nodes": comment_fixture["pin"]["node_count"],
             "candidate_refs": comment_wire["cases"][0]["tree"]["node_count"]},
        ],
        "projection_guards": guards,
        "and_to_or": {"verdict": "parity-rejected", "difference": parity_error},
        "foreign_revision": {"verdict": "rejected", "guard": revision_error},
        "wires": [
            {"path": str(path_wire_path), "sha256": hashlib.sha256(path_wire_path.read_bytes()).hexdigest()},
            {"path": str(comment_wire_path), "sha256": hashlib.sha256(comment_wire_path.read_bytes()).hexdigest()},
        ],
    }, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
