#!/usr/bin/env python3
"""Check bounded receiver-shorthand binary projection artifacts and guards.

This checker proves artifact parity and source-guard behavior. It does not
authenticate how candidate wires or Pin AST files were produced; supervised
execution lineage is recorded separately in the supplied evidence index.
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
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
PIN_COMMIT = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
PIN_TREE = "730a7bb495489de56f9d9681e2f6fbcf86d64794"
OPERATORS = (
    ("plus", "+"),
    ("minus", "-"),
    ("multiply", "*"),
    ("floor_divide", "//"),
    ("bitwise_and", "&"),
    ("shift_left", "<<"),
    ("less", "<"),
    ("less_equal", "<="),
    ("greater", ">"),
    ("greater_equal", ">="),
    ("equal", "=="),
    ("not_equal", "!="),
    ("logical_and", "&&"),
    ("logical_or", "||"),
)
EXTRA_POSITIVE_IDS = {
    "grouped-nested",
    "grouped-multiple-shorthand",
    "grouped-continuation",
    "target-exact",
    "signed-composed-rhs",
}
CONTROL_IDS = {"prefix-not-control", "numeric-postfix-control"}


class CheckError(RuntimeError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckError(message)


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def load_normalizer() -> Any:
    spec = importlib.util.spec_from_file_location("source_span_pin_normalizer", NORMALIZER_PATH)
    require(spec is not None and spec.loader is not None, "cannot load SourceSpan normalizer")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def evidence_file(root: Path, relative: Any, expected_sha: Any, label: str) -> bytes:
    require(type(relative) is str and relative and not Path(relative).is_absolute(), f"{label}: path must be relative")
    path = root / relative
    resolved = path.resolve(strict=True)
    require(resolved.is_relative_to(root), f"{label}: path escapes the evidence root")
    require(path.is_file() and not path.is_symlink(), f"{label}: not a regular non-symlink file")
    raw = path.read_bytes()
    require(type(expected_sha) is str and sha256(raw) == expected_sha, f"{label}: SHA-256 mismatch")
    return raw


def expected_source(case_id: str) -> str:
    for category in ("grouped", "bare"):
        for label, operator in OPERATORS:
            for side in ("left", "right"):
                if case_id == f"{category}-{label}-{side}":
                    shorthand = "@values.map(&.positive?)"
                    expr = (
                        f"({shorthand} {operator} 0)" if side == "left" else f"(0 {operator} {shorthand})"
                    )
                    if category == "bare":
                        expr = f"{shorthand} {operator} 0" if side == "left" else f"0 {operator} {shorthand}"
                    return simple_source(expr)
    extras = {
        "grouped-nested": simple_source("((@values.map(&.positive?)) + 0)"),
        "grouped-multiple-shorthand": simple_source(
            "(@values.map(&.positive?) || @values.map(&.positive?))"
        ),
        "grouped-continuation": simple_source("(@values.map(&.positive?) &&\n      true)"),
        "target-exact": (
            "class LexScanContext\n  def increment\n"
            "    @count = (@previous.try(&.count) || 0) + 1\n  end\nend\n"
        ),
        "signed-composed-rhs": simple_source(
            "@seed+1 * @values.map(&.positive?)", "@seed : Int32, @values : Array(Int32)"
        ),
        "prefix-not-control": simple_source("!(@values.map(&.positive?))"),
        "numeric-postfix-control": simple_source("@seed+1.times(&.positive?)", "@seed : Int32"),
    }
    require(case_id in extras, f"unexpected case ID {case_id!r}")
    return extras[case_id]


def simple_source(expr: str, parameters: str = "@values : Array(Int32)") -> str:
    return (
        "class ReceiverShorthandBinaryProbe\n"
        f"  def probe({parameters}) : Int32\n"
        f"    {expr}\n"
        "  end\n"
        "end\n"
    )


def walk(node: dict[str, Any]):
    yield node
    for child in node.get("children", []):
        yield from walk(child)


def ast_children(node: dict[str, Any]) -> list[dict[str, Any]]:
    result = []
    for child in node.get("children", []):
        if isinstance(child, dict) and isinstance(child.get("node"), dict):
            result.append(child["node"])
    return result


def direct_body_operator(ast: dict[str, Any], label: str) -> tuple[dict[str, Any], dict[str, Any]]:
    matches: list[tuple[dict[str, Any], dict[str, Any]]] = []
    pending = [ast]
    while pending:
        node = pending.pop()
        children = ast_children(node)
        pending.extend(children)
        if node.get("kind") != "Crystal::Expressions":
            continue
        operators = [
            child for child in children
            if child.get("kind") == "Crystal::Call"
            and (child.get("fields") or {}).get("name") == "&"
        ]
        if len(operators) == 1:
            matches.append((node, operators[0]))
    require(len(matches) == 1, f"{label}: expected one direct MethodBody Expressions with the binary Call")
    return matches[0]


def ast_byte_span(node: dict[str, Any], label: str) -> tuple[int, int]:
    location = node.get("location")
    end_location = node.get("end_location")
    require(
        isinstance(location, dict)
        and type(location.get("byte_offset")) is int
        and isinstance(end_location, dict)
        and type(end_location.get("byte_offset")) is int,
        f"{label}: expected concrete AST location and end_location",
    )
    return location["byte_offset"], end_location["byte_offset"]


def one(nodes: list[dict[str, Any]], label: str) -> dict[str, Any]:
    require(len(nodes) == 1, f"expected one {label}, found {len(nodes)}")
    return nodes[0]


def reindex_dense(root: dict[str, Any]) -> None:
    counter = 0

    def visit(node: dict[str, Any]) -> None:
        nonlocal counter
        node["ref"] = counter
        counter += 1
        for child in node.get("children", []):
            visit(child)

    visit(root)


def expect_projection_rejection(
    normalizer: Any,
    label: str,
    source: bytes,
    root: dict[str, Any],
    expected_fragment: str,
) -> str:
    try:
        normalizer.project_candidate_tree(source, root)
    except normalizer.ProjectionError as error:
        message = str(error)
        require(expected_fragment in message, f"{label}: unexpected rejection: {message}")
        return message
    raise CheckError(f"{label}: projection accepted the mutant")


def validate_capture(
    evidence_root: Path,
    row: dict[str, Any],
    *,
    require_wire: bool,
) -> tuple[bytes, dict[str, Any], dict[str, Any] | None, dict[str, Any]]:
    case_id = row.get("id")
    require(type(case_id) is str, "case ID must be a string")
    input_raw = evidence_file(evidence_root, row.get("input"), row.get("input_sha256"), f"{case_id} input")
    input_json = json.loads(input_raw)
    require(type(input_json) is dict and set(input_json) == {"source", "source_sha256"}, f"{case_id}: malformed source fixture")
    require(type(input_json.get("source")) is str, f"{case_id}: source must be UTF-8 text")
    source = input_json["source"].encode("utf-8")
    require(sha256(source) == input_json.get("source_sha256") == row.get("source_sha256"), f"{case_id}: source identity mismatch")
    require(input_json["source"] == expected_source(case_id), f"{case_id}: source differs from the sealed corpus spelling")

    pin_raw = evidence_file(evidence_root, row.get("pin"), row.get("pin_sha256"), f"{case_id} Pin artifact")
    pin = json.loads(pin_raw)
    require(
        type(pin) is dict
        and pin.get("schema") == 1
        and pin.get("profile") == "source-span-receiver-shorthand-block-pin-ast-v1"
        and pin.get("projection_profile") == "receiver-shorthand-block-projection-v1"
        and pin.get("source_sha256") == sha256(source)
        and pin.get("source_bytes") == len(source)
        and pin.get("pin") == {
            "version": "1.21.1",
            "commit": PIN_COMMIT,
            "tree": PIN_TREE,
            "parse_mode": "Normal",
            "eof_checked": True,
        }
        and type(pin.get("node_count")) is int
        and type(pin.get("ast")) is dict,
        f"{case_id}: Pin full-AST identity is malformed or mismatched",
    )

    status = row.get("candidate_status")
    if not require_wire:
        require(status == "Unsupported" and row.get("candidate_wire") is None, f"{case_id}: expected tree-free Unsupported control")
        require(type(row.get("candidate_diagnostic")) is str and "Unsupported" in row["candidate_diagnostic"],
                f"{case_id}: Unsupported diagnostic is not recorded")
        return source, pin, None, input_json

    require(status == "Complete", f"{case_id}: candidate status must be Complete")
    wire_raw = evidence_file(
        evidence_root, row.get("candidate_wire"), row.get("candidate_wire_sha256"), f"{case_id} candidate wire"
    )
    wire = json.loads(wire_raw)
    require(
        type(wire) is dict
        and wire.get("schema") == 1
        and wire.get("candidate") == "AdamasV2"
        and type(wire.get("cases")) is list
        and len(wire["cases"]) == 1,
        f"{case_id}: candidate wire envelope is malformed",
    )
    candidate_row = wire["cases"][0]
    require(
        type(candidate_row) is dict
        and candidate_row.get("name") == "source-span"
        and candidate_row.get("status") == "Complete"
        and type(candidate_row.get("tree")) is dict
        and candidate_row["tree"].get("source_sha256") == sha256(source)
        and type(candidate_row["tree"].get("root")) is dict,
        f"{case_id}: candidate Complete tree has the wrong source identity",
    )
    return source, pin, candidate_row["tree"]["root"], input_json


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()
    manifest_path = args.manifest.resolve(strict=True)
    evidence_root = manifest_path.parent.resolve(strict=True)
    manifest_raw = manifest_path.read_bytes()
    manifest = json.loads(manifest_raw)
    require(
        type(manifest) is dict
        and manifest.get("schema") == 1
        and manifest.get("profile") == "receiver-shorthand-binary-projection-evidence-v1",
        "unsupported evidence manifest",
    )

    expected_ids = {
        f"{category}-{label}-{side}"
        for category in ("grouped", "bare")
        for label, _operator in OPERATORS
        for side in ("left", "right")
    } | EXTRA_POSITIVE_IDS
    case_rows = manifest.get("cases")
    require(type(case_rows) is list, "cases must be a list")
    indexed = {row.get("id"): row for row in case_rows if type(row) is dict}
    require(len(indexed) == len(case_rows) and set(indexed) == expected_ids,
            "positive corpus must contain exactly the 14-operator grouped/bare two-slot roster and five controls")
    controls = manifest.get("controls")
    require(type(controls) is list, "controls must be a list")
    control_index = {row.get("id"): row for row in controls if type(row) is dict}
    require(len(control_index) == len(controls) and set(control_index) == CONTROL_IDS,
            "controls must contain exactly the Not projection guard and numeric receiver-postfix control")

    normalizer = load_normalizer()
    parity_rows = []
    roots: dict[str, tuple[bytes, dict[str, Any], dict[str, Any], dict[str, Any]]] = {}
    for case_id in sorted(expected_ids):
        source, pin, candidate_root, _input = validate_capture(evidence_root, indexed[case_id], require_wire=True)
        require(candidate_root is not None, f"{case_id}: missing candidate root")
        projected = normalizer.project_candidate_tree(source, candidate_root)
        difference = normalizer.first_difference(projected["ast"], pin["ast"])
        require(difference is None, f"{case_id}: full-AST parity mismatch at {difference}")
        roots[case_id] = (source, pin, candidate_root, projected)
        parity_rows.append({"id": case_id, "candidate_nodes": projected["projected_node_count"], "pin_nodes": pin["node_count"]})

    # Transparent grouping removes only the direct MethodBody Paren node. The
    # MethodBody Expressions keeps the delimiter-inclusive envelope, while the
    # emitted operator Call retains its delimiter-exclusive source span.
    source, pin, _candidate_root, projected = roots["grouped-bitwise_and-left"]
    grouped_expr = b"(@values.map(&.positive?) & 0)"
    group_start = source.index(grouped_expr)
    group_end = group_start + len(grouped_expr)
    # Pin end_location is the final source byte, so these expected endpoints
    # are inclusive even though `group_end` is a Python half-open boundary.
    expected_body_span = (group_start, group_end - 1)
    expected_call_span = (group_start + 1, group_end - 2)
    pin_body, pin_call = direct_body_operator(pin["ast"], "Pin grouped-bitwise_and-left")
    candidate_body, candidate_call = direct_body_operator(
        projected["ast"], "candidate grouped-bitwise_and-left"
    )
    require(
        ast_byte_span(pin_body, "Pin MethodBody Expressions") == expected_body_span
        and ast_byte_span(candidate_body, "candidate MethodBody Expressions") == expected_body_span,
        "grouped-bitwise_and-left: MethodBody Expressions must preserve the authenticated delimiter span",
    )
    require(
        ast_byte_span(pin_call, "Pin binary Call") == expected_call_span
        and ast_byte_span(candidate_call, "candidate binary Call") == expected_call_span,
        "grouped-bitwise_and-left: binary Call must retain its delimiter-exclusive span",
    )

    # Not remains an existing Complete parser control. The current owner-plan
    # corridor rejects it before any unary-not projection selector is reached.
    not_source, _not_pin, not_root, _ = validate_capture(evidence_root, control_index["prefix-not-control"], require_wire=True)
    try:
        normalizer.project_candidate_tree(not_source, not_root)
    except normalizer.ProjectionError as error:
        require("shorthand owner is outside the direct method-body receiver corridor at Not" in str(error),
                f"prefix Not guard changed unexpectedly: {error}")
        not_guard = str(error)
    else:
        raise CheckError("prefix Not projection guard accepted the existing Complete control")
    _numeric_source, _numeric_pin, _numeric_root, _ = validate_capture(
        evidence_root, control_index["numeric-postfix-control"], require_wire=False
    )

    mutants: list[dict[str, str]] = []

    def attack(label: str, source: bytes, root: dict[str, Any], expected_fragment: str) -> None:
        message = expect_projection_rejection(normalizer, label, source, root, expected_fragment)
        mutants.append({"id": label, "rejection": message})

    # A source-authenticated group cannot hide an unrepresented operator and
    # right operand by replacing its sole child with only the receiver call.
    source, _pin, original_root, _projected = roots["grouped-plus-left"]
    mutant = copy.deepcopy(original_root)
    owner = one([n for n in walk(mutant) if n.get("call_form") == "ReceiverParenthesizedShorthand"], "shorthand owner")
    group = one([n for n in walk(mutant) if n.get("kind") == "ExpressionsParen"], "outer group")
    group["children"] = [copy.deepcopy(owner)]
    reindex_dense(mutant)
    attack("group-hidden-binary-syntax", source, mutant, "ExpressionsParen must own exact delimiters")

    # The Or token must match the source bytes exactly even when the alternate
    # token has the same length and the rest of the candidate tree is unchanged.
    source, _pin, root, _projected = roots["grouped-logical_or-left"]
    token_at = source.find(b"||")
    require(token_at >= 0 and source.find(b"||", token_at + 2) < 0, "logical-or fixture lacks one exact token")
    changed_source = source[:token_at] + b"&&" + source[token_at + 2:]
    attack("or-source-token-changed-to-and", changed_source, copy.deepcopy(root), "Or must own its exact || token")

    # The guard is symmetric: And must reject the same-shaped || token.
    source, _pin, root, _projected = roots["grouped-logical_and-left"]
    token_at = source.find(b"&&")
    require(token_at >= 0 and source.find(b"&&", token_at + 2) < 0, "logical-and fixture lacks one exact token")
    changed_source = source[:token_at] + b"||" + source[token_at + 2:]
    attack("and-source-token-changed-to-or", changed_source, copy.deepcopy(root), "And must own its exact && token")

    # Changing the source delimiter is rejected by the existing whole-source
    # named-call index before the shorthand group guard is reached.
    source, _pin, root, _projected = roots["grouped-plus-left"]
    opening = source.index(b"    (", source.index(b"def probe")) + 4
    changed_source = source[:opening] + b"[" + source[opening + 1:]
    attack(
        "group-opening-source-mutated-source-index-guard",
        changed_source,
        copy.deepcopy(root),
        "NamedCallSourceIndexUnavailable",
    )

    # The group's source interval is authenticated before projection. Shift the
    # candidate start onto its child so it no longer owns the opening delimiter.
    source, _pin, root, _projected = roots["grouped-plus-left"]
    mutant = copy.deepcopy(root)
    group = one([n for n in walk(mutant) if n.get("kind") == "ExpressionsParen"], "outer group")
    group["span"][0] += 1
    attack("group-opening-delimiter-span-mutated", source, mutant, "ExpressionsParen must own exact delimiters")

    # Ordinary binary operators require horizontal-only gaps on both sides;
    # changing one space to newline preserves every source offset.
    source, _pin, root, _projected = roots["grouped-plus-left"]
    before = source.replace(b" + ", b"\n+ ", 1)
    after = source.replace(b" + ", b" +\n", 1)
    require(before != source and after != source and len(before) == len(source) == len(after), "plus gap controls malformed")
    attack("plus-newline-before-token", before, copy.deepcopy(root), "Operator Call must own one exact source token")
    attack("plus-newline-after-token", after, copy.deepcopy(root), "Operator Call must own one exact source token")

    # The horizontal-before rule also applies to &&; its supported continuation
    # after the token remains covered by grouped-continuation parity above.
    source, _pin, root, _projected = roots["grouped-logical_and-left"]
    before = source.replace(b" && ", b"\n&& ", 1)
    require(before != source and len(before) == len(source), "logical-and leading-gap control malformed")
    attack("logical-and-newline-before-token", before, copy.deepcopy(root), "And must own its exact && token")

    # Or is horizontal-only on both sides of ||, while the && continuation
    # policy above remains syntax-trivia after the token.
    source, _pin, root, _projected = roots["grouped-logical_or-left"]
    before = source.replace(b" || ", b"\n|| ", 1)
    after = source.replace(b" || ", b" ||\n", 1)
    require(before != source and after != source and len(before) == len(source) == len(after), "logical-or gap controls malformed")
    attack("logical-or-newline-before-token", before, copy.deepcopy(root), "Or must own its exact || token")
    attack("logical-or-newline-after-token", after, copy.deepcopy(root), "Or must own its exact || token")

    # Crystal's owner validator requires horizontal-only gaps for << as well;
    # changing one space to newline preserves all byte offsets.
    source, _pin, root, _projected = roots["grouped-shift_left-left"]
    before = source.replace(b" << ", b"\n<< ", 1)
    after = source.replace(b" << ", b" <<\n", 1)
    require(before != source and after != source and len(before) == len(source) == len(after), "shift-left gap controls malformed")
    attack("shift-left-newline-before-token", before, copy.deepcopy(root), "Operator Call must own one exact source token")
    attack("shift-left-newline-after-token", after, copy.deepcopy(root), "Operator Call must own one exact source token")
    comment_gap = source.replace(b" << ", b" # gap\n<< ", 1)
    require(comment_gap != source, "shift-left comment-gap fixture malformed")
    attack("shift-left-comment-gap-before-token", comment_gap, copy.deepcopy(root), "Operator Call must own one exact source token")

    # Assignment permits shorthand only on its value side.
    source, _pin, root, _projected = roots["target-exact"]
    mutant = copy.deepcopy(root)
    assignment = one([n for n in walk(mutant) if n.get("kind") == "Assign"], "assignment")
    require(len(assignment.get("children", [])) == 2, "target assignment must have two ordered operands")
    assignment["children"][0], assignment["children"][1] = assignment["children"][1], assignment["children"][0]
    attack("assignment-shorthand-moved-to-target-slot", source, mutant, "only in a local assignment value")

    # Operator Call metadata cannot disagree with the exact source token.
    source, _pin, root, _projected = roots["grouped-plus-left"]
    mutant = copy.deepcopy(root)
    plus = one([n for n in walk(mutant) if n.get("kind") == "Call" and n.get("call_form") == "Operator"], "operator call")
    plus["name"] = "-"
    attack("operator-call-name-mutated", source, mutant, "Operator Call must own one exact source token")

    provenance = manifest.get("execution_index")
    require(type(provenance) is dict, "execution_index must identify separately retained SUP03 lineage")
    provenance_raw = evidence_file(
        evidence_root,
        provenance.get("path"),
        provenance.get("sha256"),
        "SUP03 execution index",
    )
    _ = provenance_raw  # Hash presence is checked; receipt semantics remain an external audit.

    report = {
        "schema": 1,
        "claim": "full-ast-artifact-parity",
        "execution_provenance": "separately-indexed; this checker does not authenticate SUP03 receipts",
        "manifest_sha256": sha256(manifest_raw),
        "positive_case_count": len(parity_rows),
        "full_ast_parity_rows": parity_rows,
        "guard_mutant_count": len(mutants),
        "guard_mutants": mutants,
        "prefix_not_complete_control": {
            "candidate_status": "Complete",
            "projection": "refused by existing owner-plan corridor before unary-not selection",
            "guard": not_guard,
        },
        "numeric_receiver_postfix_control": {
            "candidate_status": "Unsupported",
            "tree": None,
            "parity_claim": "none",
        },
    }
    encoded = (json.dumps(report, sort_keys=True, indent=2) + "\n").encode("utf-8")
    if args.report:
        args.report.write_bytes(encoded)
    print(encoded.decode("utf-8"), end="")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except CheckError as error:
        print(f"ERROR: {error}", file=sys.stderr)
        raise SystemExit(1)
