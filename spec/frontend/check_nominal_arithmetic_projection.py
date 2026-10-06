#!/usr/bin/env python3
"""Focused full-AST projection checks for nominal arithmetic operators."""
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
FIXTURE_DIR = ROOT / "spec/frontend/fixtures/parser_nominal_arithmetic"
FIXTURE_SET_SHA256 = "f5c5017325cb9d2d487727438a95b15a4203c3f2d6323eb03f1799161f57e782"
ROW_IDS = (
    "nominal_precedence",
    "nominal_grouped_arguments",
    "nominal_unary_spaced",
    "nominal_signed_rhs_product",
    "nominal_signed_rhs_receiver",
    "nominal_signed_chain_and_newline_reset",
    "nominal_typed_default_arithmetic",
    "nominal_classvar_compound_rhs",
    "nominal_property_arithmetic",
    "nominal_unbound_minus_signed",
    "nominal_unbound_minus_spaced",
    "nominal_unbound_star_tight",
    "nominal_unbound_star_spaced",
    "nominal_receiver_minus_signed",
    "nominal_receiver_minus_spaced",
    "nominal_receiver_star_tight",
    "nominal_receiver_star_spaced",
    "nominal_local_minus_signed",
    "nominal_local_minus_spaced",
    "nominal_local_star_tight",
    "nominal_local_star_spaced",
    "nominal_completed_call_minus",
    "nominal_completed_call_product",
    "nominal_completed_receiver_minus",
    "nominal_completed_receiver_product",
    "nominal_call_argument_minus",
)
# These immutable capture identities are lineage only. This checker deliberately
# labels the candidate capture historical; current-source qualification is a
# separate closure check and must not be inferred from an old wire comparison.
PIN_CORPUS_SHA256 = "35c8cc3070be61853fc083dac2fc32a297d13acdb3bbebf7a12dfd470f9e8f5f"
PIN_RESULT_SHA256 = "6cf1a918b22a21232c38368dd0cb9d95611d027821629dbfd7d481653aae1eb8"
CAPTURE_RECORD_SHA256 = "c1896ddaf595236ce001d94ea592c5b4a0203bf94dbfce392a9bd9c33a2968af"
CAPTURE_DEFAULT = ROOT / ".cache/oracle/verification/decimal-vertical/nominal-arithmetic/candidate-full-ast-v1/runs/nominal-arithmetic-candidate-full-ast-20261006-01"
PIN_COMMIT = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
spec = importlib.util.spec_from_file_location("source_span_pin_normalizer", NORMALIZER_PATH)
if spec is None or spec.loader is None:
    raise SystemExit("cannot load SourceSpan pin normalizer")
normalizer = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = normalizer
spec.loader.exec_module(normalizer)


def walk(node: dict[str, Any]):
    yield node
    for child in node.get("children", []):
        yield from walk(child["node"])


def walk_raw(node: dict[str, Any]):
    """Walk the flat source-span wire shape, whose children are raw nodes."""
    yield node
    for child in node.get("children", []):
        yield from walk_raw(child)


def unary_raw(source: bytes, pin_node: dict[str, Any]) -> dict[str, Any]:
    fields = pin_node["fields"]
    name = fields["name"]
    if name not in {"+", "-"} or fields.get("has_obj") is not True:
        raise AssertionError("fixture node is not a receiver unary +/- Call")
    children = pin_node["children"]
    if len(children) != 1 or children[0]["edge"] != "obj":
        raise AssertionError("unary fixture Call must have exactly one obj child")
    operand = children[0]["node"]
    if operand["kind"] != "Crystal::NumberLiteral":
        raise AssertionError("focused unary fixture requires a NumberLiteral operand")
    start = pin_node["location"]["byte_offset"]
    operand_start = operand["location"]["byte_offset"]
    operand_end = operand["end_location"]["byte_offset"] + 1
    raw_spelling = source[operand_start:operand_end].decode("ascii")
    return {
        "ref": 0,
        "kind": "Call",
        "span": [start, operand_end],
        "name": name,
        "call_form": "Operator",
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": [
            {
                "ref": 1,
                "kind": "NumberLiteral",
                "span": [operand_start, operand_end],
                "value": str(operand["fields"]["value"]),
                "integer_literal": {
                    "kind": "Decimal",
                    "value": int(raw_spelling),
                    "raw_spelling": raw_spelling,
                },
                "children": [],
            }
        ],
    }


def check_replay_wrapper_shapes() -> int:
    compat = normalizer._pin_location_compat_module()

    def literal(source: bytes, start: int, end: int) -> dict[str, Any]:
        spelling = source[start:end].decode("ascii")
        return {
            "kind": "NumberLiteral",
            "span": [start, end],
            "integer_literal": {
                "kind": "Decimal",
                "value": int(spelling),
                "raw_spelling": spelling,
            },
        }

    source = b"10-2*3"
    product = {
        "kind": "Call",
        "span": [3, 6],
        "name": "*",
        "call_form": "Operator",
        "children": [literal(source, 3, 4), literal(source, 5, 6)],
    }
    event = compat.leading_decimal_replay(
        source,
        3,
        product,
        lambda node: tuple(node["span"]),
        lambda node: node["kind"],
    )
    if event != compat.SignedDecimalReplay(1, 3, 1):
        raise AssertionError(f"flat candidate-wire product receiver was not followed: {event!r}")

    receiver_source = b"10-2.to_i32"
    receiver = {
        "kind": "Call",
        "span": [3, len(receiver_source)],
        "name": "to_i32",
        "call_form": "Receiver",
        "children": [literal(receiver_source, 3, 4)],
    }
    event = compat.leading_decimal_replay(
        receiver_source,
        3,
        receiver,
        lambda node: tuple(node["span"]),
        lambda node: node["kind"],
    )
    if event != compat.SignedDecimalReplay(1, 3, 1):
        raise AssertionError(f"flat candidate-wire receiver was not followed: {event!r}")

    projected = {
        "location": {"filename": "probe.cr", "line": 1, "column": 8, "byte_offset": 7},
        "earlier": {"filename": "probe.cr", "line": 1, "column": 4, "byte_offset": 3},
    }
    compat.apply_signed_decimal_replays(
        projected,
        b"1-22-333xx",
        [compat.SignedDecimalReplay(1, 5, 3), compat.SignedDecimalReplay(1, 2, 2)],
    )
    if projected["location"]["byte_offset"] != 12 or projected["location"]["column"] != 13:
        raise AssertionError("replay events were not sorted and cumulatively applied")
    if projected["earlier"]["byte_offset"] != 5 or projected["earlier"]["column"] != 6:
        raise AssertionError("earlier location received an incorrect replay shift")
    return 3


def with_id_base(node: dict[str, Any], base: int) -> dict[str, Any]:
    result = copy.deepcopy(node)
    result["id"] += base
    for child in result["children"]:
        child["node"] = with_id_base(child["node"], base)
    return result


def candidate_projector(source: bytes, *, property_mode: bool = False):
    return normalizer.SourceSpanProjector(
        source,
        def_field_schema="call-block-full-ast-v1",
        ast_field_schema="generic-types-v2",
        property_schema="property-nominal-v1" if property_mode else None,
    )


def require_projection_rejection(source: bytes, root: dict[str, Any], label: str) -> None:
    try:
        candidate_projector(source).project(root)
    except normalizer.ProjectionError:
        return
    raise AssertionError(f"actual candidate wire mutation was projected: {label}")


def load_fixture_set() -> tuple[dict[str, dict[str, Any]], str]:
    fixture_paths = sorted(FIXTURE_DIR.glob("*.json"))
    expected_names = {f"{row_id}.json" for row_id in ROW_IDS}
    if {path.name for path in fixture_paths} != expected_names:
        raise AssertionError("tracked arithmetic fixture roster differs from the frozen 26-row corpus")
    digest = hashlib.sha256()
    fixtures: dict[str, dict[str, Any]] = {}
    for path in fixture_paths:
        raw = path.read_bytes()
        digest.update(path.name.encode("utf-8"))
        digest.update(b"\0")
        digest.update(raw)
        digest.update(b"\n")
        fixture = json.loads(raw)
        row_id = path.stem
        source = fixture.get("source")
        pin = fixture.get("pin")
        if (
            fixture.get("schema") != 1
            or not isinstance(source, str)
            or not isinstance(pin, dict)
            or fixture.get("source_sha256") != hashlib.sha256(source.encode("utf-8")).hexdigest()
            or pin.get("parse_status") != "accepted"
            or pin.get("parse_mode") != "Normal"
            or pin.get("commit") != PIN_COMMIT
            or not isinstance(pin.get("ast"), dict)
            or pin.get("node_count") != sum(1 for _ in walk(pin["ast"]))
        ):
            raise AssertionError(f"invalid tracked Pin AST fixture: {path.name}")
        if fixture.get("profile") != "source-span":
            raise AssertionError(f"unexpected fixture profile for {row_id}")
        fixtures[row_id] = fixture
    fixture_set_digest = digest.hexdigest()
    if fixture_set_digest != FIXTURE_SET_SHA256:
        raise AssertionError("tracked 26-fixture aggregate digest changed")
    return fixtures, fixture_set_digest


def compare_captured_full_trees(candidate_dir: Path) -> tuple[int, int, int]:
    """Compare historical candidate wires against tracked full-Pin AST fixtures."""
    record_path = candidate_dir / "record.json"
    record_bytes = record_path.read_bytes()
    if hashlib.sha256(record_bytes).hexdigest() != CAPTURE_RECORD_SHA256:
        raise AssertionError("candidate capture record differs from the authenticated bounded run")
    record = json.loads(record_bytes)
    fixtures, _ = load_fixture_set()
    if (
        record.get("label") != "nominal-arithmetic-candidate-full-ast-20261006-01"
        or record.get("inputs_stable") is not True
        or record.get("before") != record.get("after")
        or record.get("row_count") != 26
        or record.get("expected_status_counts_observed") is not False
    ):
        raise AssertionError("candidate capture record is not the stable measured 26-row run")
    if len(record.get("rows", [])) != len(ROW_IDS):
        raise AssertionError("historical candidate record does not contain the frozen 26 rows")

    complete_count = 0
    unsupported_count = 0
    pin_nodes = 0
    expected_unsupported_id = "nominal_receiver_minus_signed"
    if tuple(row.get("id") for row in record["rows"]) != ROW_IDS:
        raise AssertionError("historical candidate row order differs from the frozen fixture roster")
    for row_id, candidate_row in zip(ROW_IDS, record["rows"], strict=True):
        fixture = fixtures[row_id]
        pin_row = fixture["pin"]
        source_text = fixture["source"]
        source = source_text.encode("utf-8")
        source_sha = hashlib.sha256(source).hexdigest()
        if (
            candidate_row.get("id") != row_id
            or fixture.get("source_sha256") != source_sha
            or candidate_row.get("source_sha256") != source_sha
            or candidate_row.get("source_bytes") != len(source)
        ):
            raise AssertionError(f"source/corpus identity mismatch for {row_id}")
        wire_path = candidate_dir / "rows" / row_id / "candidate-wire.json"
        wire_bytes = wire_path.read_bytes()
        if (
            len(wire_bytes) != candidate_row.get("candidate_wire_bytes")
            or hashlib.sha256(wire_bytes).hexdigest() != candidate_row.get("candidate_wire_sha256")
            or candidate_row.get("candidate_wire_path") != str(wire_path.resolve())
        ):
            raise AssertionError(f"candidate wire identity mismatch for {row_id}")
        wire = json.loads(wire_bytes)
        cases = wire.get("cases")
        if wire.get("schema") != 1 or wire.get("candidate") != "AdamasV2" or not isinstance(cases, list) or len(cases) != 1:
            raise AssertionError(f"invalid candidate wire envelope for {row_id}")
        case = cases[0]
        if case.get("name") != "source-span" or case.get("status") != candidate_row.get("status"):
            raise AssertionError(f"candidate case/result mismatch for {row_id}")

        if candidate_row.get("status") == "Unsupported":
            unsupported_count += 1
            issue_range = candidate_row.get("issue_range")
            if (
                row_id != expected_unsupported_id
                or pin_row.get("parse_status") != "accepted"
                or not isinstance(pin_row.get("ast"), dict)
                or candidate_row.get("issue") != "UnsupportedSyntax"
                or candidate_row.get("issue_message") != "signed argument call syntax is outside the method expression slice"
                or type(issue_range) is not list
                or len(issue_range) != 2
                or not all(type(point) is int for point in issue_range)
                or not (0 <= issue_range[0] < issue_range[1] <= len(source))
                or source[issue_range[0]:issue_range[1]] != b"-"
                or candidate_row.get("tree_present") is not False
                or case.get("tree") is not None
            ):
                raise AssertionError(f"unexpected Unsupported candidate outcome for {row_id}")
            continue

        if candidate_row.get("status") != "Complete" or candidate_row.get("tree_present") is not True:
            raise AssertionError(f"unrecognized candidate status for {row_id}")
        tree = case.get("tree")
        if (
            not isinstance(tree, dict)
            or tree.get("source_sha256") != source_sha
            or tree.get("node_count") != candidate_row.get("node_count")
            or not isinstance(tree.get("root"), dict)
        ):
            raise AssertionError(f"candidate tree/source envelope mismatch for {row_id}")

        fixture_path = FIXTURE_DIR / f"{row_id}.json"
        result = normalizer.compare_files(
            wire_path,
            fixture_path,
            def_field_schema="call-block-full-ast-v1",
            ast_field_schema="generic-types-v2",
            property_schema="property-nominal-v1" if row_id == "nominal_property_arithmetic" else None,
        )
        if result["projected_node_count"] != pin_row["node_count"]:
            raise AssertionError(f"projected node count differs for {row_id}")
        complete_count += 1
        pin_nodes += pin_row["node_count"]

    if complete_count != 25 or unsupported_count != 1:
        raise AssertionError(f"measured status census changed: Complete={complete_count}, Unsupported={unsupported_count}")
    return complete_count, unsupported_count, pin_nodes


def check_actual_wire_mutations(candidate_dir: Path) -> dict[str, int]:
    """Exercise source and metadata rejection on actual serialized candidate nodes."""
    unary_path = candidate_dir / "rows/nominal_unary_spaced/candidate-wire.json"
    unary_wire = json.loads(unary_path.read_text())
    unary_case = unary_wire["cases"][0]
    unary_root = unary_case["tree"]["root"]
    fixtures, _ = load_fixture_set()
    unary_source = fixtures["nominal_unary_spaced"]["source"].encode("utf-8")
    unary_calls = [
        node for node in walk_raw(unary_root)
        if node.get("kind") == "Call" and node.get("call_form") == "Operator"
        and node.get("name") in {"+", "-"} and len(node.get("children", [])) == 1
    ]
    if len(unary_calls) != 2:
        raise AssertionError(f"expected two actual raw unary calls, found {len(unary_calls)}")
    for call_index, call in enumerate(unary_calls):
        for key, value in (
            ("value", "forged"),
            ("integer_literal", {"kind": "Decimal", "raw_spelling": "1", "value": 1}),
            ("end_span", list(call["span"])),
            ("visibility", "Public"),
            ("name_span", [call["span"][0], call["span"][0] + 1]),
        ):
            forged_root = copy.deepcopy(unary_root)
            target = next(node for node in walk_raw(forged_root) if node.get("ref") == call["ref"])
            target[key] = value
            require_projection_rejection(unary_source, forged_root, f"unary-{call_index}-{key}")

    precedence_path = candidate_dir / "rows/nominal_precedence/candidate-wire.json"
    precedence_wire = json.loads(precedence_path.read_text())
    precedence_root = precedence_wire["cases"][0]["tree"]["root"]
    precedence_source = fixtures["nominal_precedence"]["source"].encode("utf-8")
    number = next(node for node in walk_raw(precedence_root) if node.get("kind") == "NumberLiteral")
    source_spelling = number["integer_literal"]["raw_spelling"]

    forged_root = copy.deepcopy(precedence_root)
    target = next(node for node in walk_raw(forged_root) if node.get("ref") == number["ref"])
    target["value"] = "9" if source_spelling != "9" else "8"
    require_projection_rejection(precedence_source, forged_root, "decimal-raw-value-source-mismatch")

    forged_root = copy.deepcopy(precedence_root)
    target = next(node for node in walk_raw(forged_root) if node.get("ref") == number["ref"])
    target["integer_literal"]["value"] += 1
    require_projection_rejection(precedence_source, forged_root, "decimal-typed-value-source-mismatch")

    binary = next(
        node for node in walk_raw(precedence_root)
        if node.get("kind") == "Call" and node.get("call_form") == "Operator"
        and node.get("name") in {"+", "-", "*"} and len(node.get("children", [])) == 2
    )
    forged_root = copy.deepcopy(precedence_root)
    target = next(node for node in walk_raw(forged_root) if node.get("ref") == binary["ref"])
    target["children"].reverse()
    require_projection_rejection(precedence_source, forged_root, "binary-child-order")

    return {
        "unary_payload_metadata_mutations_rejected": len(unary_calls) * 5,
        "decimal_source_typed_value_mutations_rejected": 2,
        "binary_child_order_mutations_rejected": 1,
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--fixture",
        type=Path,
        default=ROOT / "spec/frontend/fixtures/parser_nominal_arithmetic/nominal_unary_spaced.json",
    )
    parser.add_argument("--candidate-dir", type=Path, default=CAPTURE_DEFAULT)
    args = parser.parse_args()

    fixture_bytes = args.fixture.read_bytes()
    fixture = json.loads(fixture_bytes)
    source = fixture["source"].encode("utf-8")
    if hashlib.sha256(source).hexdigest() != fixture["source_sha256"]:
        raise AssertionError("fixture source digest mismatch")
    if fixture["pin"]["parse_mode"] != "Normal" or fixture["pin"]["commit"] != "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef":
        raise AssertionError("fixture is not bound to the admitted Pin parser")

    unary_nodes = [
        node for node in walk(fixture["pin"]["ast"])
        if node["kind"] == "Crystal::Call"
        and node["fields"].get("name") in {"+", "-"}
        and node["fields"].get("has_obj") is True
        and len(node["children"]) == 1
    ]
    if len(unary_nodes) != 2:
        raise AssertionError(f"expected the fixture's two unary Calls, found {len(unary_nodes)}")

    for expected in unary_nodes:
        raw = unary_raw(source, expected)
        projected = normalizer.SourceSpanProjector(
            source,
            def_field_schema="call-block-full-ast-v1",
            ast_field_schema="generic-types-v2",
        ).emit(raw).node
        projected = with_id_base(projected, expected["id"])
        difference = normalizer.first_difference(projected, expected)
        if difference:
            raise AssertionError(f"unary {expected['fields']['name']} projection differs: {difference}")

        forged = copy.deepcopy(raw)
        forged["name_span"] = [raw["span"][0], raw["span"][0] + 1]
        try:
            normalizer.SourceSpanProjector(
                source,
                def_field_schema="call-block-full-ast-v1",
                ast_field_schema="generic-types-v2",
            ).emit(forged)
        except normalizer.ProjectionError:
            pass
        else:
            raise AssertionError("unary Operator candidate accepted a forbidden nonnil name_span")

    replay_checks = check_replay_wrapper_shapes()
    complete_count, unsupported_count, full_ast_nodes = compare_captured_full_trees(args.candidate_dir)
    mutation_counts = check_actual_wire_mutations(args.candidate_dir)

    print(json.dumps({
        "status": "passed",
        "candidate_capture_scope": "historical-only; current Crystal source freshness is checked separately",
        "fixture": str(args.fixture.relative_to(ROOT)),
        "fixture_sha256": hashlib.sha256(fixture_bytes).hexdigest(),
        "source_sha256": fixture["source_sha256"],
        "unary_calls": len(unary_nodes),
        "unary_nonnil_name_span_mutations_rejected": len(unary_nodes),
        "replay_wrapper_checks": replay_checks,
        "pin_nodes": fixture["pin"]["node_count"],
        "candidate_capture_record_sha256": CAPTURE_RECORD_SHA256,
        "pin_capture_lineage": {
            "corpus_sha256": PIN_CORPUS_SHA256,
            "result_sha256": PIN_RESULT_SHA256,
        },
        "tracked_fixture_count": len(ROW_IDS),
        "tracked_fixture_set_sha256": FIXTURE_SET_SHA256,
        "captured_complete_rows_compared": complete_count,
        "captured_unsupported_rows_checked": unsupported_count,
        "captured_full_ast_pin_nodes": full_ast_nodes,
        **mutation_counts,
    }, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
