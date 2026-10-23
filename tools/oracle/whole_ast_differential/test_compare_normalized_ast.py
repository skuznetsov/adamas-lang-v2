"""Pure-stdlib falsifiers for the offline normalized-AST comparator contract."""
from __future__ import annotations

import copy
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

import compare_normalized_ast as diff


SOURCE = b"case if flag\n  1\nelse\n  2\nend\nwhen 1\n  10\nelse\n  20\nend\n"
FIXTURE_ID = "case-subject-if-08"
CURRENT_PROJECTION_SCHEMA = "common-control-ast-normalized/v13"


def number(text):
    return {"tag": "number", "text": text, "kind": "i32"}


def var(name):
    return {"tag": "var", "name": name}


def instance_var(name):
    return {"tag": "instance_var", "name": name}


def string(value):
    return {"tag": "string", "value": value}


def interpolated(pieces):
    return {"tag": "interpolated", "pieces": pieces}


def range_literal(left, right, exclusive=False):
    return {"tag": "range_literal", "exclusive": exclusive, "left": left, "right": right}


def pointer_of(expression):
    return {"tag": "pointer_of", "expression": expression}


def array_literal(elements, element_type=None):
    return {"tag": "array_literal", "elements": elements, "element_type": element_type}


def type_path(*segments, absolute=False):
    return {"tag": "type_path", "absolute": absolute, "segments": list(segments)}


def assignment(target, value):
    return {"tag": "assign", "target": target, "value": value}


def multi_assignment(targets, values):
    return {"tag": "multi_assign", "targets": targets, "values": values}


def op_assignment(target, op, value):
    return {"tag": "op_assign", "target": target, "op": op, "value": value}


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


def method_definition(name, body, parameters=None, return_type=None):
    return {
        "tag": "method_def",
        "name": name,
        "signature": {
            "tag": "method_signature",
            "parameters": [] if parameters is None else parameters,
            "return_type": return_type,
        },
        "body": {"tag": "method_body", "value": body},
    }


def function_definition(name, body, parameters, return_type):
    return {
        "tag": "function_def",
        "name": name,
        "signature": {"tag": "function_signature", "parameters": parameters, "return_type": return_type},
        "body": {"tag": "function_body", "value": body},
    }


def prefix_loop(polarity, condition, body):
    return {"tag": "prefix_loop", "polarity": polarity, "condition": condition, "body": body}


def control_transfer(kind, value=None):
    return {"tag": "control_transfer", "kind": kind, "value": value}


def class_definition(name, members):
    return {
        "tag": "class_def",
        "name": name,
        "body": {"tag": "class_body", "members": members},
    }


def call(form, name, receiver=None, args=None, block=None):
    return {
        "tag": "call",
        "form": form,
        "name": name,
        "receiver": receiver,
        "args": [] if args is None else args,
        "block": block,
    }


def call_block(parameters=None, body=None):
    return {
        "tag": "block",
        "parameters": [] if parameters is None else parameters,
        "body": {"tag": "nop"} if body is None else body,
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
        "projection_schema": CURRENT_PROJECTION_SCHEMA,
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

    def compare_v13(self, pin=None, candidate=None, manifest=None):
        manifest = copy.deepcopy(self.manifest if manifest is None else manifest)
        manifest["projection_schema"] = CURRENT_PROJECTION_SCHEMA
        pin = [pin_record()] if pin is None else pin
        candidate = [candidate_record()] if candidate is None else candidate
        return diff.compare_records(manifest, self.root, pin, candidate)

    def test_positive_exact_root_match(self):
        result = self.compare()
        self.assertEqual(result["results"][0]["outcome"], "match")

    def test_pointer_of_is_a_single_expression_child_in_any_expression_slot(self):
        direct = root(pointer_of(var("address")), kind="pointer_of")
        self.assertEqual(self.compare(pin=[pin_record(direct)], candidate=[candidate_record(direct)])[
            "results"][0]["outcome"], "match")

        nested = root(
            call("parenthesized_direct", "consume", args=[pointer_of(number("7"))]),
            kind="call",
        )
        self.assertEqual(self.compare(pin=[pin_record(nested)], candidate=[candidate_record(nested)])[
            "results"][0]["outcome"], "match")

        direct_assignment = root(
            pointer_of(assignment(var("x"), number("1"))),
            kind="pointer_of",
        )
        self.assertEqual(
            self.compare(
                pin=[pin_record(direct_assignment)],
                candidate=[candidate_record(direct_assignment)],
            )["results"][0]["outcome"],
            "match",
        )

        changed_operand = root(pointer_of(var("other")), kind="pointer_of")
        result = self.compare(pin=[pin_record(direct)], candidate=[candidate_record(changed_operand)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.expression.name")

    def test_pointer_of_projection_rejects_missing_or_extra_operand_fields(self):
        malformed = (
            {"tag": "pointer_of"},
            {"tag": "pointer_of", "expression": number("1"), "operands": []},
            {"tag": "pointer_of", "expression": {"tag": "class_var", "name": "@@state"}},
        )
        for value in malformed:
            with self.subTest(value=value):
                self.assert_contract_error(
                    lambda v=value: self.compare(pin=[pin_record(root(v, kind="pointer_of"))])
                )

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

    def test_array_literal_contract_accepts_typed_empty_and_ordered_untyped_values(self):
        diff.validate_normalized(array_literal([], type_path("Int32")))
        diff.validate_normalized(array_literal([], type_path("Collections", "Vector", absolute=True)))
        diff.validate_normalized(array_literal([number("1"), string("two")]))

    def test_array_literal_contract_rejects_invalid_type_shapes_and_extra_fields(self):
        malformed = (
            array_literal([], None),
            array_literal([number("1")], number("2")),
            array_literal([number("1")], {"tag": "generic_type", "path": type_path("Array", "Int32")}),
            {**array_literal([], type_path("Int32")), "name": "named"},
            {"tag": "array_literal", "element_type": type_path("Int32")},
            {"tag": "array_literal", "elements": []},
            {"tag": "array_literal", "elements": (number("1"),), "element_type": None},
            array_literal([type_path("Int32")]),
            array_literal([{**number("1"), "extra": True}]),
        )
        for value in malformed:
            with self.subTest(value=value):
                self.assert_contract_error(lambda v=value: diff.validate_normalized(v))

    def test_array_literal_children_remain_ordered_inside_a_whole_root(self):
        expected = root({"tag": "seq", "items": [array_literal([number("1"), number("2")])]}, kind="seq")
        reordered = root({"tag": "seq", "items": [array_literal([number("2"), number("1")])]}, kind="seq")
        result = self.compare(pin=[pin_record(expected)], candidate=[candidate_record(reordered)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.items[0].elements[0].text")

    def test_array_literal_type_path_is_compared_exactly(self):
        expected = root({"tag": "seq", "items": [array_literal([], type_path("Int32"))]}, kind="seq")
        altered = root({"tag": "seq", "items": [array_literal([], type_path("String"))]}, kind="seq")
        result = self.compare(pin=[pin_record(expected)], candidate=[candidate_record(altered)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.items[0].element_type.segments[0]")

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

        var_value = root(var("items"), kind="var")
        call_value = root(call("implicit", "items"), kind="call")
        result = self.compare(pin=[pin_record(call_value)], candidate=[candidate_record(var_value)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")

    def test_v13_projection_version_accepts_parenthesized_receiver_arguments(self):
        expected = root(call(
            "receiver_parenthesized",
            "lookup",
            receiver=var("cache"),
            args=[var("key"), call("parenthesized_direct", "normalize", args=[var("raw")])],
        ), kind="call")
        manifest = copy.deepcopy(self.manifest)
        manifest["projection_schema"] = CURRENT_PROJECTION_SCHEMA
        result = diff.compare_records(
            manifest,
            self.root,
            [pin_record(expected)],
            [candidate_record(expected)],
        )
        self.assertEqual(result["results"][0]["outcome"], "match")

    def test_v12_projection_manifest_is_not_reinterpreted_as_v13(self):
        manifest = copy.deepcopy(self.manifest)
        manifest["projection_schema"] = "common-control-ast-normalized/v12"
        self.assert_contract_error(lambda: diff.validate_manifest(manifest), "unsupported projection schema")

    def test_receiver_command_arguments_keep_receiver_and_ordered_nested_arguments(self):
        expected = root(call(
            "receiver_command_arguments",
            "lookup",
            receiver=var("cache"),
            args=[var("key"), call("parenthesized_direct", "normalize", args=[var("raw")])],
        ), kind="call")
        result = self.compare_v13(pin=[pin_record(expected)], candidate=[candidate_record(expected)])
        self.assertEqual(result["results"][0]["outcome"], "match")

        one_argument = root(call(
            "receiver_command_arguments", "visit", receiver=var("visitor"), args=[var("item")],
        ), kind="call")
        result = self.compare_v13(pin=[pin_record(one_argument)], candidate=[candidate_record(one_argument)])
        self.assertEqual(result["results"][0]["outcome"], "match")

    def test_receiver_command_argument_and_receiver_mutations_keep_distinct_paths(self):
        expected = root(call(
            "receiver_command_arguments",
            "send",
            receiver=var("channel"),
            args=[var("first"), var("second")],
        ), kind="call")

        reordered = copy.deepcopy(expected)
        reordered["value"]["args"].reverse()
        result = self.compare_v13(pin=[pin_record(expected)], candidate=[candidate_record(reordered)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.args[0].name")

        receiver_shifted = copy.deepcopy(expected)
        receiver_shifted["value"]["receiver"] = var("first")
        result = self.compare_v13(pin=[pin_record(expected)], candidate=[candidate_record(receiver_shifted)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.receiver.name")

    def test_receiver_argument_projection_rejects_missing_reserved_and_legacy_shapes(self):
        malformed = (
            call("receiver_command_arguments", "lookup", receiver=None, args=[var("key")]),
            call("receiver_command_arguments", "lookup", receiver=var("cache"), args=[]),
            call("receiver_command_arguments", "[]", receiver=var("cache"), args=[var("key")]),
            call("receiver_command_arguments", "[]?", receiver=var("cache"), args=[var("key")]),
            call("receiver", "lookup", receiver=var("cache"), args=[var("key")]),
        )
        for value in malformed:
            with self.subTest(value=value):
                normalized = root(value, kind="call")
                self.assert_contract_error(
                    lambda v=normalized: self.compare_v13(
                        pin=[pin_record(v)], candidate=[candidate_record(v)],
                    )
                )

    def test_receiver_command_projection_requires_an_ordinary_selector_name(self):
        for name in ("lookup", "lookup?", "write!", "ReadValue", "if", "café"):
            with self.subTest(name=name):
                normalized = root(call(
                    "receiver_command_arguments", name, receiver=var("cache"), args=[var("key")],
                ), kind="call")
                result = self.compare_v13(pin=[pin_record(normalized)], candidate=[candidate_record(normalized)])
                self.assertEqual(result["results"][0]["outcome"], "match")

        for name in ("-", "+", "*", "/", "[]", "[]?", "1lookup", "lookup-name", "lookup!!"):
            with self.subTest(name=name):
                normalized = root(call(
                    "receiver_command_arguments", name, receiver=var("cache"), args=[var("key")],
                ), kind="call")
                self.assert_contract_error(
                    lambda value=normalized: self.compare_v13(
                        pin=[pin_record(value)], candidate=[candidate_record(value)],
                    )
                )

    def test_pin_probe_authenticates_unicode_receiver_command_name_bytes(self):
        temporary_parent = os.environ.get("TMPDIR")
        if not temporary_parent:
            self.skipTest("Pin probe integration requires the bounded runner TMPDIR")

        repo = Path(__file__).resolve().parents[3]
        packet = Path(__file__).resolve().parent
        fixture_manifest = json.loads((packet / "fixture-manifest.json").read_text(encoding="utf-8"))
        oracle_manifest = json.loads((repo / "tools/oracle/oracle-manifest.json").read_text(encoding="utf-8"))
        pin_authority = fixture_manifest["pin_authority"]
        pin_commit = oracle_manifest["oracle"]["commit"]
        pin_source = repo / ".cache/oracle" / f"crystal-{pin_commit}" / "source"
        crystal = pin_source / ".build/crystal"
        if not crystal.is_file():
            self.skipTest("the frozen Pin compiler is not prepared in this checkout")

        self.assertEqual(hashlib.sha256(crystal.read_bytes()).hexdigest(), pin_authority["crystal_sha256"])
        for relative, authority_key in (
            ("src/compiler/crystal/syntax/parser.cr", "parser_source_sha256"),
            ("src/compiler/crystal/syntax/lexer.cr", "lexer_source_sha256"),
            ("src/compiler/crystal/syntax/ast.cr", "ast_source_sha256"),
        ):
            self.assertEqual(
                hashlib.sha256((pin_source / relative).read_bytes()).hexdigest(),
                pin_authority[authority_key],
                relative,
            )

        source = "def probe\n  receiver.café key\nend\n".encode("utf-8")
        source_sha = hashlib.sha256(source).hexdigest()
        with tempfile.TemporaryDirectory(prefix="pin-unicode-selector-", dir=temporary_parent) as temporary:
            scratch = Path(temporary)
            fixture_root = scratch / "fixtures"
            fixture_root.mkdir()
            (fixture_root / "unicode-receiver-command.cr").write_bytes(source)
            manifest = {
                "schema": "common-control-ast-diff/v2",
                "fixtures": [{
                    "id": "unicode-receiver-command",
                    "path": "fixtures/unicode-receiver-command.cr",
                    "bytes": len(source),
                    "sha256": source_sha,
                }],
            }
            manifest_path = scratch / "manifest.json"
            manifest_path.write_text(json.dumps(manifest), encoding="utf-8")

            runtime = scratch / "runtime"
            for name in ("home", "cache", "xdg"):
                (runtime / name).mkdir(parents=True, exist_ok=True)
            crystal_env = dict(os.environ)
            crystal_env.update({
                "CRYSTAL_PATH": f"{pin_source / 'src'}:{pin_source / 'lib'}",
                "CRYSTAL_CACHE_DIR": str(runtime / "cache"),
                "HOME": str(runtime / "home"),
                "XDG_CACHE_HOME": str(runtime / "xdg"),
                "CRYSTAL_WORKERS": "1",
            })
            probe_binary = scratch / "pin-normalized-ast-probe"
            build = subprocess.run(
                [str(crystal), "build", str(packet / "pin_normalized_ast_probe.cr"), "-o", str(probe_binary)],
                cwd=repo,
                env=crystal_env,
                capture_output=True,
                text=True,
                timeout=120,
                check=False,
            )
            self.assertEqual(build.returncode, 0, build.stderr)

            result = subprocess.run(
                [str(probe_binary), str(manifest_path), str(scratch)],
                cwd=repo,
                env=crystal_env,
                capture_output=True,
                text=True,
                timeout=30,
                check=False,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            records = [json.loads(line) for line in result.stdout.splitlines()]
            self.assertEqual(len(records), 1)
            record = records[0]
            self.assertEqual(record["parser_status"], "ast")
            self.assertEqual(record["projection_status"], "mapped")
            self.assertEqual(record["source_sha256"], source_sha)
            method = record["normalized"]["value"]
            call_node = method["body"]["value"]
            self.assertEqual(call_node["tag"], "call")
            self.assertEqual(call_node["form"], "receiver_command_arguments")
            self.assertEqual(call_node["name"], "café")
            self.assertEqual(call_node["receiver"]["name"], "receiver")
            self.assertEqual([argument["name"] for argument in call_node["args"]], ["key"])

    def test_receiver_argument_blocks_stay_on_their_call_owner(self):
        payload = call_block(["item"], {"tag": "seq", "items": [var("prepare"), var("finish")]})
        inner = call(
            "receiver_command_arguments",
            "visit",
            receiver=var("collection"),
            args=[var("item")],
            block=payload,
        )
        attached = root(call("parenthesized_direct", "consume", args=[inner]), kind="call")
        result = self.compare_v13(pin=[pin_record(attached)], candidate=[candidate_record(attached)])
        self.assertEqual(result["results"][0]["outcome"], "match")

        wrong_owner = copy.deepcopy(attached)
        outer_call = wrong_owner["value"]
        nested_call = outer_call["args"][0]
        outer_call["block"] = nested_call["block"]
        nested_call["block"] = None
        result = self.compare_v13(pin=[pin_record(attached)], candidate=[candidate_record(wrong_owner)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.args[0].block")

    def test_index_reads_keep_distinct_safe_form_and_ordered_zero_to_many_arguments(self):
        values = (
            call("index_read", "[]", receiver=var("bytes"), args=[]),
            call("index_read", "[]", receiver=var("bytes"), args=[var("cursor")]),
            call("index_read", "[]", receiver=var("bytes"), args=[var("cursor"), var("width")]),
            call("index_read_safe", "[]?", receiver=var("bytes"), args=[]),
            call("index_read_safe", "[]?", receiver=var("bytes"), args=[var("cursor"), var("width")]),
        )
        for value in values:
            with self.subTest(form=value["form"], name=value["name"], args=value["args"]):
                normalized = root(value, kind="call")
                self.assertEqual(
                    self.compare(pin=[pin_record(normalized)], candidate=[candidate_record(normalized)])[
                        "results"][0
                    ]["outcome"],
                    "match",
                )

    def test_index_read_argument_order_and_nested_comma_ownership_are_preserved(self):
        nested = call(
            "index_read",
            "[]",
            receiver=call("implicit_arguments", "bytes", args=[var("selector")]),
            args=[
                call("parenthesized_direct", "pair", args=[var("cursor"), var("width")]),
                range_literal(var("start"), var("finish")),
            ],
        )
        expected = root(nested, kind="call")
        self.assertEqual(
            self.compare(pin=[pin_record(expected)], candidate=[candidate_record(expected)])[
                "results"][0
            ]["outcome"],
            "match",
        )

        ordered = root(call("index_read", "[]", receiver=var("bytes"), args=[var("cursor"), var("width")]), kind="call")
        reversed_args = copy.deepcopy(ordered)
        reversed_args["value"]["args"].reverse()
        result = self.compare(pin=[pin_record(ordered)], candidate=[candidate_record(reversed_args)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.args[0].name")

    def test_index_forms_reject_reserved_names_and_invalid_receiver_or_block_shapes(self):
        malformed = (
            call("index_read", "[]?", receiver=var("bytes"), args=[]),
            call("index_read_safe", "[]", receiver=var("bytes"), args=[]),
            call("index_read", "[]=", receiver=var("bytes"), args=[]),
            call("index_write", "[]=", receiver=var("bytes"), args=[var("cursor"), var("value")]),
            call("index_read", "[]", receiver=None, args=[]),
            call("index_read_safe", "[]?", receiver=None, args=[]),
            call("index_read", "[]", receiver=var("bytes"), args=[], block=call_block()),
            call("index_read_safe", "[]?", receiver=var("bytes"), args=[], block=call_block()),
        )
        for value in malformed:
            with self.subTest(value=value):
                self.assert_contract_error(
                    lambda v=value: self.compare(pin=[pin_record(root(v, kind="call"))])
                )

        non_index_calls = {
            "implicit": lambda name: call("implicit", name),
            "implicit_arguments": lambda name: call("implicit_arguments", name, args=[var("cursor")]),
            "parenthesized_direct": lambda name: call("parenthesized_direct", name),
            "receiver": lambda name: call("receiver", name, receiver=var("bytes")),
            "receiver_parenthesized": lambda name: call("receiver_parenthesized", name, receiver=var("bytes")),
        }
        for form, make_call in non_index_calls.items():
            for reserved_name in ("[]", "[]?"):
                with self.subTest(form=form, reserved_name=reserved_name):
                    value = root(make_call(reserved_name), kind="call")
                    self.assert_contract_error(lambda v=value: self.compare(pin=[pin_record(v)]))

        malformed_args = root(call("index_read", "[]", receiver=var("bytes"), args=[]), kind="call")
        malformed_args["value"]["args"] = (var("cursor"),)
        self.assert_contract_error(lambda: self.compare(pin=[pin_record(malformed_args)]), "must be a list")

    def test_instance_variable_receiver_is_distinct_inside_the_full_definition_root(self):
        whole_root = root(
            class_definition(type_path("InstanceVariableReceiver"), [method_definition(
                "run",
                call("receiver", "inspect", receiver=instance_var("@state")),
            )]),
            kind="class_def",
        )
        self.assertEqual(self.compare(pin=[pin_record(whole_root)], candidate=[candidate_record(whole_root)])[
            "results"][0]["outcome"], "match")

        local_receiver = copy.deepcopy(whole_root)
        local_receiver["value"]["body"]["members"][0]["body"]["value"]["receiver"] = var("state")
        result = self.compare(pin=[pin_record(whole_root)], candidate=[candidate_record(local_receiver)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(
            result["results"][0]["difference"]["path"],
            "$.value.body.members[0].body.value.receiver.name",
        )
        self.assertEqual(result["results"][0]["difference"]["pin"], "@state")
        self.assertEqual(result["results"][0]["difference"]["candidate"], "state")

        renamed_receiver = copy.deepcopy(whole_root)
        renamed_receiver["value"]["body"]["members"][0]["body"]["value"]["receiver"]["name"] = "@other"
        result = self.compare(pin=[pin_record(whole_root)], candidate=[candidate_record(renamed_receiver)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(
            result["results"][0]["difference"]["path"],
            "$.value.body.members[0].body.value.receiver.name",
        )

        receiver_dropped = copy.deepcopy(whole_root)
        dropped_call = receiver_dropped["value"]["body"]["members"][0]["body"]["value"]
        dropped_call["form"] = "implicit"
        dropped_call["receiver"] = None
        result = self.compare(pin=[pin_record(whole_root)], candidate=[candidate_record(receiver_dropped)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.body.members[0].body.value.form")

    def test_instance_variable_schema_rejects_unknown_fields_and_invalid_spellings(self):
        valid = root(instance_var("@state"), kind="instance_var")

        extra_field = copy.deepcopy(valid)
        extra_field["value"]["scope"] = "instance"
        self.assert_contract_error(lambda: self.compare(pin=[pin_record(extra_field)]), "keys differ")

        missing_name = copy.deepcopy(valid)
        del missing_name["value"]["name"]
        self.assert_contract_error(lambda: self.compare(pin=[pin_record(missing_name)]), "keys differ")

        malformed_names = (None, "state", "@", "@@state", "@Upper", "@9state", "@bad?", "@bad-name")
        for name in malformed_names:
            malformed = root(instance_var(name), kind="instance_var")
            with self.subTest(name=name):
                self.assert_contract_error(lambda v=malformed: self.compare(pin=[pin_record(v)]))

        self.assert_contract_error(lambda: self.compare(pin=[pin_record(root(instance_var("@state"), kind="var"))]))
        self.assert_contract_error(lambda: self.compare(pin=[pin_record(root({"tag": "read_instance_var"}, kind="read_instance_var"))]))

    def test_block_calls_preserve_payload_and_command_arguments(self):
        empty = root(call("implicit", "visit", block=call_block()), kind="call")
        self.assertEqual(self.compare(pin=[pin_record(empty)], candidate=[candidate_record(empty)])["results"][0]["outcome"], "match")

        singleton = root(call("implicit", "visit", block=call_block(["item"], var("item"))), kind="call")
        self.assertEqual(self.compare(pin=[pin_record(singleton)], candidate=[candidate_record(singleton)])["results"][0]["outcome"], "match")

        command = root(call(
            "implicit_arguments",
            "consume",
            args=[var("first"), var("second")],
            block=call_block(["item"], {"tag": "seq", "items": [var("prepare"), var("finish")]}),
        ), kind="call")
        self.assertEqual(self.compare(pin=[pin_record(command)], candidate=[candidate_record(command)])["results"][0]["outcome"], "match")

    def test_parenthesized_direct_brace_calls_preserve_zero_and_ordered_arguments(self):
        empty = root(call("parenthesized_direct", "visit", block=call_block()), kind="call")
        result = self.compare(pin=[pin_record(empty)], candidate=[candidate_record(empty)])
        self.assertEqual(result["results"][0]["outcome"], "match")

        erased_form = copy.deepcopy(empty)
        erased_form["value"]["form"] = "implicit"
        result = self.compare(pin=[pin_record(empty)], candidate=[candidate_record(erased_form)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.form")

        ordered = root(call(
            "parenthesized_direct",
            "visit",
            args=[var("first"), var("second")],
            block=call_block(["item"], var("item")),
        ), kind="call")
        result = self.compare(pin=[pin_record(ordered)], candidate=[candidate_record(ordered)])
        self.assertEqual(result["results"][0]["outcome"], "match")

        reordered = copy.deepcopy(ordered)
        reordered["value"]["args"].reverse()
        result = self.compare(pin=[pin_record(ordered)], candidate=[candidate_record(reordered)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.args[0].name")

    def test_no_block_command_calls_preserve_ordered_arguments(self):
        command = root(call(
            "implicit_arguments",
            "consume",
            args=[var("first"), var("second")],
        ), kind="call")
        result = self.compare(pin=[pin_record(command)], candidate=[candidate_record(command)])
        self.assertEqual(result["results"][0]["outcome"], "match")

        reordered = copy.deepcopy(command)
        reordered["value"]["args"].reverse()
        result = self.compare(pin=[pin_record(command)], candidate=[candidate_record(reordered)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.args[0].name")

    def test_block_parameter_and_body_order_change_the_full_class_method_root(self):
        whole_root = root(
            class_definition(type_path("BlockOrder"), [method_definition(
                "run",
                call("implicit", "visit", block=call_block(
                    ["first", "second"],
                    {"tag": "seq", "items": [var("prepare"), var("finish")]},
                )),
            )]),
            kind="class_def",
        )
        self.assertEqual(self.compare(pin=[pin_record(whole_root)], candidate=[candidate_record(whole_root)])["results"][0]["outcome"], "match")

        changed_parameters = copy.deepcopy(whole_root)
        changed_parameters["value"]["body"]["members"][0]["body"]["value"]["block"]["parameters"].reverse()
        result = self.compare(pin=[pin_record(whole_root)], candidate=[candidate_record(changed_parameters)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.body.members[0].body.value.block.parameters[0]")

        changed_body = copy.deepcopy(whole_root)
        changed_body["value"]["body"]["members"][0]["body"]["value"]["block"]["body"]["items"].reverse()
        result = self.compare(pin=[pin_record(whole_root)], candidate=[candidate_record(changed_body)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.body.members[0].body.value.block.body.items[0].name")

    def test_detached_or_wrong_owner_block_differs_in_the_full_nested_root(self):
        payload = call_block(["item"], var("item"))

        def nested_root(inner_block=None, outer_block=None):
            return root(
                class_definition(type_path("BlockOwner"), [method_definition(
                    "run",
                    call("parenthesized_direct", "dispatch", args=[
                        call("implicit", "visit", block=inner_block),
                    ], block=outer_block),
                )]),
                kind="class_def",
            )

        attached = nested_root(inner_block=payload)
        detached = nested_root()
        result = self.compare(pin=[pin_record(attached)], candidate=[candidate_record(detached)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.body.members[0].body.value.args[0].block")

        wrong_owner = nested_root(outer_block=payload)
        result = self.compare(pin=[pin_record(attached)], candidate=[candidate_record(wrong_owner)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.body.members[0].body.value.args[0].block")

    def test_call_and_block_schemas_reject_unknown_metadata_and_malformed_values(self):
        valid = root(call("implicit", "visit", block=call_block(["item"], var("item"))), kind="call")
        malformed = []

        wrong_block_tag = copy.deepcopy(valid)
        wrong_block_tag["value"]["block"]["tag"] = "call_block"
        malformed.append(wrong_block_tag)

        extra_block_field = copy.deepcopy(valid)
        extra_block_field["value"]["block"]["delimiter"] = "do"
        malformed.append(extra_block_field)

        missing_block_field = copy.deepcopy(valid)
        del missing_block_field["value"]["block"]["parameters"]
        malformed.append(missing_block_field)

        wrong_parameter_container = copy.deepcopy(valid)
        wrong_parameter_container["value"]["block"]["parameters"] = "item"
        malformed.append(wrong_parameter_container)

        non_string_parameter = copy.deepcopy(valid)
        non_string_parameter["value"]["block"]["parameters"] = [1]
        malformed.append(non_string_parameter)

        empty_parameter_name = copy.deepcopy(valid)
        empty_parameter_name["value"]["block"]["parameters"] = [""]
        malformed.append(empty_parameter_name)

        malformed_parameter_names = ("_", "bad!", "bad?", "class", "Alpha", "9item", "item-name")
        for name in malformed_parameter_names:
            malformed_name = copy.deepcopy(valid)
            malformed_name["value"]["block"]["parameters"] = [name]
            malformed.append(malformed_name)

        duplicate_parameters = copy.deepcopy(valid)
        duplicate_parameters["value"]["block"]["parameters"] = ["item", "item"]
        malformed.append(duplicate_parameters)

        for name in ("type", "for"):
            keyword_block_parameter = copy.deepcopy(valid)
            keyword_block_parameter["value"]["block"]["parameters"] = [name]
            malformed.append(keyword_block_parameter)

        malformed_body = copy.deepcopy(valid)
        malformed_body["value"]["block"]["body"] = None
        malformed.append(malformed_body)

        extra_call_field = copy.deepcopy(valid)
        extra_call_field["value"]["call_metadata"] = "unsupported"
        malformed.append(extra_call_field)

        missing_call_block = copy.deepcopy(valid)
        del missing_call_block["value"]["block"]
        malformed.append(missing_call_block)

        unknown_form = root(call("implicit_block_args", "visit", block=call_block()), kind="call")
        malformed.append(unknown_form)

        empty_command = root(call("implicit_arguments", "visit"), kind="call")
        malformed.append(empty_command)

        index_command = root(call("implicit_arguments", "[]", args=[var("arg")]), kind="call")
        malformed.append(index_command)

        receiver_command = root(call(
            "implicit_arguments", "visit", receiver=var("object"), args=[var("arg")],
        ), kind="call")
        malformed.append(receiver_command)

        named_argument_command = root(call(
            "implicit_arguments", "visit", args=[{"tag": "named_argument", "name": "option", "value": var("arg")}],
        ), kind="call")
        malformed.append(named_argument_command)

        malformed_command_block = root(call(
            "implicit_arguments", "visit", args=[var("arg")], block={"tag": "invalid_block"},
        ), kind="call")
        malformed.append(malformed_command_block)

        block_on_index_read = root(call(
            "index_read", "[]", receiver=var("items"), args=[number("1")], block=call_block(),
        ), kind="call")
        malformed.append(block_on_index_read)

        for value in malformed:
            with self.subTest(value=value):
                self.assert_contract_error(lambda v=value: self.compare(pin=[pin_record(v)]))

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

    def test_multi_assignment_projection_keeps_ordered_targets_and_values(self):
        expected = root(
            multi_assignment([var("a"), var("b")], [call("implicit", "a"), var("b")]),
            kind="multi_assign",
        )
        self.assertEqual(
            self.compare(pin=[pin_record(expected)], candidate=[candidate_record(expected)])[
                "results"
            ][0]["outcome"],
            "match",
        )

        changed_targets = root(
            multi_assignment([var("b"), var("a")], [call("implicit", "a"), var("b")]),
            kind="multi_assign",
        )
        result = self.compare(pin=[pin_record(expected)], candidate=[candidate_record(changed_targets)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.targets[0].name")

        changed_values = root(
            multi_assignment([var("a"), var("b")], [var("b"), call("implicit", "a")]),
            kind="multi_assign",
        )
        result = self.compare(pin=[pin_record(expected)], candidate=[candidate_record(changed_values)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.values[0].args")

    def test_multi_assignment_projection_preserves_mixed_local_instance_targets_and_order(self):
        expected = root(
            multi_assignment(
                [var("a"), instance_var("@b")],
                [call("implicit", "a"), var("b")],
            ),
            kind="multi_assign",
        )
        self.assertEqual(
            self.compare(pin=[pin_record(expected)], candidate=[candidate_record(expected)])[
                "results"
            ][0]["outcome"],
            "match",
        )

        reversed_targets = root(
            multi_assignment(
                [instance_var("@b"), var("a")],
                [call("implicit", "a"), var("b")],
            ),
            kind="multi_assign",
        )
        result = self.compare(pin=[pin_record(expected)], candidate=[candidate_record(reversed_targets)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.targets[0].name")

    def test_multi_assignment_projection_accepts_all_instance_targets_in_order(self):
        expected = root(
            multi_assignment(
                [instance_var("@first"), instance_var("@second")],
                [number("1"), number("2")],
            ),
            kind="multi_assign",
        )
        self.assertEqual(
            self.compare(pin=[pin_record(expected)], candidate=[candidate_record(expected)])[
                "results"
            ][0]["outcome"],
            "match",
        )

        reversed_targets = root(
            multi_assignment(
                [instance_var("@second"), instance_var("@first")],
                [number("1"), number("2")],
            ),
            kind="multi_assign",
        )
        result = self.compare(pin=[pin_record(expected)], candidate=[candidate_record(reversed_targets)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.targets[0].name")

    def test_multi_assignment_projection_rejects_unsupported_targets_and_invalid_arity(self):
        invalid = (
            (multi_assignment([var("a")], [number("1")]), "at least two"),
            (multi_assignment([var("a"), call("implicit", "b")], [number("1")]), "Var or InstanceVar target"),
            (multi_assignment([var("a"), {"tag": "class_var", "name": "@@b"}], [number("1")]), "reserved tag 'class_var'"),
            (multi_assignment([var("a"), call("receiver", "field", receiver=var("object"))], [number("1")]), "Var or InstanceVar target"),
            (multi_assignment([var("a"), call("index_read", "[]", receiver=var("items"), args=[number("0")])], [number("1")]), "Var or InstanceVar target"),
            (multi_assignment([var("a"), array_literal([number("1")])], [number("1")]), "Var or InstanceVar target"),
            (multi_assignment([var("a"), instance_var("@1invalid")], [number("1")]), "instance-variable"),
            (multi_assignment([var("a"), var("b")], []), "one or the target count"),
            (multi_assignment([var("a"), var("b")], [number("1"), number("2"), number("3")]), "one or the target count"),
        )
        for node, message in invalid:
            with self.subTest(node=node):
                with self.assertRaisesRegex(diff.ContractError, message):
                    diff.validate_normalized(root(node, kind="multi_assign"), position="outer_root")

    def test_op_assignment_projection_preserves_stem_targets_rhs_and_outer_control(self):
        targets = (
            var("counter"),
            instance_var("@counter"),
            {"tag": "class_var", "name": "@@counter"},
            call("index_read", "[]", receiver=var("items"), args=[]),
            call(
                "index_read",
                "[]",
                receiver=call("parenthesized_direct", "make", args=[]),
                args=[var("cursor"), call("parenthesized_direct", "width", args=[])],
            ),
        )
        for op, target in zip(("+", "-", "*", "+", "-"), targets):
            with self.subTest(op=op, target=target):
                value = root(op_assignment(target, op, array_literal([], type_path("Int32"))), kind="op_assign")
                self.assertEqual(
                    self.compare(pin=[pin_record(value)], candidate=[candidate_record(value)])[
                        "results"
                    ][0]["outcome"],
                    "match",
                )

        expected = root(
            if_node(then=op_assignment(instance_var("@counter"), "+", call("parenthesized_direct", "rhs", args=[]))),
            kind="if",
        )
        self.assertEqual(
            self.compare(pin=[pin_record(expected)], candidate=[candidate_record(expected)])[
                "results"
            ][0]["outcome"],
            "match",
        )

    def test_op_assignment_comparison_detects_operator_target_and_index_argument_order(self):
        expected = root(
            op_assignment(
                call("index_read", "[]", receiver=var("items"), args=[var("cursor"), var("width")]),
                "+",
                call("parenthesized_direct", "rhs", args=[]),
            ),
            kind="op_assign",
        )
        reversed_args = copy.deepcopy(expected)
        reversed_args["value"]["target"]["args"].reverse()
        result = self.compare(pin=[pin_record(expected)], candidate=[candidate_record(reversed_args)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.target.args[0].name")

        changed_operator = copy.deepcopy(expected)
        changed_operator["value"]["op"] = "-"
        result = self.compare(pin=[pin_record(expected)], candidate=[candidate_record(changed_operator)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.op")

        changed_target = copy.deepcopy(expected)
        changed_target["value"]["target"]["receiver"] = var("other_items")
        result = self.compare(pin=[pin_record(expected)], candidate=[candidate_record(changed_target)])
        self.assertEqual(result["results"][0]["outcome"], "ast_shape_mismatch")
        self.assertEqual(result["results"][0]["difference"]["path"], "$.value.target.receiver.name")

    def test_op_assignment_validator_is_closed_over_stems_target_roles_and_fields(self):
        invalid = (
            (op_assignment(var("counter"), "||", number("1")), "operator"),
            (op_assignment(var("counter"), "&&", number("1")), "operator"),
            (op_assignment(var("counter"), "+=", number("1")), "operator"),
            (op_assignment(call("index_read_safe", "[]?", receiver=var("items"), args=[var("index")]), "+", number("1")), "ordinary index_read"),
            (op_assignment(call("receiver", "field", receiver=var("items")), "+", number("1")), "target"),
            (op_assignment(call("parenthesized_direct", "build", args=[]), "+", number("1")), "target"),
            (op_assignment({"tag": "group", "value": instance_var("@counter")}, "+", number("1")), "target"),
        )
        for node, message in invalid:
            with self.subTest(node=node):
                self.assert_contract_error(
                    lambda value=node: diff.validate_normalized(
                        root(value, kind="op_assign"), position="outer_root"
                    ),
                    message,
                )

        bad_class_variable = op_assignment({"tag": "class_var", "name": "@@1counter"}, "+", number("1"))
        self.assert_contract_error(
            lambda: diff.validate_normalized(root(bad_class_variable, kind="op_assign"), position="outer_root"),
            "simple class-variable",
        )

        malformed = root(op_assignment(var("counter"), "+", number("1")), kind="op_assign")
        for mutate in (
            lambda node: node["value"].update(extra=True),
            lambda node: node["value"].pop("op"),
            lambda node: node["value"].update(op=None),
        ):
            with self.subTest(mutate=mutate):
                value = copy.deepcopy(malformed)
                mutate(value)
                self.assert_contract_error(
                    lambda value=value: diff.validate_normalized(value, position="outer_root")
                )

        self.assert_contract_error(
            lambda: diff.validate_normalized({"tag": "class_var", "name": "@@counter"})
        )

    def test_method_visibility_is_retained_only_for_measured_private_wrappers(self):
        private_method = method_definition("m", var("body"))
        private_method["visibility"] = "private"
        expected = root(private_method, kind="method_def")
        self.assertEqual(
            self.compare(pin=[pin_record(expected)], candidate=[candidate_record(expected)])[
                "results"
            ][0]["outcome"],
            "match",
        )
        public_method = method_definition("m", var("body"))
        self.assertEqual(
            self.compare(pin=[pin_record(root(private_method, kind="method_def"))], candidate=[candidate_record(root(public_method, kind="method_def"))])[
                "results"
            ][0]["outcome"],
            "ast_shape_mismatch",
        )
        protected_method = method_definition("m", var("body"))
        protected_method["visibility"] = "protected"
        self.assertEqual(
            self.compare(pin=[pin_record(root(private_method, kind="method_def"))], candidate=[candidate_record(root(protected_method, kind="method_def"))])[
                "results"
            ][0]["outcome"],
            "ast_shape_mismatch",
        )
        invalid = method_definition("m", var("body"))
        invalid["visibility"] = "public"
        with self.assertRaisesRegex(diff.ContractError, "visibility is outside"):
            diff.validate_normalized(root(invalid, kind="method_def"), position="outer_root")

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
        self.assert_contract_error(lambda: self.compare(pin=[pin_record(malformed)]), "must retain a parameter node")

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
        self.assertEqual(manifest["projection_schema"], "common-control-ast-normalized/v13")
        self.assertEqual(len(manifest["fixtures"]), 385)
        row = next(item for item in manifest["fixtures"] if item["id"] == "method-rescue-20-nominal-sibling-nested-outer-rescue")
        source = (packet / row["path"]).read_bytes()
        self.assertEqual(source, b"class NominalSiblingNestedOuterRescue\n  def recover\n    begin\n      work\n    rescue InnerError\n      inside\n    end\n    after\n  rescue OuterError\n    outside\n  end\nend\n")
        self.assertEqual(row["expected_pin_parser_status"], "ast")
        self.assertEqual(row["comparison_role"], "admitted_match_candidate")
        self.assertEqual(row["bytes"], len(source))
        self.assertEqual(row["sha256"], hashlib.sha256(source).hexdigest())

    def test_call_block_separator_fixtures_are_an_append_only_roster_extension(self):
        packet = Path(__file__).resolve().parent
        manifest = json.loads((packet / "fixture-manifest.json").read_text(encoding="utf-8"))
        rows = manifest["fixtures"]
        self.assertEqual(len(rows), 385)
        self.assertEqual(
            hashlib.sha256(json.dumps(rows[:118], separators=(",", ":"), ensure_ascii=False).encode("utf-8")).hexdigest(),
            "e013ebae4594ac9560f8ca5afc26901297c28b03fe2f575619614969472a41ed",
        )
        expected = (
            ("call-block-separator-pin4-brace_semicolon_body_separator", 67, "a47b850114d88a97e870bd702824dbd365f1010170d813aac8a17fcf0526aad9"),
            ("call-block-separator-pin4-brace_comment_newline_body_separator", 106, "478f52a2f96d279b0356265dd8c9bbbc5429825c428761de0ba5887bb718a8ba"),
            ("call-block-separator-pin4-brace_header_two_comments_after_comma", 130, "2837505090e59b209237571f20a0512894aa244d7f08df08334a07ff78542592"),
            ("call-block-separator-pin4-do_header_two_comments_after_comma", 133, "0e916ca13bc77e55820d3abbd94fe2ab4fa7f0f98c91e3129bcbce8393b34678"),
        )
        actual = rows[118:122]
        self.assertEqual([row["id"] for row in actual], [item[0] for item in expected])
        for row, (fixture_id, size, digest) in zip(actual, expected):
            with self.subTest(fixture=fixture_id):
                source = (packet / row["path"]).read_bytes()
                self.assertEqual(row["bytes"], size)
                self.assertEqual(row["sha256"], digest)
                self.assertEqual(row["expected_pin_parser_status"], "ast")
                self.assertEqual(row["comparison_role"], "admitted_match_candidate")
                self.assertEqual(len(source), size)
                self.assertEqual(hashlib.sha256(source).hexdigest(), digest)

    def test_prefix_loop_fixtures_are_an_append_only_measured_extension(self):
        packet = Path(__file__).resolve().parent
        manifest = json.loads((packet / "fixture-manifest.json").read_text(encoding="utf-8"))
        rows = manifest["fixtures"]
        self.assertEqual(len(rows), 385)
        prefix = rows[:122]
        self.assertEqual(
            hashlib.sha256(json.dumps(prefix, separators=(",", ":"), ensure_ascii=False).encode("utf-8")).hexdigest(),
            "9771da8ac21258956181a832334401b55fc4ae454677de198b20b148c50e4f5c",
        )
        added = rows[122:149]
        expected_ids = [
            "prefix-loop-01-nominal_while", "prefix-loop-02-nominal_until",
            "prefix-loop-03-mixed_nested_transfers", "prefix-loop-04-return_under_until_if",
            "prefix-loop-05-empty_until", "prefix-loop-06-semicolon_until",
            "prefix-loop-07-until_inside_call_block", "prefix-loop-08-missing_end",
            "prefix-loop-09-until_do_separator", "prefix-loop-10-empty_polarity_pair",
            "prefix-loop-11-both_polarities_in_call_block", "prefix-loop-12-outer_while_inner_until_block",
            "prefix-loop-13-outer_until_inner_while_block", "prefix-loop-14-while_variable_do",
            "prefix-loop-15-until_variable_do", "prefix-loop-16-while_call_do",
            "prefix-loop-17-until_call_do", "prefix-loop-18-outer_loop_block_no_inner",
            "prefix-loop-19-outer_loop_proc_no_inner", "prefix-loop-20-top_level_until",
            "prefix-loop-21-function_body_until", "prefix-loop-22-condition_assignment_both_polarities",
            "prefix-loop-23-parser_slice_empty_while", "prefix-loop-24-direct_self_callback_while",
            "prefix-loop-25-class_variable_empty_method_while", "prefix-loop-26-method_while_if_callback",
            "prefix-loop-27-case_callback_while_break",
        ]
        self.assertEqual([row["id"] for row in added], expected_ids)
        admitted = {expected_ids[index - 1] for index in (*range(1, 8), *range(10, 14), 18, 20, 21, 22, 23, 25, 26)}
        syntax_errors = {expected_ids[index - 1] for index in (8, 9, 14, 15, 16, 17)}
        gaps = {expected_ids[index - 1] for index in (19, 24, 27)}
        for row in added:
            fixture_id = row["id"]
            if fixture_id in admitted:
                expected = ("ast", "admitted_match_candidate")
            elif fixture_id in syntax_errors:
                expected = ("syntax_error", "common_control")
            else:
                expected = ("ast", "coverage_gap")
                self.assertIn(fixture_id, gaps)
            with self.subTest(fixture=fixture_id):
                source = (packet / row["path"]).read_bytes()
                self.assertEqual((row["expected_pin_parser_status"], row["comparison_role"]), expected)
                self.assertEqual(row["bytes"], len(source))
                self.assertEqual(row["sha256"], hashlib.sha256(source).hexdigest())

    def test_common_definition_fixtures_are_an_append_only_pin_observed_extension(self):
        packet = Path(__file__).resolve().parent
        manifest = json.loads((packet / "fixture-manifest.json").read_text(encoding="utf-8"))
        rows = manifest["fixtures"]
        self.assertEqual(len(rows), 385)
        self.assertEqual(
            hashlib.sha256(json.dumps(rows[:149], separators=(",", ":"), ensure_ascii=False).encode("utf-8")).hexdigest(),
            "84b71f35a6d8688837e44b602c9cfedf70b8bc8c08a48e32147655fb7d484df1",
        )
        expected = (
            ("common-definition-pin-01-typed-root-add", "ast", "admitted_match_candidate", 61, "7d97cd8229fb82e6edb78c37afb78018d8c0499434c271d800066c2cee51c344"),
            ("common-definition-pin-02-untyped-root-add", "ast", "admitted_match_candidate", 37, "06ea55f4741356a2ec49a72ff9b234bb97558d9871d48d45634aa8fb501d1914"),
            ("common-definition-pin-03-typed-nominal-add", "ast", "admitted_match_candidate", 93, "bd374c8d683f5ddac8dde462b85bc84629cdccf487f072bbe5920d8a9842eced"),
            ("common-definition-pin-04-untyped-nominal-add", "ast", "admitted_match_candidate", 69, "0fd25bce871b5bf394c84e70c5d35007f90eb981fbbc8fcbd29d6509a8281b20"),
            ("common-definition-pin-05-parameterless-root-answer", "ast", "admitted_match_candidate", 28, "ee6a00f8a348bc1696e50f2408cbc6234efc0f24fea843ed029037fda8c10a0d"),
            ("common-definition-pin-06-typed-default-root", "ast", "coverage_gap", 60, "0d7c070d909ad70e8d7c066c318c5eb8493b696479963ff0de230db9e6a8dc65"),
            ("common-definition-pin-07-typed-default-nominal", "ast", "coverage_gap", 92, "dd5f0b486d2a9529a3c475c7ba58dc2e198ee53ffde1251d8f9a7f7f15c3a346"),
            ("common-definition-pin-08-unparenthesized-untyped-root", "syntax_error", "common_control", 35, "1e006e1518514c80bb89c3b96d0baa49b52421d4f235d6e1e8c1403157ff15d8"),
            ("common-definition-pin-09-nominal-self-answer", "ast", "coverage_gap", 69, "cce4f0a62df307d5d48b70c1ac9b64d67f6f98641114e54cf7532073e266940e"),
            ("common-definition-pin-10-root-self-answer", "ast", "coverage_gap", 46, "05e9b840cecfac88aac73781778a755388c86a5cf3751a9a33e198c5b5825bc1"),
            ("common-definition-pin-11-nested-named-definition", "syntax_error", "common_control", 53, "094831daf9b20c015fa559b6b64aa1e036780dde4060eb3e79b75bd57afbf093"),
            ("common-definition-pin-12-missing-end", "syntax_error", "common_control", 34, "fa8fb54c4b618fa3c4514512fcdbe4e269cafc3d64b250c460883662b84f0563"),
            ("common-definition-pin-13-malformed-header-delimiter", "syntax_error", "common_control", 50, "d46098ed38a6f1eef49f61050753d79098f3a6279f801ffb45a27f0f32f05f06"),
            ("common-definition-control-01-untyped-root-empty-parens", "ast", "admitted_match_candidate", 32, "7f9096b2daaf203f27c37f6ed136d3480393efe8fed9f0c1ba2d866712a345ef"),
            ("common-definition-control-02-untyped-root-one-required-param", "ast", "admitted_match_candidate", 41, "4a0783719dff77c0213d71ed3c99364d1be590263ed7bd63dbac1091f90af88c"),
            ("common-definition-control-03-untyped-root-three-required-params", "ast", "admitted_match_candidate", 79, "ee2d3c7b74b1eee07808945a7f8146b8eb838785ea0152692d6eb708d1a01c07"),
            ("common-definition-control-04-typed-root-empty-parens", "ast", "admitted_match_candidate", 40, "ee5ab46363741001ece76d0ffe1542a1e021c03895d191cc026d351792b6370f"),
        )
        added = rows[149:166]
        self.assertEqual([row["id"] for row in added], [item[0] for item in expected])
        for row, (fixture_id, pin_status, role, size, digest) in zip(added, expected):
            with self.subTest(fixture=fixture_id):
                source = (packet / row["path"]).read_bytes()
                self.assertEqual(row["expected_pin_parser_status"], pin_status)
                self.assertEqual(row["comparison_role"], role)
                self.assertEqual(row["bytes"], size)
                self.assertEqual(row["sha256"], digest)
                self.assertEqual(len(source), size)
                self.assertEqual(hashlib.sha256(source).hexdigest(), digest)

    def test_definition_parameter_role_admits_only_measured_keyword_headers(self):
        keyword_names = {
            "annotation", "as", "as?", "do", "else", "elsif", "ensure", "for", "is_a?", "nil?",
            "of", "rescue", "responds_to?", "super", "then", "type", "uninitialized", "union", "verbatim", "when",
        }
        self.assertEqual(len(keyword_names), 20)
        for name in keyword_names:
            with self.subTest(name=name):
                diff.validate_normalized({"tag": "parameter", "name": name, "type": None})
        diff.validate_normalized({"tag": "parameter", "name": "ordinary_name", "type": type_path("Int32")})
        for name in ("_", "class", "false", "nil", "ordinary?", "ordinary!"):
            with self.subTest(rejected_name=name):
                self.assert_contract_error(
                    lambda name=name: diff.validate_normalized({"tag": "parameter", "name": name, "type": None}),
                    "simple parameter subset",
                )
        for name in keyword_names:
            with self.subTest(block_name=name):
                self.assertFalse(diff._simple_block_parameter_name(name))

    def test_contextual_keyword_fixtures_extend_the_frozen_166_row_prefix(self):
        packet = Path(__file__).resolve().parent
        manifest = json.loads((packet / "fixture-manifest.json").read_text(encoding="utf-8"))
        rows = manifest["fixtures"]
        self.assertEqual(len(rows), 385)
        self.assertEqual(
            hashlib.sha256(json.dumps(rows[:166], separators=(",", ":"), ensure_ascii=False).encode("utf-8")).hexdigest(),
            "4e20afa6937a1dd5d461186f64fd29f7e886bac59a446792882d4a6f201cb321",
        )
        expected = (
            ("contextual-keyword-def-names-root", 1057, "f9bb80b91e3011b1280142ec47e0342ce994a8c14b5f27eb2a1e0e3c919f2ba8"),
            ("contextual-keyword-def-names-nominal", 1442, "e6e4a950b4522a8b0cebea1a1b219162e7c23245e467d336c884e30a17c27fd6"),
            ("contextual-keyword-param-headers-root", 647, "fa57f3e91256f07c4861e9a88df7be2bf6a3deb9a4ac1e83520bdd2dd5b0724d"),
            ("contextual-keyword-param-headers-nominal", 814, "2ba20727c052347e0a30b8fd3cf314d663c24ffb975db01e35f94f36e5ec8f31"),
            ("contextual-keyword-typed-param-root", 58, "ff8454fd98ca434a2429fa2507c7681b4651885fec44163ef37b44950db71fca"),
            ("contextual-keyword-typed-param-nominal", 109, "da889650d371e870c94b4d7ba4f483e0b9741ce626247fe12640f458f85e08fd"),
            ("contextual-keyword-atoms-root", 170, "1363a59134f91520cdd508295733f244ac92799cbd7fbd1623edd059e2dd7ddb"),
            ("contextual-keyword-bound-unbound", 317, "60781fc889f77bf0aa0b684912ddb6b298eefa3ca099a2f21412afa9c436a5ef"),
        )
        added = rows[166:174]
        self.assertEqual([row["id"] for row in added], [item[0] for item in expected])
        for row, (fixture_id, size, digest) in zip(added, expected):
            with self.subTest(fixture=fixture_id):
                source = (packet / row["path"]).read_bytes()
                self.assertEqual(row["expected_pin_parser_status"], "ast")
                self.assertEqual(row["comparison_role"], "admitted_match_candidate")
                self.assertEqual(row["bytes"], size)
                self.assertEqual(row["sha256"], digest)
                self.assertEqual(len(source), size)
                self.assertEqual(hashlib.sha256(source).hexdigest(), digest)
        self.assertIn("def self\n", (packet / added[0]["path"]).read_text(encoding="utf-8"))
        local_fixture = (packet / added[-1]["path"]).read_text(encoding="utf-8")
        self.assertIn("def unbound_type\n  type\nend\n", local_fixture)
        self.assertIn("def bound_type\n  type = 1\n  type\nend\n", local_fixture)

    def test_multi_assignment_fixtures_extend_the_frozen_174_row_prefix(self):
        packet = Path(__file__).resolve().parent
        manifest = json.loads((packet / "fixture-manifest.json").read_text(encoding="utf-8"))
        rows = manifest["fixtures"]
        self.assertEqual(len(rows), 385)
        self.assertEqual(
            hashlib.sha256(json.dumps(rows[:174], separators=(",", ":"), ensure_ascii=False).encode("utf-8")).hexdigest(),
            "964620a2769f3bf8adb7ee1e4b9868977c281da6720ec8fde10d620203af844d",
        )
        expected_ids = [
            "multi-assign-01-root-fresh", "multi-assign-02-root-duplicate-rhs-a",
            "multi-assign-03-root-self-read-rhs-b", "multi-assign-04-root-duplicate-targets",
            "multi-assign-05-root-single-rhs", "multi-assign-06-root-later-reads",
            "multi-assign-07-root-parenthesized-call-commas", "multi-assign-08-root-command-call-commas",
            "multi-assign-09-root-nested-scalar-rhs", "multi-assign-10-root-nested-target-a-rhs",
            "multi-assign-11-root-nested-target-b-rhs", "multi-assign-12-root-multiline-targets",
            "multi-assign-13-root-multiline-values", "multi-assign-14-root-semicolon-followup",
            "multi-assign-15-root-too-many-values", "multi-assign-16-method-nominal-fresh",
            "multi-assign-17-method-nominal-single-rhs", "multi-assign-18-method-private-nominal-fresh",
            "multi-assign-19-method-private-nominal-single-rhs", "multi-assign-20-root-def-fresh",
            "multi-assign-21-root-private-def-fresh", "multi-assign-22-root-three-fresh",
            "multi-assign-23-root-three-self-read-c", "multi-assign-24-root-three-duplicate-targets",
            "multi-assign-25-root-three-single-rhs", "multi-assign-26-root-three-bound-prefix",
            "multi-assign-27-root-private-typed-method", "multi-assign-28-root-protected-typed-method",
        ]
        added = rows[174:202]
        self.assertEqual([row["id"] for row in added], expected_ids)
        for row in added:
            with self.subTest(fixture=row["id"]):
                source = (packet / row["path"]).read_bytes()
                self.assertEqual(row["source_repo_path"], "tools/oracle/whole_ast_differential/" + row["path"])
                self.assertEqual(row["bytes"], len(source))
                self.assertEqual(row["sha256"], hashlib.sha256(source).hexdigest())
        expected_typed_visibility = (
            ("multi-assign-27-root-private-typed-method", "private"),
            ("multi-assign-28-root-protected-typed-method", "protected"),
        )
        for row, (fixture_id, visibility) in zip(added[-2:], expected_typed_visibility):
            with self.subTest(fixture=fixture_id):
                source = (packet / row["path"]).read_bytes()
                self.assertEqual(row["id"], fixture_id)
                self.assertEqual(row["expected_pin_parser_status"], "ast")
                self.assertEqual(row["comparison_role"], "admitted_match_candidate")
                self.assertEqual(
                    source,
                    f"{visibility} def build(value : Int32) : Int32\n  left, right = 1, value\n  right\nend\n".encode("utf-8"),
                )

    def test_array_value_fixtures_extend_the_frozen_202_row_prefix(self):
        packet = Path(__file__).resolve().parent
        manifest = json.loads((packet / "fixture-manifest.json").read_text(encoding="utf-8"))
        rows = manifest["fixtures"]
        self.assertEqual(len(rows), 385)
        self.assertEqual(
            hashlib.sha256(json.dumps(rows[:202], separators=(",", ":"), ensure_ascii=False).encode("utf-8")).hexdigest(),
            "615999589db64f87d61b88aa57acd80385b38e1ef10e6ceae4501d5d708ebf56",
        )
        expected = (
            ("array-value-01-empty-typed-root", "ast", "admitted_match_candidate", 12, "495ce2fa9657808e19866f6e81bd794970d2c28d6cefd237a953d208ea086ca7"),
            ("array-value-02-nonempty-untyped-root", "ast", "admitted_match_candidate", 7, "1fb3ffcf3df89e31f56932d4a64a23eede8a2f6707898bf14d1fc42a78286868"),
            ("array-value-03-and-left-array", "ast", "admitted_match_candidate", 21, "a5c475ec4affb89387729718878bd107fd7f9107406895953c617a7f6ce006dd"),
            ("array-value-04-and-right-array", "ast", "admitted_match_candidate", 21, "2c1a011b516450d9efdfdf537ed2e727b0b6e6b2c6d91632132753c4aba5bbdc"),
            ("array-value-05-or-left-array", "ast", "admitted_match_candidate", 21, "77941e4188d74392804016271eae36ae9cc7e72907b663f9a31a421c5f833f7c"),
            ("array-value-06-or-right-array", "ast", "admitted_match_candidate", 21, "d1c8d88754b382efc2b56713348ea030024d56bc073938625524ffc6b2d82e55"),
            ("array-value-07-grouped-size-receiver", "ast", "admitted_match_candidate", 19, "e5a309d13b1c77d473ec27afbf867ecd42bc4b244a157357e7adb7cbb1f39fbd"),
            ("array-value-08-grouped-index-receiver", "ast", "admitted_match_candidate", 17, "e3c93c1dff85e7c2dbf6c657c20546442adc52e3c1b6f2dbb9783910220230f1"),
            ("array-value-09-index-argument", "ast", "admitted_match_candidate", 20, "a2f7b535bb2aae51a085533af9190932487bc4a9b36d7f2ad77ce25655cf4171"),
            ("array-value-10-call-do-body", "ast", "admitted_match_candidate", 33, "be5f8192b39a9f1d3f92b7a952adeafb7e59edafb362e72a5ddb8ae976d94ee7"),
            ("array-value-11-ternary-arms", "ast", "admitted_match_candidate", 34, "7902f4b2f2082c2a6f34a563c52c7c14173a17721988dbe675ba760a1d8f5d77"),
            ("array-value-12-grouped-range-endpoints", "ast", "admitted_match_candidate", 30, "ea1979d26603a3d439dbfcd73acc1f2af8415670108ea3c99d37077de09dc229"),
            ("array-value-13-arithmetic-left-control", "ast", "common_control", 16, "12ff51786137860afaac29eada95c5bf03f05a4a72f3e23d60bd9f2a4607becd"),
            ("array-value-14-arithmetic-right-control", "ast", "common_control", 18, "5d095939af98e3469ca546fe8c37dc2ddaa57018a1d9d116e6978aa82480c2b3"),
            ("array-value-15-not-control", "ast", "common_control", 15, "2ade92b242c8fde382aa4709dcc0f6f9b4a24b13fa6f153fa3802502b16a2aea"),
            ("array-value-16-static-array-type-gap", "ast", "coverage_gap", 15, "48bfb043a5247339225eb7cd47527e0dda92cb29f158826ad52308180bc9f510"),
            ("array-value-17-bare-empty-control", "syntax_error", "common_control", 3, "37517e5f3dc66819f61f5a7bb8ace1921282415f10551d2defa5c3eb0985b570"),
            ("array-value-18-nonempty-typed-parser-gap", "ast", "coverage_gap", 16, "d17f179f9964cac4e667012cf6a09a735c8ffadf0c5f9e8a80ebdceb01bd1622"),
            ("array-value-19-bare-size-postfix-control", "syntax_error", "common_control", 17, "7ec5aa3e5b7d794a7257e0f2d8b30e2f9222d0237faf6b59cbcf89c41ecd49b1"),
        )
        added = rows[202:221]
        self.assertEqual([row["id"] for row in added], [item[0] for item in expected])
        for row, (fixture_id, pin_status, role, size, digest) in zip(added, expected):
            with self.subTest(fixture=fixture_id):
                source = (packet / row["path"]).read_bytes()
                self.assertEqual(row["source_repo_path"], "tools/oracle/whole_ast_differential/" + row["path"])
                self.assertEqual(row["expected_pin_parser_status"], pin_status)
                self.assertEqual(row["comparison_role"], role)
                self.assertEqual(row["bytes"], size)
                self.assertEqual(row["sha256"], digest)
                self.assertEqual(len(source), size)
                self.assertEqual(hashlib.sha256(source).hexdigest(), digest)

    def test_call_block_entry_fixtures_append_to_the_frozen_221_row_prefix(self):
        packet = Path(__file__).resolve().parent
        manifest = json.loads((packet / "fixture-manifest.json").read_text(encoding="utf-8"))
        rows = manifest["fixtures"]
        self.assertEqual(len(rows), 385)
        self.assertEqual(
            hashlib.sha256(json.dumps(rows[:221], separators=(",", ":"), ensure_ascii=False).encode("utf-8")).hexdigest(),
            "eea6aed496bab8dd301f51194a2155072eb4b71d96b57db5d7221fb291239414",
        )
        expected = (
            ("call-block-entry-01-root-if-each-do", "fixtures/call-block-entry-01-root-if-each-do.cr", 51, "44d4cacd9801a2675f8bd4e85d105a35e8ee66aed03c221c95f97726acb0aedb"),
            ("call-block-entry-02-root-assigned-each-do", "fixtures/call-block-entry-02-root-assigned-each-do.cr", 41, "b92ef29de3ced64f38f970ed29dcdba03bf082b9645511b358494c0528eea6da"),
            ("call-block-entry-03-empty-parens-do", "fixtures/call-block-entry-03-empty-parens-do.cr", 19, "01fa026f235200f483cf3f067fa73757adbd055f1d37edd2ad6b0d22ef5a59cf"),
            ("call-block-entry-04-positional-param-do", "fixtures/call-block-entry-04-positional-param-do.cr", 30, "2e11288e94236989b4e0b89bebe622c71441d1ccc84fd84566e6fc3ac4098b7e"),
        )
        added = rows[221:225]
        self.assertEqual([row["id"] for row in added], [item[0] for item in expected])
        for row, (fixture_id, relative_path, size, digest) in zip(added, expected):
            with self.subTest(fixture=fixture_id):
                source = (packet / relative_path).read_bytes()
                self.assertEqual(row["path"], relative_path)
                self.assertEqual(row["source_repo_path"], "tools/oracle/whole_ast_differential/" + relative_path)
                self.assertEqual(row["expected_pin_parser_status"], "ast")
                self.assertEqual(row["comparison_role"], "admitted_match_candidate")
                self.assertEqual(row["bytes"], size)
                self.assertEqual(row["sha256"], digest)
                self.assertEqual(len(source), size)
                self.assertEqual(hashlib.sha256(source).hexdigest(), digest)

    def test_index_argument_fixtures_append_to_the_frozen_225_row_prefix(self):
        packet = Path(__file__).resolve().parent
        manifest = json.loads((packet / "fixture-manifest.json").read_text(encoding="utf-8"))
        rows = manifest["fixtures"]
        self.assertEqual(len(rows), 385)
        self.assertEqual(manifest["projection_schema"], "common-control-ast-normalized/v13")
        self.assertEqual(diff.RECORD_SCHEMA, "common-control-ast-record/v3")
        self.assertEqual(
            hashlib.sha256(json.dumps(rows[:225], separators=(",", ":"), ensure_ascii=False).encode("utf-8")).hexdigest(),
            "f99ea4c15309e564bf92d394fe2600c185d08ba59072265bc7f1b8733a375288",
        )
        expected = (
            ("index-arguments-01-scalar-control", 13, "1aec5d709ea3b7f858ad1261ff2315278a547a19ed58542ac956650bc1ff1ace", "ast", "admitted_match_candidate"),
            ("index-arguments-02-ordered-two-positional", 20, "95313e7c4189812bba3d8e478300b83763bb6a34bebfe2c590af0f333616c6e2", "ast", "admitted_match_candidate"),
            ("index-arguments-03-nested-comma-ownership", 32, "86318645d494942042ffd7abb0c56407f389627c1dc126bdea1591a40fff86b2", "ast", "admitted_match_candidate"),
            ("index-arguments-04-range-is-one-item", 27, "0e1be9e75958aa3202899ec9374b388108484f737ae98a58cea13152345be98f", "ast", "admitted_match_candidate"),
            ("index-arguments-05-newline-after-comma", 22, "2c08308e78deba3b190e8d6ec7c86079b2f0bbacf67b718d2dd22d331e4e1523", "ast", "admitted_match_candidate"),
            ("index-arguments-06-comment-after-comma", 58, "825478d4941a8fa4907e369ce07a5dfd8136ad8918f9c50b4aabe4ca1c5212e7", "ast", "admitted_match_candidate"),
            ("index-arguments-07-trailing-comma", 21, "0c2d92d81c03bc8b467541de63c439a09db18b33bc8d1657f51d8e8f6ee56201", "ast", "admitted_match_candidate"),
            ("index-arguments-08-double-comma-control", 21, "141ad7b29f2b63a8f7017888ca73e22f968fc8f2599b82cea4f095be53c2412e", "syntax_error", "common_control"),
            ("index-arguments-09-empty-brackets", 7, "7d0c787019d2c9b650480d14359a75f44343fe26342d421504f3be21434a7cc7", "ast", "admitted_match_candidate"),
            ("index-arguments-10-safe-scalar", 14, "ab9f79be9b0e746bfe61e04ce7a7bd4b76c29c99366b962b5fb60ed8aeb74523", "ast", "admitted_match_candidate"),
            ("index-arguments-11-safe-two-positional", 21, "bcc90228b6e95a72727d9081abd06ff618a0186aaa4637decf1b718266e8b7c6", "ast", "admitted_match_candidate"),
            ("index-arguments-12-grouped-receiver", 22, "7b4ebdbf8dd2aa37fa8ea80b50d84fcfd782acfbc16f0761c80074c48558bf0a", "ast", "admitted_match_candidate"),
            ("index-arguments-13-grouped-nested-argument", 34, "3c62f6222e0dbffd1b6691b5e9f26005991ae95ebf6187105e14c5d4015e9ced", "ast", "admitted_match_candidate"),
            ("index-arguments-14-memory-write-nested-index", 33, "a4e5dbccaa8b2054006f16a0ae285508fa991528e5ae5c56eee7bdbb46778cc3", "ast", "coverage_gap"),
            ("index-arguments-15-safe-empty-prediction", 8, "0bd0da8e403063a3749ebf058258481e4ef9cdbf15a8a301a1b6128842c30445", "syntax_error", "common_control"),
            ("index-arguments-16-newline-before-comma-control", 21, "043b72bcf0731c2330fc1906125a57df44611ffb44a530c39736288d31c8e563", "syntax_error", "common_control"),
            ("index-arguments-17-safe-empty-spaced", 9, "72bd7a2c2ec87e1f705ca7d5f285c1d3348bb61f725164ab113807ddff8be680", "ast", "admitted_match_candidate"),
            ("index-arguments-18-safe-empty-newline", 9, "b6610ae83719031143bb67e337cee66e54e97413c5dce507e5024521ed48ad09", "ast", "admitted_match_candidate"),
            ("index-arguments-19-safe-empty-comment", 20, "e9eeb54e18e5be318a0ca94afb17a0f925e6230c8531646c29a30fcb5218a42c", "ast", "admitted_match_candidate"),
            ("index-arguments-20-explicit-dot-index-parens", 10, "0634be9cf88d76542c372480b6324bed8d135f3418c9688f8645a8ea5bc7687c", "ast", "common_control"),
            ("index-arguments-21-explicit-dot-index", 8, "09224d6a00a2e474a97b899a09d51aac7a93a8d065eec17e620833acedf95e8d", "ast", "common_control"),
            ("index-arguments-22-empty-brackets-spaced", 8, "2fd64ac6ac15e39365ec2410a037fc99ebd8bcee392a6f148ac41e8515c17ffb", "ast", "admitted_match_candidate"),
            ("index-arguments-23-multibyte-before-compact-empty", 12, "fb1bb3e57bd8bb3d9ca5912c3285ee21d0b7a90d41bab97cd23f6bb5ae480749", "ast", "admitted_match_candidate"),
        )
        added = rows[225:248]
        self.assertEqual([row["id"] for row in added], [item[0] for item in expected])
        for row, (fixture_id, size, digest, pin_status, role) in zip(added, expected):
            relative_path = f"fixtures/{fixture_id}.cr"
            with self.subTest(fixture=fixture_id):
                source = (packet / relative_path).read_bytes()
                self.assertEqual(row["path"], relative_path)
                self.assertEqual(row["source_repo_path"], "tools/oracle/whole_ast_differential/" + relative_path)
                self.assertEqual(row["expected_pin_parser_status"], pin_status)
                self.assertEqual(row["comparison_role"], role)
                self.assertEqual(row["bytes"], size)
                self.assertEqual(row["sha256"], digest)
                self.assertEqual(len(source), size)
                self.assertEqual(hashlib.sha256(source).hexdigest(), digest)

    def test_op_assignment_fixtures_append_to_the_frozen_248_row_prefix(self):
        packet = Path(__file__).resolve().parent
        manifest = json.loads((packet / "fixture-manifest.json").read_text(encoding="utf-8"))
        rows = manifest["fixtures"]
        self.assertEqual(len(rows), 385)
        self.assertEqual(manifest["projection_schema"], "common-control-ast-normalized/v13")
        self.assertEqual(diff.RECORD_SCHEMA, "common-control-ast-record/v3")
        self.assertEqual(
            hashlib.sha256(json.dumps(rows[:248], separators=(",", ":"), ensure_ascii=False).encode("utf-8")).hexdigest(),
            "689ac5a950ed995e51e0d8d14004576bed379971b25461f37919fa2bd6449f41",
        )
        expected = (
            ("op-assignment-01-ivar-add", 13, "210a2042a8cb0c455c2c27720d352210743acfff6751135ca726004d339ed85c", "ast", "admitted_match_candidate"),
            ("op-assignment-02-ivar-subtract", 13, "4a04f7dace4beea45dc204ede3efa52fa86525dffa070dce0c7540735586bed6", "ast", "admitted_match_candidate"),
            ("op-assignment-03-ivar-multiply", 13, "6ddc1a0b1b80d1e9d70a372384bb98df88c75bc6989199672c448aa5714dc493", "ast", "admitted_match_candidate"),
            ("op-assignment-04-bound-local", 24, "bdede67d95d863a6411010c425facf02299d5f05572f595fca3045c91f9df7da", "ast", "admitted_match_candidate"),
            ("op-assignment-05-indexed-call-target", 23, "5b4366e0c269527f6a7c67bda78d1b760501e943a0aaff330e7ca029a5e6d0b6", "ast", "admitted_match_candidate"),
            ("op-assignment-06-multi-index-target", 20, "a86e26dbc4e8916568010309601ade9b9de49f970e14c7298d0469c49f6ff15d", "ast", "admitted_match_candidate"),
            ("op-assignment-07-zero-index-target", 16, "0aaac3f03c8c0af328ac91a494c94b9c4a0922ea9f6f0d056722c5de8b23b2ab", "ast", "admitted_match_candidate"),
            ("op-assignment-08-nested-call-index-target", 21, "151701a501218fb16cd44c500eb846b4a04c29d9ac55c15be161d44035971721", "ast", "admitted_match_candidate"),
            ("op-assignment-09-postfix-if-association", 27, "ef8378b3c554eedcdd2afb413da2db179a2461fdee614c118f5c5175b854f4a8", "ast", "admitted_match_candidate"),
            ("op-assignment-10-bound-local-typed-rhs-newline", 46, "b4580ed7b8cc8cc59a1adf8bf2863957e5a2d14d5f24fde6cb3f88d871d5fd65", "ast", "admitted_match_candidate"),
            ("op-assignment-11-bound-local-typed-rhs-comment", 73, "42df3e9e46b9fe2b394c5a5ae78a0d0f8ce0dc5dad73aabca2a2fa270ded24dd", "ast", "admitted_match_candidate"),
            ("op-assignment-12-ivar-typed-rhs-newline", 25, "427fe9b90acafe7f4d3a26613c3bd68d031813140db60a641a2d267e3af7264e", "ast", "admitted_match_candidate"),
            ("op-assignment-13-ivar-typed-rhs-comment", 52, "9a89840a448a61f9861f51adb18779841dff7ea5849f6c31d4a0e19b2a760154", "ast", "admitted_match_candidate"),
            ("op-assignment-14-method-cvar-typed-rhs-newline", 65, "c1e679e004f02c92de754fa1bdf51f4335de8da247521cbe2749a9ac73579a6f", "ast", "admitted_match_candidate"),
            ("op-assignment-15-method-cvar-typed-rhs-comment", 92, "e1da7d513ee9cc04b7415c1958f394908ec7bff10759147d48fa59c2d56619bd", "ast", "admitted_match_candidate"),
            ("op-assignment-16-linebreak-after-operator", 15, "fa3e87100aae96eb740c5f594be67ed52f3df6d87f1fbb67224deac4ee72e219", "ast", "admitted_match_candidate"),
            ("op-assignment-17-unbound-local-control", 12, "5dd567aa11f82818f833d14b1b405d9ee641188553a65edcb37b6e9295d962b0", "syntax_error", "common_control"),
            ("op-assignment-18-safe-index-target-control", 18, "c9398728badac0fe7fcbf83dabd08775721ae4e4a18836e1fb330a50311f74cc", "syntax_error", "common_control"),
            ("op-assignment-19-grouped-index-target-control", 25, "5a90d1730c0bc253b3479f715539fc09cd25e3de1da091d99c1d865601b5b532", "syntax_error", "common_control"),
            ("op-assignment-20-grouped-ivar-target-control", 19, "66fb967fb2a562bd94907a8078c0c6e7b8918f65b3772b2a7ce459bce05ace5e", "syntax_error", "common_control"),
            ("op-assignment-21-missing-target-control", 7, "43bbc9998d46b3316c291d139f29b6019375a4ba9d04c1c117f877f4791e0f06", "syntax_error", "common_control"),
            ("op-assignment-22-literal-target-control", 6, "c05c4666a2cc96b8a866cfbaf0388ee70b37e2d5f7e117ca86317640d8aa0316", "syntax_error", "common_control"),
            ("op-assignment-23-call-target-control", 12, "a8f042cf4d6b7ba615df4bb2859f18155139ff0e7160084fe11fd78cf9e50a61", "syntax_error", "common_control"),
            ("op-assignment-24-linebreak-before-operator-control", 14, "689200968c6388c699bfd3b0a49c4f46128949a88670857979f0cc715ff63947", "syntax_error", "common_control"),
            ("op-assignment-25-separated-plus-equals-control", 14, "dffafd6a525de68abb1b14548db80c0dbc604e5f77c07ec3045576815353d708", "syntax_error", "common_control"),
            ("op-assignment-26-index-or-assign-deferred", 18, "fcba037c1230d84af0e070bf84a5a5e37dd9cb1d0654515d3dd4d88c007396cd", "ast", "coverage_gap"),
            ("op-assignment-27-index-and-assign-deferred", 18, "b9e578911743beb1bb92a10858faacbf446137ed04afef8b47580d198d989836", "ast", "coverage_gap"),
        )
        added = rows[248:275]
        self.assertEqual([row["id"] for row in added], [item[0] for item in expected])
        for row, (fixture_id, size, digest, pin_status, role) in zip(added, expected):
            relative_path = f"fixtures/{fixture_id}.cr"
            with self.subTest(fixture=fixture_id):
                source = (packet / relative_path).read_bytes()
                self.assertEqual(row["path"], relative_path)
                self.assertEqual(row["source_repo_path"], "tools/oracle/whole_ast_differential/" + relative_path)
                self.assertEqual(row["expected_pin_parser_status"], pin_status)
                self.assertEqual(row["comparison_role"], role)
                self.assertEqual(row["bytes"], size)
                self.assertEqual(row["sha256"], digest)
                self.assertEqual(len(source), size)
                self.assertEqual(hashlib.sha256(source).hexdigest(), digest)

    def test_grouped_postfix_fixtures_append_to_the_frozen_275_row_prefix(self):
        packet = Path(__file__).resolve().parent
        manifest = json.loads((packet / "fixture-manifest.json").read_text(encoding="utf-8"))
        rows = manifest["fixtures"]
        self.assertEqual(len(rows), 385)
        self.assertEqual(manifest["projection_schema"], "common-control-ast-normalized/v13")
        self.assertEqual(diff.RECORD_SCHEMA, "common-control-ast-record/v3")
        self.assertEqual(
            hashlib.sha256(json.dumps(rows[:275], sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")).hexdigest(),
            "9af7ace766bbb0397e9ebec4779a803fe44f23464dfa88e2b952f1338c08f558",
        )
        expected = (
            ("op-assignment-28-plain-postfix-if", 21, "4d0e5005b6f49ca1c3fb6efbce4e899c971bbba720920011be4c414d2bd7140f", "common_control"),
            ("op-assignment-29-plain-grouped-postfix-rhs", 23, "8babfe368fb51a6554c7e017c483cf833441d6ed3897f333b54cb1cbacd9676f", "admitted_match_candidate"),
            ("op-assignment-30-ivar-grouped-postfix-rhs", 26, "97d1f889657a218882cacf10d5ef32d18e030ec04f54f8017629ca5eb790eb99", "admitted_match_candidate"),
            ("op-assignment-31-plain-grouped-unless-rhs", 27, "fa2a00e8a55ab0a9400f05a6a0383027a6469425ed53ad1c2328d8c51c63752e", "admitted_match_candidate"),
            ("op-assignment-32-grouped-postfix-call-argument", 23, "b7a84b71edda9be5ff6316b7291228edf7e5dcfecb599db282ec3bf222af8753", "admitted_match_candidate"),
            ("op-assignment-33-grouped-postfix-case-subject", 43, "ff50c2e930ccf07b95edc92e431c21500f4eacfd5d020debd40ee3d73a4a5122", "admitted_match_candidate"),
        )
        added = rows[275:281]
        self.assertEqual([row["id"] for row in added], [item[0] for item in expected])
        for row, (fixture_id, size, digest, role) in zip(added, expected):
            relative_path = f"fixtures/{fixture_id}.cr"
            with self.subTest(fixture=fixture_id):
                source = (packet / relative_path).read_bytes()
                self.assertEqual(row["path"], relative_path)
                self.assertEqual(row["source_repo_path"], "tools/oracle/whole_ast_differential/" + relative_path)
                self.assertEqual(row["expected_pin_parser_status"], "ast")
                self.assertEqual(row["comparison_role"], role)
                self.assertEqual(row["bytes"], size)
                self.assertEqual(row["sha256"], digest)
                self.assertEqual(len(source), size)
                self.assertEqual(hashlib.sha256(source).hexdigest(), digest)

    def test_break_next_fixtures_append_to_the_frozen_281_row_prefix(self):
        packet = Path(__file__).resolve().parent
        manifest = json.loads((packet / "fixture-manifest.json").read_text(encoding="utf-8"))
        rows = manifest["fixtures"]
        self.assertEqual(len(rows), 385)
        self.assertEqual(manifest["projection_schema"], "common-control-ast-normalized/v13")
        self.assertEqual(diff.RECORD_SCHEMA, "common-control-ast-record/v3")
        self.assertEqual(
            hashlib.sha256(json.dumps(rows[:281], sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")).hexdigest(),
            "6b422573524adf645941713720a567ff735c51bdf49630dbb8556b955254f010",
        )
        # The expected Pin parser statuses and roles for these appended rows are
        # descriptive until the integrated run records their actual outcomes.
        expected = (
            ("break-next-01-root-empty-break", "ast", "admitted_match_candidate", 5, "14ebe56a5008e7c251101e9e1fdbe281ab0a82bd6fa00a5cef746b9ee0dd31d1"),
            ("break-next-02-root-empty-next", "ast", "admitted_match_candidate", 4, "c6c1c9a9c8543f1e4cd980064cf1625eeb61a90703b2464fff039f21682508b3"),
            ("break-next-03-root-break-value", "ast", "admitted_match_candidate", 7, "70fc548b75532d8a579a89069dbd5d43e67355aeb6ff3fb5816ef04cf02fa40b"),
            ("break-next-04-root-next-value", "ast", "admitted_match_candidate", 6, "0519231f2c069d185fd4396dca9d06429b88b108df7490efdcc41520da617c19"),
            ("break-next-05-method-postfix-break-if", "ast", "admitted_match_candidate", 29, "d3a48108e81686f1c3198a065fd3e7f2ce38f64fe3aba56ef55d7da4bc34321e"),
            ("break-next-06-method-postfix-next-unless", "ast", "admitted_match_candidate", 32, "10e594e221066db7e2ca8ea63bb077a01b6a4d0ba200774ec74138f113b2fdcf"),
            ("break-next-07-root-grouped-break-payload", "ast", "admitted_match_candidate", 19, "863070943d4003b68efe669c3e492fe4e2ff489199556f95abb5b6ce5647247e"),
            ("break-next-08-method-interpolation-break", "ast", "admitted_match_candidate", 22, "7684f2bc5f839056de9b98a5086dfee1a32981b276b4dd4c2221cc99c3be8735"),
            ("break-next-09-root-interpolation-next", "ast", "admitted_match_candidate", 9, "1b08fc7aa138e4b07d1009e625b782c61c86ef39296c9d1af0eb567b8acc6b8b"),
            ("break-next-10-root-arithmetic-break-operand", "ast", "admitted_match_candidate", 11, "6c4a5fd9eee1ec536442cbb6fa341699e52254ebb091dbfe61d12b545cd48b72"),
            ("break-next-11-call-argument-break-refusal", "syntax_error", "common_control", 16, "cf7c9b58eb9d74a905e7edbfb138827efceba5ca3d72d6a08c18ab4aabc77751"),
            ("break-next-12-assignment-next-refusal", "syntax_error", "common_control", 15, "f9c276961cfeaad74c882ec94b65bbf192975bfa93b0ec0e8853dcd2100cc47f"),
            ("break-next-13-grouped-empty-break", "ast", "admitted_match_candidate", 7, "c40f0d3a8a70aa5d56f8465c7207eaf0fa660e11cb4f289a28f0de70f6c3a50d"),
            ("break-next-14-break-parenthesized-call", "ast", "admitted_match_candidate", 8, "a22d6189c1a382c09d2deab03f1e95c6c8a2d0c9489bbe47bd567ecf76262853"),
            ("break-next-15-break-spaced-group", "ast", "admitted_match_candidate", 9, "a9d4fe04e587618bf186f3b86c8e4f6929f4b7bf314847b69606dfe3bf0a9fdf"),
            ("break-next-16-hash-value-break", "ast", "admitted_match_candidate", 18, "62ea96eb2f0c40773819ae1dc7ffd1f78a922fb2b9efeb45bde1240b7daf4d28"),
            ("break-next-17-index-break-refusal", "syntax_error", "common_control", 14, "485fb818a66ca2e7dbb7deb8b356184998e8a51250c1f4126128a9716477dea2"),
            ("break-next-18-array-break-refusal", "syntax_error", "common_control", 9, "6e409386ebdd97409a849d6c961efe06eb71b117fb0cef6457d2d6f8fca7cbdc"),
            ("break-next-19-hash-key-break-refusal", "syntax_error", "common_control", 14, "edf2123cbfe9718fe6042b181df03122fbe5105dc11495b4492b09bbdf32eea9"),
            ("break-next-20-break-if-next-refusal", "syntax_error", "common_control", 13, "bbaf07774441c99b767c0e37774a32cf70ed900c0fe94b972ac69c50d49e5a80"),
            ("break-next-21-arithmetic-postfix-if-association", "ast", "admitted_match_candidate", 21, "c4e8b92db715e5fbac01c213ec89957e2e0a0a1cea535bc0c8644422b76119d6"),
            ("break-next-22-break-arithmetic-postfix-if-association", "ast", "admitted_match_candidate", 21, "b322f674cad240fd009db2823f077a92e91a61be562cbf26c591bf963a784e21"),
            ("break-next-23-grouped-call-argument-break", "ast", "admitted_match_candidate", 16, "f87f10285969919e473e755504a0bbf930229d3f43685c4f371271687ecdb20e"),
            ("break-next-24-grouped-assignment-next", "ast", "admitted_match_candidate", 15, "7081b5a71f6235ace3e40567b03082d2628e8ab935e39c74fd2d87856dabfb08"),
        )
        added = rows[281:305]
        self.assertEqual([row["id"] for row in added], [item[0] for item in expected])
        for row, (fixture_id, pin_status, role, size, digest) in zip(added, expected):
            relative_path = f"fixtures/{fixture_id}.cr"
            with self.subTest(fixture=fixture_id):
                source = (packet / relative_path).read_bytes()
                self.assertEqual(row["path"], relative_path)
                self.assertEqual(row["source_repo_path"], "tools/oracle/whole_ast_differential/" + relative_path)
                self.assertEqual(row["expected_pin_parser_status"], pin_status)
                self.assertEqual(row["comparison_role"], role)
                self.assertEqual(row["bytes"], size)
                self.assertEqual(row["sha256"], digest)
                self.assertEqual(len(source), size)
                self.assertEqual(hashlib.sha256(source).hexdigest(), digest)

    def test_call_block_fixtures_append_to_the_frozen_305_row_prefix(self):
        packet = Path(__file__).resolve().parent
        manifest = json.loads((packet / "fixture-manifest.json").read_text(encoding="utf-8"))
        rows = manifest["fixtures"]
        self.assertEqual(len(rows), 385)
        self.assertEqual(manifest["projection_schema"], "common-control-ast-normalized/v13")
        self.assertEqual(diff.RECORD_SCHEMA, "common-control-ast-record/v3")
        self.assertEqual(
            hashlib.sha256(json.dumps(rows[:305], separators=(",", ":"), ensure_ascii=False).encode("utf-8")).hexdigest(),
            "1691a38d42ca5ce3606e9c0f356019bdf710f7cc47c578e4f1490453e28976bd",
        )
        expected = (
            ("call-block-01-root-receiver-do", "admitted_match_candidate", 33, "479368cb5f4e359ea105d6391692406b4830264f8cf867fe045cb56c0f9482ab"),
            ("call-block-02-root-receiver-brace", "admitted_match_candidate", 28, "fabf404f1cb209323fbcbf092737722743de924e71897a5f11214ac067810467"),
            ("call-block-03-boolean-receiver-do", "admitted_match_candidate", 41, "5d83ce41adaad13428976ee8ba7c10599a106cbb0c766a22a8a8bc9d4bbed246"),
            ("call-block-04-boolean-receiver-brace", "admitted_match_candidate", 36, "55b870bfbb5109a0b6e3c6f1d2d20f1dcee4d83d2d213d93cee3c3516077d078"),
            ("call-block-05-command-boolean-do", "admitted_match_candidate", 49, "7837e549b0703ec87ee1b38e9641cbfa34339ceddcd11f09e8a11b64f3f37a8f"),
            ("call-block-06-command-boolean-brace", "admitted_match_candidate", 44, "801f0d61d39fb967dcb7bf8c5fe50448f3c4ebe86e9b0fe7815f78d5da11dd0e"),
            ("call-block-07-named-argument-brace-value", "coverage_gap", 44, "205842be016ac994697111b483dba961079ab779cd004bc4909ff649754b9080"),
            ("call-block-08-if-condition-brace", "admitted_match_candidate", 55, "51ca475b76096a0abac5a2360abd959c35328c4f893b2f0954f1713962f78ceb"),
            ("call-block-09-parenthesized-boolean-do-argument", "admitted_match_candidate", 50, "28c216117a001d68bd7d922eaf23fc88e120661ac9e95b751a447ea831ceaffc"),
            ("call-block-10-parenthesized-call-do-argument", "admitted_match_candidate", 41, "20c2fb9edb81ef9207508cc62dbefbb5c2209d22fb84d4c925d4a36e307e43d8"),
            ("call-block-11-named-argument-do-value", "coverage_gap", 48, "e764ad2388971eaa8e1c6582d4c605e01d2f7cb172b30324c6f8d9b3a72f8564"),
            ("call-block-12-command-two-arguments-do", "admitted_match_candidate", 40, "cab4c043b232f7fc380652609eacbf1cd1b2fea7b9d50d9bd27754b1f6a12f7a"),
            ("call-block-13-case-subject-brace-call", "admitted_match_candidate", 60, "4daf53fd8ddcce3046553a51b4158e2e96f74b8353d0c9e0b699ae74fd4c228b"),
            ("call-block-14-empty-parenthesized-brace-call", "admitted_match_candidate", 16, "cae0c3d1796b770f4022aedb3ab140666736b1884cd1fdbada4f299f25cf5852"),
            ("call-block-15-two-argument-parenthesized-brace-call", "admitted_match_candidate", 20, "ff2ff26cbea13ce4378d692a44edd763652ab230c1d7b2416bcb4299274c0007"),
            ("call-block-16-indexed-assignment-after-brace-call", "coverage_gap", 34, "2818ab3cef168663cfcf9dfc02fd3b88dc77b92aa9c27b550d76997abf506374"),
            ("call-block-17-nested-do-blocks-in-parenthesized-call", "admitted_match_candidate", 60, "ef27581afdb2d64b12b91da2238a00ea4e8262c54ed91098e7144f1cf0de5654"),
        )
        appended = rows[305:322]
        self.assertEqual([row["id"] for row in appended], [item[0] for item in expected])
        self.assertEqual(sum(row["comparison_role"] == "admitted_match_candidate" for row in appended), 14)
        self.assertEqual(sum(row["comparison_role"] == "coverage_gap" for row in appended), 3)
        for row, (fixture_id, role, size, digest) in zip(appended, expected):
            relative_path = f"fixtures/{fixture_id}.cr"
            with self.subTest(fixture=fixture_id):
                source = (packet / relative_path).read_bytes()
                self.assertEqual(row["path"], relative_path)
                self.assertEqual(row["source_repo_path"], "tools/oracle/whole_ast_differential/" + relative_path)
                self.assertEqual(row["expected_pin_parser_status"], "ast")
                self.assertEqual(row["comparison_role"], role)
                self.assertEqual(row["bytes"], size)
                self.assertEqual(row["sha256"], digest)
                self.assertEqual(len(source), size)
                self.assertEqual(hashlib.sha256(source).hexdigest(), digest)

    def test_local_control_body_multi_assignment_fixtures_append_to_frozen_322_row_prefix(self):
        packet = Path(__file__).resolve().parent
        manifest = json.loads((packet / "fixture-manifest.json").read_text(encoding="utf-8"))
        rows = manifest["fixtures"]
        self.assertEqual(len(rows), 385)
        self.assertEqual(
            hashlib.sha256(json.dumps(rows[:322], separators=(",", ":"), ensure_ascii=False).encode("utf-8")).hexdigest(),
            "7237567e59fc8adbb7a1df1b514deeb37360b37445280cfa3f2b119c7c676b2d",
        )
        expected = (
            ("multi-assign-29-method-if-body-local", 119, "7a9c114ca6fc4ad6b311ac59998be175db073aa5c530c9708d960960c1be0543"),
            ("multi-assign-30-method-unless-body-local", 127, "d1f0658ec14bd1967d3664b799e3d889b9170985cd28b25708fa0e16fde5024f"),
            ("multi-assign-31-method-while-body-local", 125, "c745b35383bcb5b8c9ab25ae212eb6ee674b0163b7583a20ff0078e2cb922267"),
            ("multi-assign-32-method-until-body-local", 125, "97b6c188708ddaa66386a2001a925bfae1803bacbf11962f5773458e63b4f0e2"),
            ("multi-assign-33-method-nested-if-while-body-local", 159, "5fef785d65feeffa22265310f07ef1dffb1dfe1cf5f134656be775a1294c7bb5"),
            ("multi-assign-34-method-if-body-sequence-exports", 150, "0ab5fd98e834190c5a3670aab1769a58c3e8d348f75721dee15196e7bee9194e"),
        )
        added = rows[322:328]
        self.assertEqual([row["id"] for row in added], [item[0] for item in expected])
        for row, (fixture_id, size, digest) in zip(added, expected):
            relative_path = f"fixtures/{fixture_id}.cr"
            with self.subTest(fixture=fixture_id):
                source = (packet / relative_path).read_bytes()
                self.assertEqual(row["path"], relative_path)
                self.assertEqual(row["source_repo_path"], "tools/oracle/whole_ast_differential/" + relative_path)
                self.assertEqual(row["expected_pin_parser_status"], "ast")
                self.assertEqual(row["comparison_role"], "admitted_match_candidate")
                self.assertEqual(row["bytes"], size)
                self.assertEqual(row["sha256"], digest)
                self.assertEqual(len(source), size)
                self.assertEqual(hashlib.sha256(source).hexdigest(), digest)

    def test_mixed_local_instance_multi_assignment_rows_append_to_frozen_328_prefix(self):
        packet = Path(__file__).resolve().parent
        manifest = json.loads((packet / "fixture-manifest.json").read_text(encoding="utf-8"))
        rows = manifest["fixtures"]
        self.assertEqual(len(rows), 385)
        self.assertEqual(
            hashlib.sha256(json.dumps(rows[:328], separators=(",", ":"), ensure_ascii=False).encode("utf-8")).hexdigest(),
            "134d198d259b6715080509819f17bb1a342ec8dc73117dd425cef9248beb8930",
        )
        expected = (
            ("multi-assign-35-local-then-instance-unbound-rhs", 62, "d48b18321bbc369ca4b7baa2f4fb84e3f1e406860470c307a63376e887b18af8"),
            ("multi-assign-36-instance-then-local-unbound-rhs", 68, "29aba696026dd9d1d43059793bcd3e71abde9b06800e8d0e5b3a31373da0c051"),
            ("multi-assign-37-all-instance-unbound-rhs-locals", 76, "32ba2b63ce889a87babf95172c3aa22dff823a78f38bdd789ba069b80eb7d518"),
        )
        appended = rows[328:331]
        self.assertEqual([row["id"] for row in appended], [item[0] for item in expected])
        for row, (fixture_id, size, digest) in zip(appended, expected):
            relative_path = f"fixtures/{fixture_id}.cr"
            with self.subTest(fixture=fixture_id):
                source = (packet / relative_path).read_bytes()
                self.assertEqual(row["path"], relative_path)
                self.assertEqual(row["source_repo_path"], "spec/frontend/multi_assignment_binding_spec.cr")
                self.assertEqual(row["expected_pin_parser_status"], "ast")
                self.assertEqual(row["comparison_role"], "admitted_match_candidate")
                self.assertEqual(row["bytes"], size)
                self.assertEqual(row["sha256"], digest)
                self.assertEqual(len(source), size)
                self.assertEqual(hashlib.sha256(source).hexdigest(), digest)

    def test_postfix_control_multi_assignment_rows_append_to_frozen_331_prefix(self):
        packet = Path(__file__).resolve().parent
        manifest = json.loads((packet / "fixture-manifest.json").read_text(encoding="utf-8"))
        rows = manifest["fixtures"]
        self.assertEqual(len(rows), 385)
        self.assertEqual(
            hashlib.sha256(json.dumps(rows[:331], separators=(",", ":"), ensure_ascii=False).encode("utf-8")).hexdigest(),
            "548b67b5de760f5b1a48f360969d00518987c20f2c0bcc7958b504ebbed9d031",
        )
        expected = (
            ("multi-assign-38-root-if-local", "fixtures/multi-assign-38-root-if-local.cr", 29, "899d7b6513cf13ab3027ffa145178f6a362e312b4d51494b79b6bc5b1aa66098"),
            ("multi-assign-39-root-unless-mixed", "fixtures/multi-assign-39-root-unless-mixed.cr", 39, "455d36236eb5d8909e4b24691820fd25c217d238fe95ee737e139c072f73016b"),
            ("multi-assign-40-method-mixed-grouped", "fixtures/multi-assign-40-method-mixed-grouped.cr", 65, "8b30ea1f363c8471f40d0bc40c4a1e3844393e752598b33e92f9810599e5902c"),
            ("multi-assign-41-method-body-before-condition", "fixtures/multi-assign-41-method-body-before-condition.cr", 62, "55909f93c4699fd2ffab818e8288c91dba45da916e94ffd86a8b1ec0e8fa6b0b"),
            ("multi-assign-42-method-target-read-condition", "fixtures/multi-assign-42-method-target-read-condition.cr", 58, "64f978c187d34fbb49b94cf0084f05b01e728fa6ebd936e36eacd47243d6ac01"),
            ("multi-assign-43-prefix-if-body-inner-postfix", "fixtures/multi-assign-43-prefix-if-body-inner-postfix.cr", 45, "d576a015da28f1d74c4d422dd4546f881bc452e4af79b15938e049534da06936"),
            ("multi-assign-44-prefix-while-body-inner-postfix", "fixtures/multi-assign-44-prefix-while-body-inner-postfix.cr", 66, "c81f02361edf32c1ea89be2109ded57cd6a3b2e8fdd1443a8a1738324c129d9f"),
            ("multi-assign-45-root-break-close-postfix", "fixtures/multi-assign-45-root-break-close-postfix.cr", 40, "d18f20268fedd0ae74c72ed7f61583fde9b94ad0cf6a804e45b9077abc30d372"),
            ("multi-assign-46-root-body-before-condition", "fixtures/multi-assign-46-root-body-before-condition.cr", 62, "5ba07227e9ebaa7df2ec1e92586749dc61c303fbf4fc6dceaacc12b6560f8ee5"),
        )
        added = rows[331:340]
        self.assertEqual([row["id"] for row in added], [item[0] for item in expected])
        for row, (fixture_id, relative_path, size, digest) in zip(added, expected):
            with self.subTest(fixture=fixture_id):
                source = (packet / relative_path).read_bytes()
                self.assertEqual(row["path"], relative_path)
                self.assertEqual(row["source_repo_path"], "tools/oracle/whole_ast_differential/" + relative_path)
                self.assertEqual(row["expected_pin_parser_status"], "ast")
                self.assertEqual(row["comparison_role"], "admitted_match_candidate")
                self.assertEqual(row["bytes"], size)
                self.assertEqual(row["sha256"], digest)
                self.assertEqual(len(source), size)
                self.assertEqual(hashlib.sha256(source).hexdigest(), digest)

    def test_receiver_command_rows_append_to_frozen_340_prefix(self):
        packet = Path(__file__).resolve().parent
        manifest = json.loads((packet / "fixture-manifest.json").read_text(encoding="utf-8"))
        rows = manifest["fixtures"]
        self.assertEqual(len(rows), 385)
        self.assertEqual(manifest["projection_schema"], "common-control-ast-normalized/v13")
        self.assertEqual(
            hashlib.sha256(json.dumps(rows[:340], separators=(",", ":"), ensure_ascii=False).encode("utf-8")).hexdigest(),
            "03d302530b91d3f81e1cff367c6b27369cfd68b5de30b07794cb2320f9e07ef3",
        )
        expected = (
            ("receiver-command-01-root-receiver-command", 23, "a69a309e09ea81f993464bbe7cf2dadf70de5271497e04363bb7262315dcc1bf", "ast", "admitted_match_candidate"),
            ("receiver-command-02-method-receiver-command", 39, "5a7255b304e1b05370feae1ec57da4cb5aaf2fe8a5410e136a6746f7ed4e29e8", "ast", "admitted_match_candidate"),
            ("receiver-command-03-dotted-receiver-command", 39, "74db925baf7cc82619e73b9fb8fbbf5aaeddc22beaaf5172fc20f8899b4d3422", "ast", "admitted_match_candidate"),
            ("receiver-command-04-receiver-command-two-args", 44, "c98689df0960886e0178a372ae4efe5d210d119f1534e7177bf35bbb18a2a3e7", "ast", "admitted_match_candidate"),
            ("receiver-command-05-nested-bare-command", 38, "ec2af58c67979b64b745e8866439e4fde5ce1291caec217a7304227030e90f55", "ast", "admitted_match_candidate"),
            ("receiver-command-06-nested-receiver-command", 47, "58e72db742a3ec518400ae493a75b3b8213aaaa70e509b3afb0c29e1fc53a964", "ast", "admitted_match_candidate"),
            ("receiver-command-07-nested-parenthesized-receiver-control", 49, "62c8b7e29ecbf6d8cb0b2e160659f3f09e621df691010b35cdaee815354e5d09", "ast", "admitted_match_candidate"),
            ("receiver-command-08-assignment-rhs-fresh-binding", 86, "400c23232d201ebad2d6aff6502e06c7610fdb5d82bf45b06d548cb5794f18a3", "ast", "admitted_match_candidate"),
            ("receiver-command-09-signed-command-argument-adjacent", 33, "079c38571eaf0ad2ef10fbc44fc9ce29d318d3251a750b2632121e00b292f21a", "ast", "common_control"),
            ("receiver-command-10-signed-command-argument-spaced", 34, "644ff80afab495358807bfd848d8a7fb44f19f065c902f07471b8466e69bb962", "ast", "common_control"),
            ("receiver-command-11-receiver-command-postfix-if", 48, "dddabfeda392aea7748784deda5af60866aa40512163061707f45d7b2ab6771a", "ast", "admitted_match_candidate"),
            ("receiver-command-12-receiver-command-postfix-unless", 52, "6e85f634811995eb62cbbffa2d65dd97bcdb75e6e51e4f7a7605c9a34c3cd577", "ast", "admitted_match_candidate"),
            ("receiver-command-13-parenthesized-receiver-postfix-if-control", 49, "8e3231717950d5fabad1db4dbd2d55542eb5ef4ed66559badf6254e6caadcc5b", "ast", "admitted_match_candidate"),
            ("receiver-command-14-parenthesized-receiver-postfix-unless-control", 53, "9ada3c5f06355c7a0fff24e912d83d33e012f53e81d12db6d1d44e49467ef73a", "ast", "admitted_match_candidate"),
            ("receiver-command-15-receiver-no-argument-boundary", 30, "6194a46a21dcc47213ebfba344a100411bbaa5137743ddc6ced86e02a9e1741a", "ast", "common_control"),
            ("receiver-command-16-receiver-command-missing-after-comma", 37, "5bcbf440226b5ac7d3c9d73742da6e49758e797be94e012526b8d7d052ffc560", "syntax_error", "common_control"),
            ("receiver-command-17-nested-receiver-command-brace-block", 63, "a33c6e2cbecbf1f1febaf1eb97fa65e913d5a1bed6b8641be4aeaada124eb623", "ast", "admitted_match_candidate"),
            ("receiver-command-18-nested-receiver-command-do-block", 72, "23e1e01e7b3ec6d71193e1c7ab7ad0150806b90f9edd79553b11889c4cb04fe5", "ast", "admitted_match_candidate"),
            ("receiver-command-19-nested-parenthesized-receiver-brace-control", 65, "79007ee0572c3bf8615dae4338f23466784234cf637bfcfe8b6c248618a9efb4", "ast", "admitted_match_candidate"),
            ("receiver-command-20-nested-parenthesized-receiver-do-control", 74, "6b43e986696e9dd681ef0b095b6b12eb0c1c2953dac2a0b4a1443fedc8df44f0", "ast", "admitted_match_candidate"),
            ("receiver-command-block-01-direct-receiver-command-brace", 55, "5d025b626eb7ab080a2c9364d429fd2ba818fb1b2c83ff2e526aa8cf1f59c312", "ast", "admitted_match_candidate"),
            ("receiver-command-block-02-direct-receiver-command-do", 64, "d1d7bf920b4531c90138c2db4d0d51bddc4e3a7b954979be1dfa1664e18b573c", "ast", "admitted_match_candidate"),
            ("receiver-command-block-03-direct-receiver-parenthesized-brace", 56, "036594065ba2a0e6d3fd10c4921a21244d610a2b2b8bca6c5d522bd89e5c354e", "ast", "admitted_match_candidate"),
            ("receiver-command-block-04-direct-receiver-parenthesized-do", 65, "b10fa35042a3a04db458785d9acccdfc2cf0761d3aadb72ed4792ab2fa16c45f", "ast", "admitted_match_candidate"),
        )
        added = rows[340:364]
        self.assertEqual(len(added), len(expected))
        self.assertEqual([row["id"] for row in added], [item[0] for item in expected])
        for row, (fixture_id, size, digest, pin_status, role) in zip(added, expected):
            relative_path = f"fixtures/{fixture_id}.cr"
            with self.subTest(fixture=fixture_id):
                source = (packet / relative_path).read_bytes()
                self.assertEqual(row["path"], relative_path)
                self.assertEqual(
                    row["source_repo_path"],
                    "tools/oracle/whole_ast_differential/" + relative_path,
                )
                self.assertEqual(row["expected_pin_parser_status"], pin_status)
                self.assertEqual(row["comparison_role"], role)
                self.assertEqual(row["bytes"], size)
                self.assertEqual(row["sha256"], digest)
                self.assertEqual(len(source), size)
                self.assertEqual(hashlib.sha256(source).hexdigest(), digest)

    def test_receiver_transfer_tail_do_rows_append_to_frozen_364_prefix(self):
        packet = Path(__file__).resolve().parent
        manifest = json.loads((packet / "fixture-manifest.json").read_text(encoding="utf-8"))
        rows = manifest["fixtures"]
        self.assertEqual(len(rows), 385)
        self.assertEqual(manifest["projection_schema"], "common-control-ast-normalized/v13")
        self.assertEqual(
            hashlib.sha256(json.dumps(rows[:364], separators=(",", ":"), ensure_ascii=False).encode("utf-8")).hexdigest(),
            "2416fcc8ae128c9b07ad701c49d6d9f64e5b8fffe56bf49fc9a680798507794d",
        )
        expected = (
            ("receiver-command-transfer-01-receiver-break-do", 40, "86f295057f0d84e259f9b1240fa64da1c448f76bc24026f60ff360e5a5346155"),
            ("receiver-command-transfer-02-implicit-break-do", 35, "2c4c7bed15159066418c2043757b6c5ad58ccd800617b4c9990c9225069b0a98"),
        )
        added = rows[364:366]
        self.assertEqual([row["id"] for row in added], [item[0] for item in expected])
        for row, (fixture_id, size, digest) in zip(added, expected):
            relative_path = f"fixtures/{fixture_id}.cr"
            with self.subTest(fixture=fixture_id):
                source = (packet / relative_path).read_bytes()
                self.assertEqual(row["path"], relative_path)
                self.assertEqual(
                    row["source_repo_path"],
                    "tools/oracle/whole_ast_differential/" + relative_path,
                )
                self.assertEqual(row["expected_pin_parser_status"], "ast")
                self.assertEqual(row["comparison_role"], "admitted_match_candidate")
                self.assertEqual(row["bytes"], size)
                self.assertEqual(row["sha256"], digest)
                self.assertEqual(len(source), size)
                self.assertEqual(hashlib.sha256(source).hexdigest(), digest)

    def test_pointer_of_rows_append_to_the_frozen_366_prefix(self):
        packet = Path(__file__).resolve().parent
        manifest = json.loads((packet / "fixture-manifest.json").read_text(encoding="utf-8"))
        rows = manifest["fixtures"]
        self.assertEqual(len(rows), 385)
        self.assertEqual(manifest["projection_schema"], "common-control-ast-normalized/v13")
        prefix = json.dumps(rows[:366], separators=(",", ":"), ensure_ascii=False).encode("utf-8")
        self.assertEqual(
            hashlib.sha256(prefix).hexdigest(),
            "12e74f888eacbeb68ba485b09ec8db76a6f95390a658d5d485a3d19af1a51e98",
        )
        expected = (
            ("pointerof-01-root-number", 13, "dae5b319bb7f47d7bb12637eda7aa9bfdb99e497b97fba34fc9cd6434a12417d", "ast", "admitted_match_candidate"),
            ("pointerof-02-root-assigned-local", 19, "641d234e6cc533ca3fdf43a4938dbdd0e84bbfe2b36963349bbe79e47c8b5843", "ast", "admitted_match_candidate"),
            ("pointerof-03-root-unbound-name", 19, "ed4473246cacfe41570fd8872d6abced33b6bb77af8d4380c4bb68a0070b69a0", "ast", "admitted_match_candidate"),
            ("pointerof-04-method-instance-variable", 63, "fedf7754dca6588280118e793fd4e40d362ad42487ab561effe1c37e47b91297", "ast", "admitted_match_candidate"),
            ("pointerof-05-root-constant-path-heldout", 23, "ca3e000d02ff0bdeb274ed936124f44878c55c3c42c31e4bae57aae09067e705", "ast", "coverage_gap"),
            ("pointerof-06-multiline-operand", 76, "7ebfeffa3d0128059d561d6102872cae5069dc7b762da524bb28d9902f0d06e7", "ast", "admitted_match_candidate"),
            ("pointerof-07-mutex-receiver-command", 72, "01f5fc5b5c43a1e0f11f60508647fd05db5f86d0e79f4f2826cee60b3e3f031a", "ast", "admitted_match_candidate"),
            ("pointerof-08-method-assignment-rhs", 82, "d8709db6ff754ad7b0ef091aef26d7273b0582718b3f79e9ef8ff0e6e3fd9797", "ast", "admitted_match_candidate"),
            ("pointerof-09-typed-proc-body", 39, "607a81026839d29310d5ac8972bdc7bdb12a250ed1c3041e9e7ea943f021aea4", "ast", "admitted_match_candidate"),
            ("pointerof-10-receiver-command-inside-operand", 76, "309945006933fbff0dca789c5aaf597f3bebce32e58dfe236a0dc36e36910fa4", "ast", "admitted_match_candidate"),
            ("pointerof-11-parenthesized-receiver-brace", 85, "3ba5a16b8befd451e2e40971ba629d5fc8446ed150816cb6939fa108c1ade66a", "ast", "admitted_match_candidate"),
            ("pointerof-12-command-do-block", 32, "936ce3bccd6169d3add325a90aeeeb4043b748ea3d89d89b7ce60a211ceec020", "ast", "admitted_match_candidate"),
            ("pointerof-13-command-brace-heldout", 27, "5e9a929e70720827acaab20c9720c924d01ff6b460e46f0549d3432a7c09b6ad", "ast", "coverage_gap"),
            ("pointerof-14-break-operand", 40, "2a786064fb6610e81a07a7774466fd19c23eb14fdc0df166b6b5913c90390230", "ast", "admitted_match_candidate"),
            ("pointerof-15-next-operand", 39, "453ffe137fc37da009ac1d5608d21f4fd321ab91fd4aa54d78c05e7e30be8812", "ast", "admitted_match_candidate"),
            ("pointerof-16-missing-close", 18, "1113e423904d918b2f6d9c24b0d8112cf07cdbca8c89974ac266441a2da853d0", "syntax_error", "common_control"),
            ("pointerof-17-no-parentheses", 12, "dc53aaaecc84cf711c98996eed9f0ef0c031b1791526754aeaecdbc3103d68cd", "syntax_error", "common_control"),
            ("pointerof-18-grouped-self-heldout", 18, "bc60262695653121702bdfd69919826197a79807939946475fa4d27a6a118657", "ast", "coverage_gap"),
            ("pointerof-19-direct-assignment", 17, "e47054d42b0b9f7bd6358ca6fd90c01c1d2efda7aabe59f45f9036ebb37367b9", "ast", "admitted_match_candidate"),
        )
        appended = rows[366:]
        self.assertEqual([row["id"] for row in appended], [item[0] for item in expected])
        for row, (fixture_id, size, digest, pin_status, role) in zip(appended, expected):
            relative_path = f"fixtures/{fixture_id}.cr"
            with self.subTest(fixture=fixture_id):
                source = (packet / relative_path).read_bytes()
                self.assertEqual(row["path"], relative_path)
                self.assertEqual(row["source_repo_path"], "tools/oracle/whole_ast_differential/" + relative_path)
                self.assertEqual(row["expected_pin_parser_status"], pin_status)
                self.assertEqual(row["comparison_role"], role)
                self.assertEqual(row["bytes"], size)
                self.assertEqual(row["sha256"], digest)
                self.assertEqual(len(source), size)
                self.assertEqual(hashlib.sha256(source).hexdigest(), digest)

    def test_interpolation_does_not_rewrite_a_bare_call_as_a_variable(self):
        pin_value = root(interpolated([{"tag": "call", "form": "implicit", "name": "name", "receiver": None, "args": [], "block": None}]), kind="interpolated")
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


class PrefixLoopProjectionTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        (self.root / "fixtures").mkdir()
        (self.root / "fixtures/08-top-level-case-subject-if.cr").write_bytes(SOURCE)
        self.manifest = fixture_manifest()

    def tearDown(self):
        self.temp.cleanup()

    def compare_values(self, pin_value, candidate_value, kind):
        pin = pin_record(root(pin_value, kind=kind))
        candidate = candidate_record(root(candidate_value, kind=kind))
        return diff.compare_records(self.manifest, self.root, [pin], [candidate])["results"][0]

    def test_loop_polarity_condition_order_and_literal_payload_are_preserved(self):
        expected = prefix_loop("while", var("keep_going"), number("1"))
        self.assertEqual(self.compare_values(expected, expected, "prefix_loop")["outcome"], "match")
        variants = (
            prefix_loop("until", var("keep_going"), number("1")),
            prefix_loop("while", number("1"), var("keep_going")),
            prefix_loop("while", var("keep_going"), number("2")),
        )
        for variant in variants:
            with self.subTest(variant=variant):
                self.assertEqual(self.compare_values(expected, variant, "prefix_loop")["outcome"], "ast_shape_mismatch")

        for malformed in (
            {"tag": "prefix_loop", "polarity": "other", "condition": var("keep_going"), "body": number("1")},
            {"tag": "prefix_loop", "polarity": "while", "condition": var("keep_going"), "body": number("1"), "end": "end"},
        ):
            with self.subTest(malformed=malformed):
                with self.assertRaises(diff.ContractError):
                    self.compare_values(malformed, malformed, "prefix_loop")

    def test_control_transfer_kind_value_and_grouped_value_order_are_preserved(self):
        empty_transfer = control_transfer("next")
        self.assertEqual(self.compare_values(empty_transfer, empty_transfer, "control_transfer")["outcome"], "match")
        single_value = control_transfer("return", number("1"))
        self.assertEqual(self.compare_values(single_value, single_value, "control_transfer")["outcome"], "match")

        expected = control_transfer("break", {"tag": "seq", "items": [var("first"), var("second")]})
        self.assertEqual(self.compare_values(expected, expected, "control_transfer")["outcome"], "match")
        variants = (
            control_transfer("next", {"tag": "seq", "items": [var("first"), var("second")]}),
            control_transfer("return", {"tag": "seq", "items": [var("first"), var("second")]}),
            control_transfer("break", {"tag": "seq", "items": [var("second"), var("first")]}),
            control_transfer("break", {"tag": "seq", "items": [var("first"), var("changed")]}),
            control_transfer("break"),
        )
        for variant in variants:
            with self.subTest(variant=variant):
                self.assertEqual(self.compare_values(expected, variant, "control_transfer")["outcome"], "ast_shape_mismatch")

    def test_control_transfer_projection_rejects_unknown_kinds_and_extra_fields(self):
        invalid = (
            {"tag": "control_transfer", "kind": "throw", "value": None},
            {"tag": "control_transfer", "kind": "break", "value": None, "target": "outer"},
        )
        for value in invalid:
            with self.subTest(value=value):
                with self.assertRaises(diff.ContractError):
                    self.compare_values(value, value, "control_transfer")

    def test_method_parameters_retain_name_order_type_and_return_type(self):
        first = {"tag": "parameter", "name": "left", "type": type_path("Int32")}
        second = {"tag": "parameter", "name": "right", "type": type_path("String")}
        expected = method_definition("combine", var("left"), [first, second], type_path("Bool"))
        variants = (
            method_definition("combine", var("left"), [{**first, "name": "other"}, second], type_path("Bool")),
            method_definition("combine", var("left"), [second, first], type_path("Bool")),
            method_definition("combine", var("left"), [first, {**second, "type": type_path("Bytes")}], type_path("Bool")),
            method_definition("combine", var("left"), [first, second], type_path("Int32")),
        )
        whole_root = lambda method: class_definition(type_path("Widget"), [method])
        self.assertEqual(self.compare_values(whole_root(expected), whole_root(expected), "class_def")["outcome"], "match")
        for variant in variants:
            with self.subTest(variant=variant):
                self.assertEqual(self.compare_values(whole_root(expected), whole_root(variant), "class_def")["outcome"], "ast_shape_mismatch")

    def test_function_parameters_retain_order_types_and_required_return_type(self):
        first = {"tag": "parameter", "name": "source", "type": type_path("String")}
        second = {"tag": "parameter", "name": "count", "type": type_path("Int32")}
        expected = function_definition("copy", var("source"), [first, second], type_path("Bool"))
        self.assertEqual(self.compare_values(expected, expected, "function_def")["outcome"], "match")
        variants = (
            function_definition("copy", var("source"), [second, first], type_path("Bool")),
            function_definition("copy", var("source"), [{**first, "type": type_path("Bytes")}, second], type_path("Bool")),
            function_definition("copy", var("source"), [{**first, "name": "input"}, second], type_path("Bool")),
            function_definition("copy", var("source"), [first, second], type_path("UInt32")),
        )
        for variant in variants:
            with self.subTest(variant=variant):
                self.assertEqual(self.compare_values(expected, variant, "function_def")["outcome"], "ast_shape_mismatch")

        missing_parameter_type = copy.deepcopy(expected)
        missing_parameter_type["signature"]["parameters"][0]["type"] = None
        self.assert_contract_error_for_value(missing_parameter_type, "function_def")
        missing_return_type = copy.deepcopy(expected)
        missing_return_type["signature"]["return_type"] = None
        self.assert_contract_error_for_value(missing_return_type, "function_def")

        method_with_default_metadata = method_definition(
            "combine", var("left"), [{**first, "default": number("0")}, second], type_path("Bool"),
        )
        self.assert_contract_error_for_value(method_with_default_metadata, "method_def")

    def test_nominal_sibling_method_order_is_not_erased(self):
        expected = class_definition(type_path("Widget"), [method_definition("first", var("a")), method_definition("second", var("b"))])
        reordered = class_definition(type_path("Widget"), [method_definition("second", var("b")), method_definition("first", var("a"))])
        self.assertEqual(self.compare_values(expected, reordered, "class_def")["outcome"], "ast_shape_mismatch")

    def assert_contract_error_for_value(self, value, kind):
        row = pin_record(root(value, kind=kind))
        with self.assertRaises(diff.ContractError):
            diff.compare_records(self.manifest, self.root, [row], [candidate_record(row["normalized"])])


if __name__ == "__main__":
    unittest.main()
