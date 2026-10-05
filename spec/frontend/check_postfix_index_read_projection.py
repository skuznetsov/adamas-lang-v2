#!/usr/bin/env python3
"""Check frozen index-read pin fixtures and, when supplied, real candidate wires.

Fixture-only mode authenticates the immutable pin-side inputs. Candidate mode
requires actual Complete wires; it never constructs a valid candidate tree.
"""

from __future__ import annotations

import argparse
import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import sys
import tempfile
from typing import Any


HERE = Path(__file__).resolve().parent
FIXTURE_DIR = HERE / "fixtures/parser_source_span_index_read_v1"
PROVENANCE = HERE / "fixtures/index_read_full_ast_provenance.json"
DEF_SCHEMA = "shared-types-v1"
AST_SCHEMA = "generic-types-v2"
INDEX_SCHEMA = "index-read-v1"
EXPECTED_IDS = (
    "source_revision_read_ast",
    "syntax_tree_read_ast",
    "identifier_index_ast",
    "instance_variable_index_ast",
    "constant_path_index_ast",
    "chained_index_ast",
    "member_then_index_ast",
    "index_then_member_ast",
    "grouped_receiver_ast",
    "safe_index_ast",
    "safe_index_then_member_ast",
    "nested_index_operand_ast",
)


class CheckError(ValueError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckError(message)


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def node_walk(node: dict[str, Any]):
    yield node
    children = node.get("children")
    require(isinstance(children, list), "pin AST child list is malformed")
    for child in children:
        require(isinstance(child, dict) and isinstance(child.get("node"), dict), "pin AST edge is malformed")
        yield from node_walk(child["node"])


def index_calls(ast: dict[str, Any]) -> list[dict[str, Any]]:
    return [
        node for node in node_walk(ast)
        if node.get("kind") == "Crystal::Call"
        and isinstance(node.get("fields"), dict)
        and node["fields"].get("name") in {"[]", "[]?"}
    ]


def authenticate_fixtures() -> tuple[dict[str, dict[str, Any]], dict[str, Any]]:
    provenance = json.loads(PROVENANCE.read_text())
    require(provenance.get("schema") == 1, "unsupported fixture provenance schema")
    require(provenance.get("status") == "PIN_OBSERVATION_DRAFT", "fixture provenance claim scope changed")
    require(provenance.get("fixture_count") == 12, "provenance fixture count is not the frozen 12")
    require(provenance.get("pin_node_count") == 141, "provenance pin-node total is not the frozen 141")
    require(provenance.get("source_bytes") == 1007, "provenance source-byte total is not the frozen 1007")
    entries = provenance.get("fixtures")
    require(isinstance(entries, list), "provenance fixture inventory is missing")
    require(tuple(item.get("case_id") for item in entries) == EXPECTED_IDS, "provenance fixture order differs")
    expected_files = {Path(item["fixture_path"]).name for item in entries}
    observed_files = {path.name for path in FIXTURE_DIR.glob("*.json")}
    require(observed_files == expected_files, "fixture directory contents differ from the exact provenance inventory")

    found: dict[str, dict[str, Any]] = {}
    total_nodes = 0
    total_bytes = 0
    total_index_calls = 0
    for item in entries:
        case_id = item["case_id"]
        path = FIXTURE_DIR / Path(item["fixture_path"]).name
        raw_bytes = path.read_bytes()
        require(sha256(raw_bytes) == item.get("fixture_sha256"), f"{case_id}: fixture file hash differs")
        fixture = json.loads(raw_bytes)
        source = fixture.get("source")
        require(isinstance(source, str), f"{case_id}: source is missing")
        source_bytes = source.encode("utf-8")
        source_hash = sha256(source_bytes)
        require(source_hash == item.get("source_sha256") == fixture.get("source_sha256"),
                f"{case_id}: source identity differs")
        pin = fixture.get("pin")
        require(isinstance(pin, dict) and pin.get("parse_status") == "accepted", f"{case_id}: pin row is not Accepted")
        require(pin.get("commit") == provenance["pin"]["commit"], f"{case_id}: pin commit differs")
        require(pin.get("compiler_sha256") == provenance["pin"]["binary_sha256"], f"{case_id}: pin binary differs")
        require(fixture.get("profile") == "source-span", f"{case_id}: fixture profile differs")
        ast = pin.get("ast")
        require(isinstance(ast, dict) and ast.get("kind") == item.get("root_kind"), f"{case_id}: root kind differs")
        nodes = list(node_walk(ast))
        require(len(nodes) == item.get("pin_node_count") == pin.get("node_count"), f"{case_id}: pin node count differs")
        require([node.get("id") for node in nodes] == list(range(len(nodes))), f"{case_id}: pin preorder IDs differ")
        calls = index_calls(ast)
        require(len(calls) == item.get("bracket_read_call_count"), f"{case_id}: bracket Call count differs")
        for call in calls:
            fields = call["fields"]
            require(fields.get("name_size") == 0, f"{case_id}: derived pin name_size is not zero")
            require(fields.get("args_in_brackets") is True, f"{case_id}: derived pin bracket flag differs")
            require(fields.get("has_obj") is True and fields.get("has_parentheses") is False,
                    f"{case_id}: derived pin receiver/parenthesis fields differ")
            edges = call.get("children", [])
            require([child.get("edge") for child in edges] == ["obj", "args[0]"],
                    f"{case_id}: pin receiver/index child order differs")
            name_location = call.get("name_location")
            require(isinstance(name_location, dict), f"{case_id}: opener location is missing")
            opener = name_location.get("byte_offset")
            require(type(opener) is int and source_bytes[opener:opener + 1] == b"[",
                    f"{case_id}: name location does not point at the authored opener")
        require(len(source_bytes) == item.get("source_bytes"), f"{case_id}: source byte length differs")
        total_nodes += len(nodes)
        total_bytes += len(source_bytes)
        total_index_calls += len(calls)
        found[case_id] = fixture

    require(total_nodes == provenance["pin_node_count"], "aggregate pin node count differs")
    require(total_bytes == provenance["source_bytes"], "aggregate source byte count differs")
    require(total_index_calls == 14, "aggregate selected bracket Call count differs")
    return found, provenance


def load_normalizer():
    module_name = "_source_span_pin_normalizer"
    path = HERE.parents[1] / "tools/candidate/source_span_pin_normalizer.py"
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise CheckError("cannot load the draft SourceSpan normalizer")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(module_name, None)
        raise
    return module


def check_selector_contract(normalizer: Any) -> None:
    args = {
        "def_field_schema": DEF_SCHEMA,
        "ast_field_schema": AST_SCHEMA,
        "property_schema": None,
    }
    normalizer.validate_fixture_profile("source-span", **args, index_read_schema=INDEX_SCHEMA)
    legacy_projector = normalizer.SourceSpanProjector(
        b"", def_field_schema="call-block-full-ast-v1", ast_field_schema=AST_SCHEMA,
    )
    require(legacy_projector.index_read_schema is None, "omitted API selector did not preserve its default")
    selected_projector = normalizer.SourceSpanProjector(
        b"", def_field_schema=DEF_SCHEMA, ast_field_schema=AST_SCHEMA,
        index_read_schema=INDEX_SCHEMA,
    )
    require(selected_projector.index_read_schema == INDEX_SCHEMA, "explicit API selector was not retained")
    try:
        normalizer.SourceSpanProjector(
            b"", def_field_schema=DEF_SCHEMA, ast_field_schema=AST_SCHEMA,
            index_read_schema=INDEX_SCHEMA, method_ivar_assignment_schema="method-ivar-assignment-v1",
        )
    except normalizer.ProjectionError:
        pass
    else:
        raise CheckError("index-read selector combined with an incompatible owner selector")

    try:
        normalizer.SourceSpanProjector(
            b"", def_field_schema=DEF_SCHEMA, ast_field_schema=AST_SCHEMA,
        )
    except normalizer.ProjectionError:
        pass
    else:
        raise CheckError("shared-types-v1/generic-types-v2 widened without the index-read selector")

    denied = (
        ({**args, "ast_field_schema": "call-block-full-ast-v1"}, INDEX_SCHEMA),
        ({**args, "def_field_schema": "call-block-full-ast-v1"}, INDEX_SCHEMA),
        ({**args, "property_schema": "property-nominal-v1"}, INDEX_SCHEMA),
        ({**args}, "unmeasured-index-schema"),
    )
    for profile_args, selector in denied:
        try:
            normalizer.validate_fixture_profile("source-span", **profile_args, index_read_schema=selector)
        except normalizer.ProjectionError:
            continue
        raise CheckError(f"selector guard accepted incompatible profile {profile_args!r} / {selector!r}")


def identify_row(row: dict[str, Any]) -> str | None:
    value = row.get("name", row.get("id"))
    return value if isinstance(value, str) else None


def rekeyed_document(document: dict[str, Any], row: dict[str, Any]) -> dict[str, Any]:
    adapted = copy.deepcopy(row)
    adapted["name"] = "source-span"
    return {"schema": document.get("schema"), "candidate": document.get("candidate"), "cases": [adapted]}


def find_candidate_index_call(root: dict[str, Any], safe: bool | None = None) -> dict[str, Any]:
    found: list[dict[str, Any]] = []
    pending = [root]
    while pending:
        node = pending.pop()
        if node.get("kind") == "Call" and node.get("call_form") in {"IndexRead", "IndexReadSafe"}:
            if safe is None or (node.get("call_form") == "IndexReadSafe") == safe:
                found.append(node)
        children = node.get("children")
        if isinstance(children, list):
            pending.extend(child for child in reversed(children) if isinstance(child, dict))
    if not found:
        raise CheckError("real candidate donor has no matching IndexRead Call")
    return found[0]


def candidate_index_calls(root: dict[str, Any]) -> list[dict[str, Any]]:
    found: list[dict[str, Any]] = []
    pending = [root]
    while pending:
        node = pending.pop()
        if node.get("kind") == "Call" and node.get("call_form") in {"IndexRead", "IndexReadSafe"}:
            found.append(node)
        children = node.get("children")
        if isinstance(children, list):
            pending.extend(child for child in reversed(children) if isinstance(child, dict))
    return found


def find_candidate_kind(root: dict[str, Any], kind: str) -> dict[str, Any]:
    pending = [root]
    while pending:
        node = pending.pop()
        if node.get("kind") == kind:
            return node
        children = node.get("children")
        if isinstance(children, list):
            pending.extend(child for child in reversed(children) if isinstance(child, dict))
    raise CheckError(f"real candidate donor has no {kind} node")


def compare_document(normalizer: Any, document: dict[str, Any], row: dict[str, Any], fixture_path: Path,
                     *, schema: str | None = INDEX_SCHEMA) -> dict[str, Any]:
    with tempfile.TemporaryDirectory(prefix="index-read-projection-") as temp:
        candidate_path = Path(temp) / "candidate.json"
        candidate_path.write_text(json.dumps(rekeyed_document(document, row), separators=(",", ":")))
        return normalizer.compare_files(
            candidate_path,
            fixture_path,
            def_field_schema=DEF_SCHEMA,
            ast_field_schema=AST_SCHEMA,
            index_read_schema=schema,
        )


def require_projection_rejection(normalizer: Any, document: dict[str, Any], row: dict[str, Any], fixture_path: Path,
                                 label: str, expected_fragment: str) -> None:
    try:
        compare_document(normalizer, document, row, fixture_path)
    except normalizer.ProjectionError as error:
        require(expected_fragment in str(error), f"{label}: rejection preempted the intended guard: {error}")
    else:
        raise CheckError(f"{label}: source-authentic candidate mutant was accepted")


def check_real_candidate(normalizer: Any, candidate_path: Path,
                         fixtures: dict[str, dict[str, Any]]) -> tuple[int, int, int]:
    document_bytes = candidate_path.read_bytes()
    document = json.loads(document_bytes)
    require(document.get("schema") == 1 and document.get("candidate") == "AdamasV2",
            "candidate wire envelope differs")
    rows = document.get("cases")
    require(isinstance(rows, list), "candidate wire cases are missing")
    by_id: dict[str, dict[str, Any]] = {}
    for row in rows:
        require(isinstance(row, dict), "candidate case row is malformed")
        row_id = identify_row(row)
        require(row_id is not None and row_id not in by_id, "candidate case IDs are missing or duplicated")
        by_id[row_id] = row

    projected_nodes = 0
    refs_seen = 0
    fixture_paths = {entry["case_id"]: FIXTURE_DIR / Path(entry["fixture_path"]).name
                     for entry in json.loads(PROVENANCE.read_text())["fixtures"]}
    complete_rows: list[tuple[str, dict[str, Any]]] = []
    for case_id in EXPECTED_IDS:
        require(case_id in by_id, f"candidate wire is missing selected case {case_id}")
        row = by_id[case_id]
        require(row.get("status") == "Complete" and isinstance(row.get("tree"), dict),
                f"{case_id}: selected candidate must be a real Complete tree")
        expected_sha = fixtures[case_id]["source_sha256"]
        require(row.get("source_sha256") == expected_sha, f"{case_id}: candidate source hash differs")
        tree = row["tree"]
        require(tree.get("source_sha256") == expected_sha, f"{case_id}: tree source hash differs")
        result = compare_document(normalizer, document, row, fixture_paths[case_id])
        projected_nodes += result["projected_node_count"]
        refs_seen += result["candidate_refs_seen"]
        complete_rows.append((case_id, row))

    # Omission of the new selector must retain the historical fail-closed
    # behavior for actual candidate IndexRead inputs. Use the old compatible
    # schema pair directly so the pin's new mixed schema does not preempt the
    # CallForm guard.
    legacy_row = next(row for case_id, row in complete_rows if case_id == "identifier_index_ast")
    legacy_source = fixtures["identifier_index_ast"]["source"].encode("utf-8")
    legacy_projector = normalizer.SourceSpanProjector(
        legacy_source,
        def_field_schema="call-block-full-ast-v1",
        ast_field_schema=AST_SCHEMA,
    )
    try:
        legacy_projector.emit(
            find_candidate_index_call(legacy_row["tree"]["root"], safe=False),
            context="expression",
        )
    except normalizer.ProjectionError as error:
        require("Call has unsupported name or call form" in str(error),
                f"omitted selector was rejected for an unrelated reason: {error}")
    else:
        raise CheckError("omitted index-read selector unexpectedly enabled the new CallForm")

    # generic-types-v2 normally emits NumberLiteral.number_kind. This pin
    # profile's captured emitter uses `kind`; prove that only the explicit
    # index-read selector changes this node-specific field mapping.
    number_row = by_id["identifier_index_ast"]
    number_node = find_candidate_kind(number_row["tree"]["root"], "NumberLiteral")
    selected_number = normalizer.SourceSpanProjector(
        fixtures["identifier_index_ast"]["source"].encode("utf-8"),
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
        index_read_schema=INDEX_SCHEMA,
    ).emit(number_node, context="expression").node["fields"]
    legacy_number = normalizer.SourceSpanProjector(
        fixtures["identifier_index_ast"]["source"].encode("utf-8"),
        def_field_schema="call-block-full-ast-v1",
        ast_field_schema=AST_SCHEMA,
    ).emit(number_node, context="expression").node["fields"]
    require(set(selected_number) == {"value", "kind"},
            "index-read selector did not retain the captured NumberLiteral.kind field")
    require(set(legacy_number) == {"value", "number_kind"},
            "index-read selector changed the historical generic-v2 NumberLiteral field mapping")

    # Mutate only real candidate input trees; no valid AST is synthesized by
    # this checker. These mutants distinguish name/form, delimiter geometry,
    # child order, and safe-suffix validation.
    ordinary_doc = copy.deepcopy(document)
    ordinary_row = copy.deepcopy(by_id["identifier_index_ast"])
    ordinary_call = find_candidate_index_call(ordinary_row["tree"]["root"], safe=False)
    ordinary_fixture = fixture_paths["identifier_index_ast"]

    mutants: list[tuple[str, Any, str]] = [
        ("call name", lambda call: call.__setitem__("name", "[]?"), "exact measured form and name"),
        ("CallForm", lambda call: call.__setitem__("call_form", "IndexReadSafe"),
         "IndexRead Call requires the exact measured form and name"),
        ("declaration flag", lambda call: call.__setitem__("is_struct", True),
         "unrelated declaration flags"),
        ("name span", lambda call: call.__setitem__("name_span", [call["name_span"][0], call["name_span"][0] + 1]),
         "zero-width name location"),
        ("child order", lambda call: call["children"].reverse(),
         "opener must immediately follow its receiver"),
        ("index span", lambda call: (
             call["children"][1]["span"].__setitem__(0, call["children"][1]["span"][0] + 1),
             call["children"][1]["span"].__setitem__(1, call["children"][1]["span"][1] + 1)),
         "opener must be followed only by complete admitted syntax trivia before its index"),
        ("receiver span", lambda call: call["children"][0]["span"].__setitem__(1,
             call["children"][0]["span"][1] + 1), "opener must immediately follow its receiver"),
        ("outer span", lambda call: call["span"].__setitem__(1, call["span"][1] - 1),
         "source-owned outer closing bracket"),
    ]
    for label, mutate, fragment in mutants:
        donor_document = copy.deepcopy(ordinary_doc)
        donor_row = copy.deepcopy(ordinary_row)
        mutate(find_candidate_index_call(donor_row["tree"]["root"], safe=False))
        donor_document["cases"] = [donor_row]
        require_projection_rejection(normalizer, donor_document, donor_row, ordinary_fixture, label, fragment)

    trailing_row = copy.deepcopy(by_id["source_revision_read_ast"])
    trailing_doc = copy.deepcopy(document)
    trailing_call = find_candidate_index_call(trailing_row["tree"]["root"], safe=False)
    trailing_call["children"][1]["span"][1] -= 1
    trailing_doc["cases"] = [trailing_row]
    require_projection_rejection(
        normalizer, trailing_doc, trailing_row, fixture_paths["source_revision_read_ast"],
        "index trailing span", "index must be followed only by complete admitted syntax trivia before its outer close",
    )

    safe_row = copy.deepcopy(by_id["safe_index_ast"])
    safe_doc = copy.deepcopy(document)
    safe_call = find_candidate_index_call(safe_row["tree"]["root"], safe=True)
    safe_call["span"][1] -= 1
    safe_doc["cases"] = [safe_row]
    require_projection_rejection(
        normalizer, safe_doc, safe_row, fixture_paths["safe_index_ast"],
        "safe suffix span", "source-owned outer closing bracket",
    )

    nested_row = copy.deepcopy(by_id["nested_index_operand_ast"])
    nested_doc = copy.deepcopy(document)
    nested_calls = candidate_index_calls(nested_row["tree"]["root"])
    require(len(nested_calls) == 2, "real nested-read donor does not carry both source-owned Calls")
    inner_call = nested_calls[1]
    outer_span = list(nested_calls[0]["span"])
    inner_span = list(inner_call["span"])
    inner_call["name"] = "forged-index-name"
    require(nested_calls[0]["span"] == outer_span and inner_call["span"] == inner_span,
            "nested Call name mutant must preserve both source-owned spans")
    nested_doc["cases"] = [nested_row]
    require_projection_rejection(
        normalizer, nested_doc, nested_row, fixture_paths["nested_index_operand_ast"],
        "nested Call recursion", "IndexRead Call requires the exact measured form and name",
    )

    expected_pin_nodes = sum(fixtures[case_id]["pin"]["node_count"] for case_id in EXPECTED_IDS)
    require(projected_nodes == expected_pin_nodes == 141,
            f"aggregate projected pin nodes differ: observed {projected_nodes}")
    return len(complete_rows), projected_nodes, refs_seen


def check_legacy_preservation(normalizer: Any, manifest_path: Path) -> int:
    manifest_bytes = manifest_path.read_bytes()
    manifest = json.loads(manifest_bytes)
    require(manifest.get("schema") == 1, "legacy preservation manifest schema differs")
    pairs = manifest.get("pairs")
    require(isinstance(pairs, list) and pairs, "legacy preservation manifest has no pairs")
    selector_keys = (
        "def_field_schema", "ast_field_schema", "case_schema", "case_control_schema", "property_schema",
        "nominal_constant_schema", "union_type_schema", "method_ivar_assignment_schema",
        "method_ivar_generic_parameter_schema",
    )
    for index, item in enumerate(pairs):
        require(isinstance(item, dict) and "index_read_schema" not in item,
                f"legacy pair {index} must omit the new selector")
        candidate_path = (manifest_path.parent / item["candidate_path"]).resolve()
        fixture_path = (manifest_path.parent / item["fixture_path"]).resolve()
        require(sha256(candidate_path.read_bytes()) == item.get("candidate_sha256"),
                f"legacy pair {index} candidate hash differs")
        require(sha256(fixture_path.read_bytes()) == item.get("fixture_sha256"),
                f"legacy pair {index} fixture hash differs")
        kwargs = {key: item[key] for key in selector_keys if key in item}
        normalizer.compare_files(candidate_path, fixture_path, **kwargs)
    return len(pairs)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--fixtures-only", action="store_true")
    parser.add_argument("--candidate", type=Path)
    parser.add_argument("--legacy-preservation-manifest", type=Path)
    args = parser.parse_args()
    if not args.fixtures_only and args.candidate is None:
        parser.error("provide --fixtures-only or --candidate PATH")
    if args.fixtures_only and args.candidate is not None:
        parser.error("--fixtures-only and --candidate cannot be combined")
    try:
        fixtures, provenance = authenticate_fixtures()
        normalizer = load_normalizer()
        check_selector_contract(normalizer)
        legacy_pairs = (
            check_legacy_preservation(normalizer, args.legacy_preservation_manifest)
            if args.legacy_preservation_manifest is not None else 0
        )
        if args.fixtures_only:
            print(
                "index-read pin fixtures passed: "
                f"{len(fixtures)} fixtures, {provenance['pin_node_count']} pin nodes, "
                f"{provenance['source_bytes']} source bytes; "
                f"{legacy_pairs} legacy selector pairs; candidate projection untested"
            )
            return 0
        complete, projected, refs = check_real_candidate(normalizer, args.candidate, fixtures)
    except (CheckError, ValueError, OSError, json.JSONDecodeError, KeyError, TypeError) as error:
        print(f"index-read projection check failed: {error}")
        return 1
    print(
        "index-read candidate projection passed: "
        f"{complete} exact wires, {projected} pin nodes, {refs} candidate refs; "
        f"real-input mutants and omitted-selector guard rejected; {legacy_pairs} legacy selector pairs"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
