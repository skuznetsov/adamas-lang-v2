#!/usr/bin/env python3
"""Compare captured receiver-keyword trees with archived Pin ASTs."""
from __future__ import annotations

import argparse
import copy
import hashlib
import importlib.util
import json
import re
import sys
from collections import Counter
from pathlib import Path
from typing import Any

ROOT = next(p for p in Path(__file__).resolve().parents if (p / "src/adamas_v2/frontend").is_dir())
NORMALIZER = ROOT / "tools/candidate/source_span_pin_normalizer.py"
PIN_FIXTURE_DEFAULT = ROOT / "spec/frontend/fixtures/keyword_member_receiver_pin_ast_v1.json"
CANDIDATE_FIXTURE_DEFAULT = ROOT / "spec/frontend/fixtures/keyword_member_receiver_candidate_green03_v1.json"
PIN_FIXTURE_SHA256 = "c7d1fb138f5e5c5f6ae284ae28b07d296c038e61e71a8c34ada87eb969fb567b"
CANDIDATE_FIXTURE_SHA256 = "f3034b873d67a68e36458562e559cb052ebfef94d27dd211e5f6acf87f8f8a7b"
NORMALIZER_SHA256 = "1db319663e17e4c12c82318236e5a4deeffdacb6eb2026624f84daefeeaea0e3"
CALL_LINE = re.compile(
    rb"(?m)^([ \t]*)(receiver)([ \t]*)\.([ \t]*)([A-Za-z_][A-Za-z0-9_]*)([ \t]*)(\(\))?([ \t]*)$"
)
GUARD_IDS = {
    "bare_select_control",
    "real_nominal_prefix_resolver_witness",
    "special_as_cast",
    "special_is_a_question",
    "special_responds_to_question",
}
RETURN_ID = "bare_return_control"


def require(condition: bool, message: str) -> None:
    if not condition:
        raise RuntimeError(message)


def sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def load_json(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def node_walk(node: dict[str, Any]):
    yield node
    for child in node.get("children", []):
        yield from node_walk(child)


def pin_walk(node: dict[str, Any]):
    yield node
    for child in node.get("children", []):
        yield from pin_walk(child["node"])


def rows(document: dict[str, Any]) -> dict[str, dict[str, Any]]:
    cases = document.get("cases")
    require(isinstance(cases, list), "fixture cases must be a list")
    indexed = {case.get("id"): case for case in cases if isinstance(case, dict)}
    require(len(indexed) == len(cases), "fixture IDs must be unique")
    return indexed


def load_normalizer() -> Any:
    spec = importlib.util.spec_from_file_location("keyword_member_source_span_normalizer", NORMALIZER)
    require(spec is not None and spec.loader is not None, "cannot load the existing source-span projector")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def validate_call(
    normalizer: Any, source: bytes, root: dict[str, Any], pin_ast: dict[str, Any], label: str
) -> dict[str, Any]:
    matches = list(CALL_LINE.finditer(source))
    require(len(matches) == 1, f"{label}: source lacks exactly one receiver-dot member expression")
    match = matches[0]
    calls = [node for node in node_walk(root) if node.get("kind") == "Call"]
    require(len(calls) == 1, f"{label}: expected exactly one Call")
    call = calls[0]
    name_start, name_end = match.start(5), match.end(5)
    receiver_start, receiver_end = match.start(2), match.end(2)
    call_end = match.end(7) if match.group(7) else name_end
    require(call.get("name") == match.group(5).decode("ascii"), f"{label}: Call name is not source-owned")
    require(call.get("name_span") == [name_start, name_end], f"{label}: name_span is not source-owned")
    require(call.get("span") == [receiver_start, call_end], f"{label}: Call span is not source-owned")
    require(re.fullmatch(rb"[ \t]*\.[ \t]*", source[receiver_end:name_start]) is not None,
            f"{label}: source receiver-dot corridor is malformed")
    expected_form = "ReceiverParenthesized" if match.group(7) else "Receiver"
    require(call.get("call_form") == expected_form, f"{label}: Call form differs from source punctuation")
    children = call.get("children", [])
    require(len(children) == 1 and children[0].get("kind") == "Var"
            and children[0].get("name") == "receiver"
            and children[0].get("span") == [receiver_start, receiver_end],
            f"{label}: Call does not own exactly its source receiver")
    projected = normalizer.SourceSpanProjector(
        source, def_field_schema="call-block-full-ast-v1", ast_field_schema="generic-types-v2"
    ).project(root)["ast"]
    difference = normalizer.first_difference(projected, pin_ast)
    require(difference is None, f"{label}: full Call tree differs from Pin: {difference}")
    return call


def exact_return(
    normalizer: Any, source: bytes, root: dict[str, Any], pin_ast: dict[str, Any], label: str
) -> tuple[dict[str, Any], dict[str, Any]]:
    match = re.search(rb"(?m)^[ \t]*(return)([ \t]+)(receiver)[ \t]*$", source)
    require(match is not None, f"{label}: source lacks the measured Return expression")
    return_nodes = [node for node in node_walk(root) if node.get("kind") == "Return"]
    require(len(return_nodes) == 1, f"{label}: expected exactly one Return wire node")
    return_wire = return_nodes[0]
    children = return_wire.get("children", [])
    receiver_span = [match.start(3), match.end(3)]
    require(return_wire.get("span") == [match.start(1), match.end(3)], f"{label}: Return span is not source-owned")
    require(len(children) == 1 and children[0].get("kind") == "Var"
            and children[0].get("name") == "receiver" and children[0].get("span") == receiver_span,
            f"{label}: Return does not own exactly its source receiver")
    projected = normalizer.SourceSpanProjector(
        source, def_field_schema="call-block-full-ast-v1", ast_field_schema="generic-types-v2"
    ).project(root)["ast"]
    projected_returns = [node for node in pin_walk(projected) if node.get("kind") == "Crystal::Return"]
    pin_returns = [node for node in pin_walk(pin_ast) if node.get("kind") == "Crystal::Return"]
    require(len(projected_returns) == len(pin_returns) == 1, f"{label}: expected one projected and Pin Return")
    require(pin_returns[0].get("fields") == {"has_exp": True}, f"{label}: measured Pin has_exp changed")
    # The existing generic-v2 projector omits has_exp. Derive only this field,
    # after validating the exact source Return and its one source-owned child.
    projected_returns[0]["fields"] = {"has_exp": len(children) == 1}
    difference = normalizer.first_difference(projected, pin_ast)
    require(difference is None, f"{label}: full Return tree differs from Pin: {difference}")
    return projected, return_wire


def candidate_cases(path: Path | None, archive: dict[str, Any]) -> tuple[dict[str, Any], dict[str, Any]]:
    if path is None:
        return archive, {case["id"]: case for case in archive["cases"]}
    document = load_json(path)
    require(document.get("candidate") == "AdamasV2", "candidate result identity mismatch")
    require(document.get("corpus_sha256") == archive["provenance"]["corpus_sha256"], "candidate corpus binding mismatch")
    require(document.get("case_count") == 69, "candidate result row count mismatch")
    require(document.get("ast_selector_count") == 68, "candidate result AST-selector count mismatch")
    return document, rows(document)


def validate_row_shape(row: dict[str, Any], source_row: dict[str, Any], label: str) -> None:
    require(row.get("source_sha256") == source_row["source_sha256"], f"{label}: source hash mismatch")
    require(row.get("source_bytes") == source_row["source_bytes"], f"{label}: source byte count mismatch")
    status = row.get("candidate_status")
    ast = row.get("candidate_ast")
    if status == "Complete":
        require(isinstance(ast, dict), f"{label}: Complete row lacks AST")
        require(ast.get("source_sha256") == source_row["source_sha256"], f"{label}: AST source hash mismatch")
        require(ast.get("node_count") == len(list(node_walk(ast["root"]))), f"{label}: AST node count mismatch")
    else:
        require(ast is None, f"{label}: non-Complete row carries AST")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pin-fixture", type=Path, default=PIN_FIXTURE_DEFAULT)
    parser.add_argument("--candidate-archive", type=Path, default=CANDIDATE_FIXTURE_DEFAULT)
    parser.add_argument("--candidate-result", type=Path, help="optional captured candidate.result.json")
    args = parser.parse_args()

    pin_hash = sha(args.pin_fixture.read_bytes())
    archive_hash = sha(args.candidate_archive.read_bytes())
    require(pin_hash == PIN_FIXTURE_SHA256, "Pin fixture identity mismatch")
    require(archive_hash == CANDIDATE_FIXTURE_SHA256, "archived candidate fixture identity mismatch")
    require(sha(NORMALIZER.read_bytes()) == NORMALIZER_SHA256, "existing projector source changed")
    pin_doc = load_json(args.pin_fixture)
    archive_doc = load_json(args.candidate_archive)
    require(pin_doc.get("profile") == "keyword-member-pin-ast-fixture-v1", "Pin fixture profile mismatch")
    require(pin_doc.get("status") == "archived Pin AST baseline; not a current parser claim", "Pin fixture claim boundary mismatch")
    require(archive_doc.get("profile") == "keyword-member-candidate-archived-capture-v1", "candidate archive profile mismatch")
    require(archive_doc.get("status") == "archived GREEN03 candidate capture; not a current parser claim", "candidate archive claim boundary mismatch")
    require(pin_doc.get("provenance", {}).get("corpus_sha256") == archive_doc.get("provenance", {}).get("corpus_sha256"),
            "Pin/candidate fixture corpus identities differ")
    require(len(archive_doc.get("provenance", {}).get("source_closure", {})) == 9,
            "archived candidate source-closure metadata is incomplete")

    archive_rows = rows(archive_doc)
    pin_rows = rows(pin_doc)
    current_doc, current_rows = candidate_cases(args.candidate_result, archive_doc)
    require(set(archive_rows) == set(current_rows) and len(archive_rows) == 69, "candidate row IDs/count differ from archive")
    sources: dict[str, bytes] = {}
    for case_id, archive_row in archive_rows.items():
        source = archive_row["source"].encode("ascii")
        require(len(source) == archive_row["source_bytes"], f"{case_id}: archived source byte count mismatch")
        require(sha(source) == archive_row["source_sha256"], f"{case_id}: archived source hash mismatch")
        sources[case_id] = source
        row = current_rows[case_id]
        validate_row_shape(row, archive_row, case_id)
        if args.candidate_result is not None:
            require(row.get("source_sha256") == archive_row["source_sha256"], f"{case_id}: fresh result source hash changed")
            require(row.get("source_bytes") == archive_row["source_bytes"], f"{case_id}: fresh result source bytes changed")
        if case_id in GUARD_IDS:
            require(row.get("candidate_status") == archive_row["candidate_status"], f"{case_id}: guard status changed")
            actual_diagnostic = row.get("diagnostic") if args.candidate_result is not None else row.get("candidate_diagnostic")
            require(actual_diagnostic == archive_row.get("candidate_diagnostic"), f"{case_id}: guard diagnostic changed")

    statuses = Counter(row["candidate_status"] for row in current_rows.values())
    require(statuses == {"Complete": 64, "Rejected": 2, "Unsupported": 3}, f"candidate status census changed: {statuses}")
    require(archive_doc.get("candidate_status_counts") == dict(statuses), "archived candidate status census mismatch")
    require(set(pin_rows) == {case_id for case_id, row in current_rows.items() if row["candidate_status"] == "Complete"},
            "selected positive AST IDs do not match the 64 Complete rows")
    require(len(pin_rows) == 64 and pin_doc.get("case_count") == 64, "Pin AST fixture census mismatch")
    require(pin_doc.get("generic_exact_pair_count") == 63 and pin_doc.get("total_pin_nodes") == 578,
            "Pin fixture comparison census mismatch")
    for case_id, pin_row in pin_rows.items():
        require(pin_row.get("source_sha256") == archive_rows[case_id]["source_sha256"], f"{case_id}: Pin source hash mismatch")
        require(pin_row.get("source_bytes") == archive_rows[case_id]["source_bytes"], f"{case_id}: Pin source bytes mismatch")
        require(archive_rows[case_id]["pin_status"] == "Accepted", f"{case_id}: selected Pin AST is not Accepted")
        require(pin_row.get("pin_node_count") == len(list(pin_walk(pin_row["pin_ast"]))), f"{case_id}: Pin node count mismatch")
    pin_nodes = sum(row["pin_node_count"] for row in pin_rows.values())
    require(pin_nodes == 578, "Pin AST fixture aggregate node count mismatch")

    for case_id in GUARD_IDS:
        expected = archive_rows[case_id]
        require(expected["pin_status"] == ("Rejected" if case_id == "bare_select_control" else "Accepted"),
                f"{case_id}: archived Pin status boundary mismatch")
    witness = archive_rows["real_nominal_prefix_resolver_witness"]
    require(witness["pin_status"] == "Accepted" and witness["candidate_status"] == "Unsupported",
            "source witness crossed its status-only evidence boundary")
    require(witness["candidate_diagnostic"]["range"] == {"start_byte": 790, "end_byte": 791},
            "source witness diagnostic anchor changed")

    normalizer = load_normalizer()
    generic_ids = sorted(case_id for case_id in pin_rows if case_id != RETURN_ID)
    require(len(generic_ids) == 63, f"expected 63 generic AST pairs, found {len(generic_ids)}")
    generic_pin_nodes = 0
    for case_id in generic_ids:
        row = current_rows[case_id]
        projected = normalizer.SourceSpanProjector(
            sources[case_id], def_field_schema="call-block-full-ast-v1", ast_field_schema="generic-types-v2"
        ).project(row["candidate_ast"]["root"])
        difference = normalizer.first_difference(projected["ast"], pin_rows[case_id]["pin_ast"])
        require(difference is None, f"{case_id}: full projected AST differs from Pin: {difference}")
        require(projected["projected_node_count"] == pin_rows[case_id]["pin_node_count"], f"{case_id}: projected node census mismatch")
        require(projected["candidate_refs_seen"] == row["candidate_ast"]["node_count"], f"{case_id}: candidate reference census mismatch")
        generic_pin_nodes += projected["projected_node_count"]
    require(generic_pin_nodes == 569, "generic exact Pin-node aggregate mismatch")

    call_ids = sorted(case_id for case_id in generic_ids if CALL_LINE.search(sources[case_id]) is not None)
    require(len(call_ids) == 61, f"expected 61 receiver Call rows, found {len(call_ids)}")
    for case_id in call_ids:
        validate_call(normalizer, sources[case_id], current_rows[case_id]["candidate_ast"]["root"], pin_rows[case_id]["pin_ast"], case_id)

    return_projected, return_wire = exact_return(
        normalizer, sources[RETURN_ID], current_rows[RETURN_ID]["candidate_ast"]["root"], pin_rows[RETURN_ID]["pin_ast"], RETURN_ID
    )
    return_root = current_rows[RETURN_ID]["candidate_ast"]["root"]
    missing_child = copy.deepcopy(return_root)
    next(node for node in node_walk(missing_child) if node.get("kind") == "Return")["children"] = []
    try:
        exact_return(normalizer, sources[RETURN_ID], missing_child, pin_rows[RETURN_ID]["pin_ast"], "missing Return child")
    except RuntimeError:
        pass
    else:
        raise RuntimeError("source-owned Return check accepted a missing-child falsifier")
    flipped_pin = copy.deepcopy(pin_rows[RETURN_ID]["pin_ast"])
    next(node for node in pin_walk(flipped_pin) if node.get("kind") == "Crystal::Return")["fields"]["has_exp"] = False
    difference = normalizer.first_difference(return_projected, flipped_pin)
    require(difference is not None and ".fields.has_exp" in difference, "Return comparison missed flipped Pin has_exp")

    abstract_id = "ordinary_abstract"
    abstract_source = sources[abstract_id]
    abstract_root = current_rows[abstract_id]["candidate_ast"]["root"]
    abstract_pin = pin_rows[abstract_id]["pin_ast"]
    def mutate_call(tree: dict[str, Any], field: str, value: Any) -> None:
        call = next(node for node in node_walk(tree) if node.get("kind") == "Call")
        if field == "name":
            call["name"] = value(call["name"]) if callable(value) else value
        elif field == "name_span_start":
            call["name_span"][0] += value
        elif field == "receiver_name":
            call["children"][0]["name"] = value
        elif field == "call_form":
            call["call_form"] = value
        else:
            raise RuntimeError(f"unknown Call mutation field: {field}")

    mutations = (
        ("wrong member", "name", lambda name: "x" + name[1:]),
        ("wrong name span", "name_span_start", 1),
        ("wrong receiver", "receiver_name", "other"),
        ("stale receiver form", "call_form", "ReceiverParenthesized"),
    )
    falsifiers: dict[str, str] = {}
    for label, field, value in mutations:
        mutant = copy.deepcopy(abstract_root)
        mutate_call(mutant, field, value)
        # The generic projector bounds Call fields; this source-owned validator
        # is what makes member/receiver/operator mutations falsifiable here.
        try:
            validate_call(normalizer, abstract_source, mutant, abstract_pin, label)
        except RuntimeError as error:
            falsifiers[label] = str(error)
        else:
            raise RuntimeError(f"source-owned Call check accepted falsifier: {label}")
    missing_dot = abstract_source.replace(b"receiver.abstract", b"receiver abstract", 1)
    try:
        validate_call(normalizer, missing_dot, copy.deepcopy(abstract_root), abstract_pin, "missing source dot")
    except RuntimeError as error:
        falsifiers["missing source dot"] = str(error)
    else:
        raise RuntimeError("source-owned Call check accepted missing-dot falsifier")

    suffix_id = "special_as_question_cast"
    suffix_source = sources[suffix_id]
    suffix_tree = copy.deepcopy(current_rows[suffix_id]["candidate_ast"]["root"])
    next(node for node in node_walk(suffix_tree) if node.get("kind") == "NilableCast")["kind"] = "Call"
    next(node for node in node_walk(suffix_tree) if node.get("kind") == "Call")["name"] = "as?"
    suffix_projector = normalizer.SourceSpanProjector(
        suffix_source, def_field_schema="call-block-full-ast-v1", ast_field_schema="generic-types-v2"
    )
    try:
        suffix_projection = suffix_projector.project(suffix_tree)["ast"]
    except normalizer.ProjectionError as error:
        falsifiers["flattened protected suffix"] = f"projector rejected: {error}"
    else:
        difference = normalizer.first_difference(suffix_projection, pin_rows[suffix_id]["pin_ast"])
        require(difference is not None, "flattened suffix unexpectedly matches dedicated Pin AST")
        falsifiers["flattened protected suffix"] = f"projected tree differs from Pin: {difference}"
    falsifiers["bare Select remains AST-free"] = "Unsupported candidate/null AST; Pin Rejected, with exact fixture diagnostic"

    result = {
        "status": "passed",
        "profile": "keyword-member-source-span-durable-check-v1",
        "candidate_mode": "provided-candidate-result" if args.candidate_result is not None else "archived-candidate-fixture",
        "candidate_result_sha256": sha(args.candidate_result.read_bytes()) if args.candidate_result is not None else None,
        "pin_fixture_sha256": pin_hash,
        "candidate_archive_sha256": archive_hash,
        "observed": {
            "candidate_status_counts": dict(statuses),
            "generic_exact_ast_pairs": len(generic_ids),
            "generic_exact_pin_nodes": generic_pin_nodes,
            "separate_exact_return_control": True,
            "return_projected_full_tree_matches_pin": True,
            "return_child_count": len(return_wire["children"]),
            "receiver_call_rows_source_checked": len(call_ids),
            "guard_only_non_complete_rows": len(GUARD_IDS),
            "status_only_source_witness": True,
            "falsifiers": falsifiers,
        },
        "limits": {"whole_source_ast_parity": False, "native_or_compiler_child_count": 0},
    }
    print(json.dumps(result, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
