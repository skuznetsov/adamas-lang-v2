"""Pure-stdlib falsifiers for the offline normalized-AST comparator contract."""
from __future__ import annotations

import copy
import hashlib
import json
from pathlib import Path
import tempfile
import unittest

import compare_normalized_ast as diff


SOURCE = b"case if flag\n  1\nelse\n  2\nend\nwhen 1\n  10\nelse\n  20\nend\n"
FIXTURE_ID = "case-subject-if-08"


def number(text):
    return {"tag": "number", "text": text, "kind": "i32"}


def var(name):
    return {"tag": "var", "name": name}


def string(value):
    return {"tag": "string", "value": value}


def interpolated(pieces):
    return {"tag": "interpolated", "pieces": pieces}


def range_literal(left, right, exclusive=False):
    return {"tag": "range_literal", "exclusive": exclusive, "left": left, "right": right}


def type_path(*segments, absolute=False):
    return {"tag": "type_path", "absolute": absolute, "segments": list(segments)}


def assignment(target, value):
    return {"tag": "assign", "target": target, "value": value}


def rescue_arm(body, types=None, binder=None):
    return {"tag": "rescue_arm", "types": types, "binder": binder, "body": body}


def exception_handler(protected=None, rescues=None, else_arm=None, ensure_arm=None, form="explicit"):
    return {
        "tag": "exception_handler",
        "form": form,
        "protected": var("work") if protected is None else protected,
        "rescues": [] if rescues is None else rescues,
        "else": else_arm,
        "ensure": ensure_arm,
    }


def method_definition(name, body):
    return {
        "tag": "method_def",
        "name": name,
        "signature": {"tag": "method_signature", "parameters": [], "return_type": None},
        "body": {"tag": "method_body", "value": body},
    }


def class_definition(name, members):
    return {
        "tag": "class_def",
        "name": name,
        "body": {"tag": "class_body", "members": members},
    }


def call(form, name, receiver=None, args=None):
    return {
        "tag": "call",
        "form": form,
        "name": name,
        "receiver": receiver,
        "args": [] if args is None else args,
    }


def if_node(condition=None, then=None, otherwise=None):
    return {
        "tag": "if",
        "condition": condition if condition is not None else var("flag"),
        "then": then if then is not None else number("1"),
        "else": otherwise if otherwise is not None else number("2"),
        "ternary": False,
    }


def when(condition, body):
    return {"tag": "when", "conditions": [condition], "body": body}


def case_node(subject=None, whens=None, otherwise=None):
    return {
        "tag": "case",
        "subject": subject if subject is not None else if_node(),
        "whens": whens if whens is not None else [when(number("1"), number("10"))],
        "else": otherwise if otherwise is not None else number("20"),
    }


def root(value=None, kind="case"):
    return {"tag": "root", "kind": kind, "value": value if value is not None else case_node()}


def fixture_manifest(source=SOURCE):
    digest = hashlib.sha256(source).hexdigest()
    return {
        "schema": "common-control-ast-diff/v2",
        "status": "FROZEN_FIXTURE_CORPUS",
        "purpose": "one authenticated structural differential",
        "projection_schema": "common-control-ast-normalized/v4",
        "comparison_root": {
            "pin_strategy": "parser_return_value",
            "candidate_strategy": "syntax_tree_root",
            "wrapper_tag": "root",
        },
        "pin_authority": {
            "crystal_version": "1.21.1",
            "crystal_sha256": "0" * 64,
            "parser_source_sha256": "1" * 64,
            "lexer_source_sha256": "2" * 64,
            "ast_source_sha256": "3" * 64,
        },
        "candidate_preparation_anchor": {
            "git_head": "a" * 40,
            "source_sha256": {"src/adamas_v2.cr": "4" * 64},
            "refresh_before_execution": True,
        },
        "fixtures": [{
            "id": FIXTURE_ID,
            "path": "fixtures/08-top-level-case-subject-if.cr",
            "bytes": len(source),
            "sha256": digest,
            "expected_pin_parser_status": "ast",
            "comparison_role": "common_control",
            "source_repo_path": "spec/frontend/fixtures/common_if/08-top-level-case-subject-if.cr",
        }],
        "proposed_repository_paths": [],
        "reused_repository_paths": ["spec/frontend/common_if_grammar_spec.cr"],
    }


def pin_record(normalized=None, **overrides):
    record = {
        "schema": diff.RECORD_SCHEMA,
        "fixture": FIXTURE_ID,
        "parser_status": "ast",
        "source_sha256": hashlib.sha256(SOURCE).hexdigest(),
        "projection_status": "mapped",
        "normalized": copy.deepcopy(root() if normalized is None else normalized),
    }
    record.update(overrides)
    return record


def candidate_record(normalized=None, status="complete", **overrides):
    record = {
        "schema": diff.RECORD_SCHEMA,
        "fixture": FIXTURE_ID,
        "parser_status": status,
        "source_sha256": hashlib.sha256(SOURCE).hexdigest(),
        "projection_status": "mapped",
        "normalized": copy.deepcopy(root() if normalized is None else normalized),
    }
    if status in {"unsupported", "rejected", "budgetexceeded"}:
        record.pop("projection_status")
        record.pop("normalized")
        record["issue"] = {
            "tag": "issue",
            "code": "UnsupportedSyntax",
            "message": "outside slice",
            "range": {"tag": "range", "start_byte": 0, "end_byte": 1},
        }
    record.update(overrides)
    return record


class ComparatorContractTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        (self.root / "fixtures").mkdir()
        (self.root / "fixtures/08-top-level-case-subject-if.cr").write_bytes(SOURCE)
        self.manifest = fixture_manifest()

    def tearDown(self):
        self.temp.cleanup()

    def assert_contract_error(self, action, fragment=None):
        with self.assertRaises(diff.ContractError) as caught:
            action()
        if fragment:
            self.assertIn(fragment, str(caught.exception))

    def compare(self, pin=None, candidate=None, manifest=None):
        manifest = self.manifest if manifest is None else manifest
        pin = [pin_record()] if pin is None else pin
        candidate = [candidate_record()] if candidate is None else candidate
        return diff.compare_records(manifest, self.root, pin, candidate)

    def test_positive_exact_root_match(self):
        result = self.compare()
        self.assertEqual(result["results"][0]["outcome"], "match")

    def test_nested_node_mismatch_reports_path(self):
        altered = root()
        altered["value"]["subject"]["condition"] = var("other")
        result = self.compare(candidate=[candidate_record(altered)])
        row = result["results"][0]
        self.assertEqual(row["outcome"], "ast_shape_mismatch")
        self.assertEqual(row["difference"]["path"], "$.value.subject.condition.name")

    def test_ordered_children_are_not_sorted(self):
        expected = root({"tag": "seq", "items": [var("first"), var("second")]}, kind="seq")
        actual = root({"tag": "seq", "items": [var("second"), var("first")]}, kind="seq")
        result = self.compare(pin=[pin_record(expected)], candidate=[candidate_record(actual)])
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.items[0].name")

    def test_range_literal_keeps_ordered_nop_endpoints_and_exclusivity(self):
        expected = root(range_literal(number("1"), {"tag": "nop"}, exclusive=True), kind="range_literal")
        result = self.compare(pin=[pin_record(expected)], candidate=[candidate_record(expected)])
        self.assertEqual(result["results"][0]["outcome"], "match")

        reversed_endpoints = root(range_literal({"tag": "nop"}, number("1"), exclusive=True), kind="range_literal")
        result = self.compare(pin=[pin_record(expected)], candidate=[candidate_record(reversed_endpoints)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.left.kind")

        altered_exclusivity = root(range_literal(number("1"), {"tag": "nop"}), kind="range_literal")
        result = self.compare(pin=[pin_record(expected)], candidate=[candidate_record(altered_exclusivity)])
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.exclusive")

    def test_range_literal_requires_exact_fields_types_and_ordered_children(self):
        malformed_values = (
            {"tag": "range_literal", "left": number("1"), "right": number("2")},
            {"tag": "range_literal", "exclusive": 1, "left": number("1"), "right": number("2")},
            {"tag": "range_literal", "exclusive": False, "left": number("1"), "right": number("2"), "operator": ".."},
        )
        for value in malformed_values:
            with self.subTest(value=value):
                self.assert_contract_error(lambda v=value: self.compare(pin=[pin_record(root(v, kind="range_literal"))]))

    def test_and_or_and_ternary_flags_are_ordered_and_distinct(self):
        expected = root({"tag": "and", "left": var("left"), "right": var("right")}, kind="and")
        actual = root({"tag": "and", "left": var("right"), "right": var("left")}, kind="and")
        result = self.compare(pin=[pin_record(expected)], candidate=[candidate_record(actual)])
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.left.name")

        expected = root({"tag": "or", "left": var("left"), "right": var("right")}, kind="or")
        actual = root({"tag": "or", "left": var("right"), "right": var("left")}, kind="or")
        result = self.compare(pin=[pin_record(expected)], candidate=[candidate_record(actual)])
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.left.name")

        pin_tree = root({"tag": "or", "left": {"tag": "and", "left": var("a"), "right": var("b")}, "right": var("c")}, kind="or")
        candidate_tree = root({"tag": "and", "left": var("a"), "right": {"tag": "or", "left": var("b"), "right": var("c")}}, kind="and")
        result = self.compare(pin=[pin_record(pin_tree)], candidate=[candidate_record(candidate_tree)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.kind")

        ordinary_if = root(if_node(), kind="if")
        ternary_if = root({**if_node(), "ternary": True}, kind="if")
        result = self.compare(pin=[pin_record(ordinary_if)], candidate=[candidate_record(ternary_if)])
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.ternary")

        malformed = copy.deepcopy(ordinary_if)
        del malformed["value"]["ternary"]
        self.assert_contract_error(lambda: self.compare(pin=[pin_record(malformed)]), "keys differ")

        malformed_binary = root({"tag": "and", "left": var("left")}, kind="and")
        self.assert_contract_error(lambda: self.compare(pin=[pin_record(malformed_binary)]), "keys differ")

    def test_selected_call_forms_retain_recursive_receiver_and_arguments(self):
        value = root(call("parenthesized_direct", "consume", args=[range_literal(number("1"), number("2"))]), kind="call")
        self.assertEqual(self.compare(pin=[pin_record(value)], candidate=[candidate_record(value)])["results"][0]["outcome"], "match")

        value = root(call("receiver", "member", receiver={"tag": "group", "value": range_literal(number("1"), number("2"))}), kind="call")
        self.assertEqual(self.compare(pin=[pin_record(value)], candidate=[candidate_record(value)])["results"][0]["outcome"], "match")

        value = root(call("receiver_parenthesized", "member", receiver=var("object")), kind="call")
        self.assertEqual(self.compare(pin=[pin_record(value)], candidate=[candidate_record(value)])["results"][0]["outcome"], "match")

        value = root(call("index_read", "[]", receiver=var("items"), args=[range_literal({"tag": "nop"}, number("2"))]), kind="call")
        self.assertEqual(self.compare(pin=[pin_record(value)], candidate=[candidate_record(value)])["results"][0]["outcome"], "match")

        malformed = root(call("index_read", "[]", receiver=var("items"), args=[number("1"), number("2")]), kind="call")
        self.assert_contract_error(lambda: self.compare(pin=[pin_record(malformed)]), "one receiver, and one index")

        var_value = root(var("items"), kind="var")
        call_value = root(call("implicit", "items"), kind="call")
        result = self.compare(pin=[pin_record(call_value)], candidate=[candidate_record(var_value)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")

    def test_exception_handler_preserves_the_complete_class_method_root(self):
        protected = {"tag": "seq", "items": [call("implicit", "before"), call("implicit", "work")]}
        rescue_body = {"tag": "seq", "items": [
            assignment(var("first"), var("exception")),
            assignment(var("second"), var("exception")),
        ]}
        handler = exception_handler(
            protected=protected,
            rescues=[rescue_arm(
                rescue_body,
                types=[type_path("Socket", "Error"), type_path("IO", "Error")],
                binder="exception",
            )],
            else_arm={"tag": "exception_else", "body": {"tag": "seq", "items": [call("implicit", "success_one"), call("implicit", "success_two")]}},
            ensure_arm={"tag": "exception_ensure", "body": {"tag": "seq", "items": [call("implicit", "cleanup_one"), call("implicit", "cleanup_two")]}},
            form="implicit",
        )
        whole_root = root(
            class_definition(type_path("NominalAllClauses"), [method_definition("recover", handler)]),
            kind="class_def",
        )
        result = self.compare(pin=[pin_record(whole_root)], candidate=[candidate_record(whole_root)])
        self.assertEqual(result["results"][0]["outcome"], "match")

    def test_exception_handler_keeps_form_arm_order_types_binder_and_body_distinct(self):
        first = rescue_arm(call("implicit", "first"), [type_path("Socket", "Error"), type_path("IO", "Error")], "error")
        second = rescue_arm(call("implicit", "second"), [type_path("Socket", "Error"), type_path("IO", "Error")], "error")
        expected = root(exception_handler(
            protected=call("implicit", "work"),
            rescues=[first, second],
            else_arm={"tag": "exception_else", "body": call("implicit", "success")},
            ensure_arm={"tag": "exception_ensure", "body": call("implicit", "cleanup")},
            form="implicit",
        ), kind="exception_handler")

        altered = copy.deepcopy(expected)
        altered["value"]["form"] = "explicit"
        result = self.compare(pin=[pin_record(expected)], candidate=[candidate_record(altered)])
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.form")

        altered = copy.deepcopy(expected)
        altered["value"]["rescues"].reverse()
        result = self.compare(pin=[pin_record(expected)], candidate=[candidate_record(altered)])
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.rescues[0].body.name")

        altered = copy.deepcopy(expected)
        altered["value"]["rescues"][0]["types"][0]["segments"][0] = "Other"
        result = self.compare(pin=[pin_record(expected)], candidate=[candidate_record(altered)])
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.rescues[0].types[0].segments[0]")

        altered = copy.deepcopy(expected)
        altered["value"]["rescues"][0]["binder"] = "other"
        result = self.compare(pin=[pin_record(expected)], candidate=[candidate_record(altered)])
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.rescues[0].binder")

        altered = copy.deepcopy(expected)
        altered["value"]["ensure"]["body"] = call("implicit", "different_cleanup")
        result = self.compare(pin=[pin_record(expected)], candidate=[candidate_record(altered)])
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.ensure.body.name")

    def test_typed_function_root_and_implicit_handler_are_retained(self):
        value = root({
            "tag": "function_def",
            "name": "recover",
            "signature": {"tag": "function_signature", "parameters": [], "return_type": type_path("Int32")},
            "body": {"tag": "function_body", "value": exception_handler(
                protected=call("implicit", "work"),
                rescues=[rescue_arm(call("implicit", "fallback"), [type_path("Error")])],
                form="implicit",
            )},
        }, kind="function_def")
        self.assertEqual(self.compare(pin=[pin_record(value)], candidate=[candidate_record(value)])["results"][0]["outcome"], "match")

        changed = copy.deepcopy(value)
        changed["value"]["signature"]["return_type"] = type_path("UInt32")
        result = self.compare(pin=[pin_record(value)], candidate=[candidate_record(changed)])
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.signature.return_type.segments[0]")

    def test_untyped_method_root_is_mapped_before_candidate_unsupported_gap(self):
        value = root(method_definition("recover", var("work")), kind="method_def")
        result = self.compare(
            pin=[pin_record(value)],
            candidate=[candidate_record(status="unsupported")],
        )
        self.assertEqual(result["results"][0]["outcome"], "unsupported_gap")

    def test_assignment_projection_preserves_both_sides_and_type_shape(self):
        expected = root(assignment(var("result"), call("implicit", "compute")), kind="assign")
        self.assertEqual(self.compare(pin=[pin_record(expected)], candidate=[candidate_record(expected)])["results"][0]["outcome"], "match")
        changed_target = root(assignment(call("implicit", "result"), call("implicit", "compute")), kind="assign")
        result = self.compare(pin=[pin_record(expected)], candidate=[candidate_record(changed_target)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.target.args")

        changed_value = root(assignment(var("result"), var("compute")), kind="assign")
        result = self.compare(pin=[pin_record(expected)], candidate=[candidate_record(changed_value)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.value.args")

    def test_handler_projection_rejects_malformed_order_and_incomplete_wrappers(self):
        typed = rescue_arm(call("implicit", "typed"), [type_path("Error")])
        catchall = rescue_arm(call("implicit", "catchall"), None, "error")
        invalid = (
            exception_handler(rescues=[]),
            exception_handler(rescues=[], else_arm={"tag": "exception_else", "body": var("else")}),
            exception_handler(rescues=[var("not_a_rescue_arm")]),
            exception_handler(rescues=[catchall, typed]),
            exception_handler(rescues=[rescue_arm(var("body"), [])]),
            exception_handler(rescues=[rescue_arm(var("body"), [type_path()])]),
            exception_handler(rescues=[typed], ensure_arm={"tag": "exception_else", "body": var("ensure")}),
            exception_handler(rescues=[typed], form="suffix"),
        )
        for value in invalid:
            with self.subTest(value=value):
                self.assert_contract_error(lambda v=value: self.compare(pin=[pin_record(root(v, kind="exception_handler"))]))

        malformed = root(class_definition(type_path("Example"), [method_definition("run", var("work"))]), kind="class_def")
        malformed["value"]["body"]["members"][0]["signature"]["parameters"].append(var("unexpected"))
        self.assert_contract_error(lambda: self.compare(pin=[pin_record(malformed)]), "empty-parameter subset")

        malformed = root(class_definition(type_path("Example"), [method_definition("run", var("work"))]), kind="class_def")
        malformed["value"]["body"]["members"][0]["signature"]["surprise"] = True
        self.assert_contract_error(lambda: self.compare(pin=[pin_record(malformed)]), "keys differ")

    def test_pin_syntax_error_controls_remain_distinct_from_normalized_matches(self):
        pin = {
            "schema": diff.RECORD_SCHEMA,
            "fixture": FIXTURE_ID,
            "parser_status": "syntax_error",
            "source_sha256": hashlib.sha256(SOURCE).hexdigest(),
            "message": "malformed rescue order",
            "line": 4,
            "column": 1,
        }
        candidate = candidate_record(status="rejected")
        manifest = copy.deepcopy(self.manifest)
        manifest["fixtures"][0]["expected_pin_parser_status"] = "syntax_error"
        result = self.compare(pin=[pin], candidate=[candidate], manifest=manifest)
        self.assertEqual(result["results"][0]["outcome"], "both_refused_distinctly")

    def test_plain_string_root_matches_by_decoded_value(self):
        expected = root(string("café\n"), kind="string")
        result = self.compare(pin=[pin_record(expected)], candidate=[candidate_record(expected)])
        self.assertEqual(result["results"][0]["outcome"], "match")

    def test_interpolated_string_preserves_ordered_text_and_expression_pieces(self):
        expected = root(
            interpolated([string("left"), var("name"), string("right")]),
            kind="interpolated",
        )
        result = self.compare(pin=[pin_record(expected)], candidate=[candidate_record(expected)])
        self.assertEqual(result["results"][0]["outcome"], "match")

        reordered = root(
            interpolated([string("right"), var("name"), string("left")]),
            kind="interpolated",
        )
        result = self.compare(pin=[pin_record(expected)], candidate=[candidate_record(reordered)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.pieces[0].value")

    def test_interpolated_literal_fold_can_be_a_whole_root_string(self):
        normalized = root(string("literal"), kind="string")
        result = self.compare(pin=[pin_record(normalized)], candidate=[candidate_record(normalized)])
        self.assertEqual(result["results"][0]["outcome"], "match")

    def test_literal_interpolation_fixture_is_a_quoted_string_expression(self):
        packet = Path(__file__).resolve().parent
        manifest = json.loads((packet / "fixture-manifest.json").read_text(encoding="utf-8"))
        row = next(item for item in manifest["fixtures"] if item["id"] == "19-literal-interpolation-root")
        source = (packet / row["path"]).read_bytes()
        self.assertEqual(source, b'"#{"literal"}"\n')
        self.assertEqual(row["expected_pin_parser_status"], "ast")
        self.assertEqual(row["bytes"], len(source))
        self.assertEqual(row["sha256"], hashlib.sha256(source).hexdigest())

    def test_compositional_nested_handler_fixture_is_frozen_as_a_whole_root_input(self):
        packet = Path(__file__).resolve().parent
        manifest = json.loads((packet / "fixture-manifest.json").read_text(encoding="utf-8"))
        self.assertEqual(manifest["projection_schema"], "common-control-ast-normalized/v4")
        self.assertEqual(len(manifest["fixtures"]), 92)
        row = next(item for item in manifest["fixtures"] if item["id"] == "method-rescue-20-nominal-sibling-nested-outer-rescue")
        source = (packet / row["path"]).read_bytes()
        self.assertEqual(source, b"class NominalSiblingNestedOuterRescue\n  def recover\n    begin\n      work\n    rescue InnerError\n      inside\n    end\n    after\n  rescue OuterError\n    outside\n  end\nend\n")
        self.assertEqual(row["expected_pin_parser_status"], "ast")
        self.assertEqual(row["comparison_role"], "admitted_match_candidate")
        self.assertEqual(row["bytes"], len(source))
        self.assertEqual(row["sha256"], hashlib.sha256(source).hexdigest())

    def test_interpolation_does_not_rewrite_a_bare_call_as_a_variable(self):
        pin_value = root(interpolated([{"tag": "call", "form": "implicit", "name": "name", "receiver": None, "args": []}]), kind="interpolated")
        candidate_value = root(interpolated([var("name")]), kind="interpolated")
        result = self.compare(pin=[pin_record(pin_value)], candidate=[candidate_record(candidate_value)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.pieces[0].args")

    def test_interpolated_root_requires_canonical_nontext_piece_shape(self):
        cases = (
            interpolated([]),
            interpolated([string("all text")]),
            interpolated([string("left"), string("right"), var("name")]),
            interpolated([string(""), var("name")]),
            interpolated([string("left"), {"tag": "expression", "value": var("name")}]),
        )
        for value in cases:
            with self.subTest(value=value):
                row = pin_record(root(value, kind="interpolated"))
                self.assert_contract_error(lambda r=row: self.compare(pin=[r]))

    def test_string_tags_have_exact_closed_fields(self):
        row = candidate_record(root(string("x"), kind="string"))
        row["normalized"]["value"]["surprise"] = True
        self.assert_contract_error(lambda: self.compare(candidate=[row]), "keys differ")

    def test_candidate_must_compare_actual_root_not_find_case_descendant(self):
        actual_root = root({"tag": "seq", "items": [case_node()]}, kind="seq")
        result = self.compare(candidate=[candidate_record(actual_root)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.kind")

    def test_mapped_records_require_the_outer_root_wrapper(self):
        malformed = case_node()
        self.assert_contract_error(
            lambda: self.compare(pin=[pin_record(malformed)]),
            "outer root wrapper",
        )
        self.assert_contract_error(
            lambda: self.compare(candidate=[candidate_record(malformed)]),
            "outer root wrapper",
        )

    def test_root_wrapper_cannot_be_smuggled_into_a_descendant(self):
        malformed = root()
        malformed["value"]["subject"] = root(var("nested"), kind="var")
        self.assert_contract_error(
            lambda: self.compare(candidate=[candidate_record(malformed)]),
            "reserved tag 'root'",
        )

    def test_when_node_is_allowed_only_in_case_whens(self):
        malformed = root(case_node(otherwise=when(var("flag"), number("1"))))
        self.assert_contract_error(
            lambda: self.compare(candidate=[candidate_record(malformed)]),
            "reserved tag 'when'",
        )

    def test_fixture_source_tampering_is_rejected(self):
        path = self.root / "fixtures/08-top-level-case-subject-if.cr"
        path.write_bytes(SOURCE + b"\n")
        self.assert_contract_error(lambda: diff.authenticate_fixtures(self.manifest, self.root), "authentication failed")

    def test_probe_source_digest_must_match_authenticated_bytes(self):
        bad = pin_record(source_sha256="f" * 64)
        self.assert_contract_error(lambda: self.compare(pin=[bad]), "source hash")

    def test_empty_manifest_fixtures_are_rejected(self):
        manifest = copy.deepcopy(self.manifest)
        manifest["fixtures"] = []
        self.assert_contract_error(lambda: diff.validate_manifest(manifest), "nonempty")

    def test_empty_or_duplicate_fixture_ids_are_rejected(self):
        for ids in (("",), (FIXTURE_ID, FIXTURE_ID)):
            manifest = copy.deepcopy(self.manifest)
            first = manifest["fixtures"][0]
            first["id"] = ids[0]
            if len(ids) == 2:
                second = copy.deepcopy(first)
                second["path"] = "fixtures/other.cr"
                second["id"] = ids[1]
                manifest["fixtures"].append(second)
            self.assert_contract_error(lambda m=manifest: diff.validate_manifest(m))

    def test_non_string_comparison_roles_are_rejected_as_contract_errors(self):
        for role in ([], {}, None):
            manifest = copy.deepcopy(self.manifest)
            manifest["fixtures"][0]["comparison_role"] = role
            self.assert_contract_error(lambda m=manifest: diff.validate_manifest(m), "comparison_role")

    def test_mapped_record_without_normalized_tree_is_rejected(self):
        pin = pin_record()
        del pin["normalized"]
        candidate = candidate_record()
        del candidate["normalized"]
        self.assert_contract_error(lambda: self.compare(pin=[pin]), "keys differ")
        self.assert_contract_error(lambda: self.compare(candidate=[candidate]), "keys differ")

    def test_incomparable_record_cannot_smuggle_normalized_tree(self):
        row = pin_record(projection_status="incomparable", projection_error="unsupported")
        self.assert_contract_error(lambda: self.compare(pin=[row]), "keys differ")

    def test_unknown_node_fields_and_tags_are_rejected(self):
        row = pin_record()
        row["normalized"]["value"]["surprise"] = True
        self.assert_contract_error(lambda: self.compare(pin=[row]), "keys differ")
        row = pin_record()
        row["normalized"]["value"]["tag"] = "hidden-case-descendant"
        self.assert_contract_error(lambda: self.compare(pin=[row]), "unknown")

    def test_numeric_kind_loss_is_rejected(self):
        row = pin_record()
        row["normalized"]["value"]["subject"]["then"]["kind"] = "i64"
        self.assert_contract_error(lambda: self.compare(pin=[row]), "decimal i32")

    def test_unknown_and_input_error_statuses_are_rejected(self):
        for status in ("input_error", "future_status"):
            row = pin_record(parser_status=status)
            self.assert_contract_error(lambda r=row: self.compare(pin=[r]), "unsupported parser status")

    def test_candidate_unknown_status_is_rejected(self):
        for status in ("accepted", "input_error"):
            row = candidate_record(status=status)
            self.assert_contract_error(lambda r=row: self.compare(candidate=[r]), "unknown parser status")

    def test_unknown_projection_status_is_rejected(self):
        row = pin_record(projection_status="maybe")
        self.assert_contract_error(lambda: self.compare(pin=[row]), "unknown or missing projection status")

    def test_invalid_candidate_issue_range_is_rejected(self):
        row = candidate_record(status="rejected")
        row["issue"]["range"]["end_byte"] = len(SOURCE) + 1
        self.assert_contract_error(lambda: self.compare(candidate=[row]), "invalid byte bounds")

    def test_path_traversal_is_rejected(self):
        manifest = copy.deepcopy(self.manifest)
        manifest["fixtures"][0]["path"] = "../outside.cr"
        self.assert_contract_error(lambda: diff.validate_manifest(manifest), "relative POSIX path")

    def test_record_count_and_order_must_exactly_match(self):
        self.assert_contract_error(lambda: self.compare(pin=[]), "row count/order")
        duplicate = [pin_record(), pin_record()]
        self.assert_contract_error(lambda: self.compare(pin=duplicate), "row count/order")
        extra = pin_record()
        extra["fixture"] = "unlisted-fixture"
        self.assert_contract_error(lambda: self.compare(pin=[extra]), "row count/order")

    def test_unsupported_and_rejected_remain_distinct(self):
        pin = pin_record()
        unsupported = candidate_record(status="unsupported")
        rejected = candidate_record(status="rejected")
        self.assertEqual(diff.classify(pin, unsupported)["outcome"], "unsupported_gap")
        self.assertEqual(diff.classify(pin, rejected)["outcome"], "rejection_disagreement")

    def test_pin_syntax_error_and_candidate_acceptance_is_not_a_match(self):
        pin = {
            "schema": diff.RECORD_SCHEMA,
            "fixture": FIXTURE_ID,
            "parser_status": "syntax_error",
            "source_sha256": hashlib.sha256(SOURCE).hexdigest(),
            "message": "syntax error",
            "line": 1,
            "column": 1,
        }
        manifest = copy.deepcopy(self.manifest)
        manifest["fixtures"][0]["expected_pin_parser_status"] = "syntax_error"
        result = self.compare(pin=[pin], candidate=[candidate_record()], manifest=manifest)
        self.assertEqual(result["results"][0]["outcome"], "candidate_accepts_pin_syntax_error")

    def test_duplicate_json_object_keys_are_rejected(self):
        path = self.root / "records.jsonl"
        path.write_text('{"fixture":"x","fixture":"y"}\n', encoding="utf-8")
        self.assert_contract_error(lambda: diff.load_jsonl(path, "test"), "duplicate JSON object key")

    def test_symlink_fixture_is_rejected(self):
        path = self.root / "fixtures/08-top-level-case-subject-if.cr"
        real = self.root / "fixtures/real.cr"
        path.rename(real)
        path.symlink_to(real.name)
        self.assert_contract_error(lambda: diff.authenticate_fixtures(self.manifest, self.root), "symlink")


if __name__ == "__main__":
    unittest.main()
