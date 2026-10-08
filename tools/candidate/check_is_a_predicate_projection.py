#!/usr/bin/env python3
"""Offline guards for the explicit IsA profile and source-origin helper."""

from __future__ import annotations

import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import sys
import tempfile

MODULE_PATH = Path(__file__).with_name("is_a_predicate_projection.py")
SPEC = importlib.util.spec_from_file_location("is_a_predicate_projection", MODULE_PATH)
if SPEC is None or SPEC.loader is None:
    raise RuntimeError("cannot load is_a_predicate_projection.py")
projection = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = projection
SPEC.loader.exec_module(projection)


ROOT = Path(__file__).resolve().parents[2]
FIXTURES = ROOT / "spec/frontend/fixtures/parser_source_span_full_file"
MEASURED = (
    "is_a_parenthesized_types.json",
    "is_a_unparenthesized_types.json",
    "is_a_receiver_layouts.json",
    "is_a_expression_slots.json",
    "is_a_grouping_and_postfix.json",
    "is_a_prefix_binary_shorthand.json",
)
SIX_METHOD_SOURCES = (
    "is_a_parenthesized_types.cr",
    "is_a_unparenthesized_types.cr",
)


class CheckError(AssertionError):
    pass


class Checks:
    def __init__(self) -> None:
        self.count = 0

    def ok(self, condition: bool, label: str) -> None:
        self.count += 1
        if not condition:
            raise CheckError(label)

    def rejects(self, action, label: str, message_part: str | None = None) -> None:
        self.count += 1
        try:
            action()
        except projection.IsAPredicateProjectionError as error:
            if message_part is not None and message_part not in str(error):
                raise CheckError(f"{label}: wrong refusal: {error}") from error
            return
        raise CheckError(f"{label}: accepted an out-of-scope case")


def _selector_args() -> dict[str, object]:
    return {
        "profile": projection.PROFILE,
        "is_a_predicate_schema": projection.SCHEMA,
        "def_field_schema": projection.DEF_SCHEMA,
        "ast_field_schema": projection.AST_SCHEMA,
        "union_type_schema": projection.UNION_SCHEMA,
        "unary_not_schema": projection.NOT_SCHEMA,
        "selectors": {
            "is_a_predicate_schema": projection.SCHEMA,
            "def_field_schema": projection.DEF_SCHEMA,
            "ast_field_schema": projection.AST_SCHEMA,
            "union_type_schema": projection.UNION_SCHEMA,
            "unary_not_schema": projection.NOT_SCHEMA,
        },
    }


def _byte_offset(source: str, fragment: str, start: int = 0) -> int:
    source_bytes = source.encode("utf-8")
    fragment_bytes = fragment.encode("utf-8")
    offset = source_bytes.find(fragment_bytes, start)
    if offset < 0:
        raise CheckError(f"missing source fragment {fragment!r}")
    return offset


def _node(kind: str, start: int, end: int, ref: int, children=None) -> dict:
    return {
        "ref": ref,
        "kind": kind,
        "span": [start, end],
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": [] if children is None else children,
    }


def _predicate(source: str, receiver: tuple[int, int], type_span: tuple[int, int], *, type_kind="Path") -> dict:
    encoded = source.encode("utf-8")
    type_node = _node(type_kind, type_span[0], type_span[1], 3)
    receiver_node = _node("Var", receiver[0], receiver[1], 2)
    return _node("IsAPredicate", receiver[0], len(encoded), 1, [receiver_node, type_node])


def _validate_text(source: str, receiver_text: str, type_text: str = "Item") -> None:
    receiver_start = _byte_offset(source, receiver_text)
    type_start = _byte_offset(source, type_text, receiver_start + len(receiver_text.encode("utf-8")))
    receiver_end = receiver_start + len(receiver_text.encode("utf-8"))
    type_end = type_start + len(type_text.encode("utf-8"))
    node = _predicate(source, (receiver_start, receiver_end), (type_start, type_end))
    projection.validate_is_a_predicate(source.encode("utf-8"), node)


def _expect_invalid_text(
    checks: Checks,
    source: str,
    receiver_text: str,
    type_text: str = "Item",
    *,
    message_part: str | None = None,
    type_end_text: str | None = None,
) -> None:
    source_bytes = source.encode("utf-8")
    receiver_start = _byte_offset(source, receiver_text)
    receiver_end = receiver_start + len(receiver_text.encode("utf-8"))
    type_start = _byte_offset(source, type_text, receiver_end)
    type_end = (
        _byte_offset(source, type_end_text, type_start)
        if type_end_text is not None
        else type_start + len(type_text.encode("utf-8"))
    )
    node = _predicate(source, (receiver_start, receiver_end), (type_start, type_end))
    if type_end_text is not None:
        node["span"][1] = type_end
    checks.rejects(
        lambda: projection.validate_is_a_predicate(source_bytes, node),
        f"source layout {source!r}",
        message_part,
    )


def _walk_pin(node: dict):
    yield node
    for child in node.get("children", []):
        yield from _walk_pin(child["node"])


def _check_pin_ast_helpers(checks: Checks) -> None:
    expected_is_a_counts = (6, 6, 6, 6, 5, 2)
    all_is_a = []
    all_controls = []
    nil_check_counts = {False: 0, True: 0}
    for fixture, expected_count in zip(MEASURED, expected_is_a_counts):
        raw = projection.load_raw_fixture(
            FIXTURES / fixture,
            expected_profile=projection.PROFILE,
        )
        nodes = list(_walk_pin(raw["pin"]["ast"]))
        is_a_nodes = [node for node in nodes if node.get("kind") == "Crystal::IsA"]
        controls = [
            node for node in nodes
            if node.get("kind") in {"Crystal::If", "Crystal::Unless"}
            and isinstance(node.get("fields"), dict)
            and any(child.get("edge") == "cond" and child.get("node", {}).get("kind") == "Crystal::IsA"
                    for child in node.get("children", []) if isinstance(child, dict))
        ]
        checks.ok(len(is_a_nodes) == expected_count, f"measured IsA count {fixture}")
        for node in is_a_nodes:
            projection.validate_pin_is_a_node(node)
            nil_check_counts[node["fields"].get("nil_check")] += 1
        for node in controls:
            projection.validate_pin_is_a_control(node)
        all_is_a.extend(is_a_nodes)
        all_controls.extend(controls)

    checks.ok(nil_check_counts == {False: 30, True: 1}, "measured nil_check field census")
    checks.ok(
        [(node["kind"], tuple(child["edge"] for child in node["children"])) for node in all_controls]
        == [("Crystal::If", ("cond", "then", "else")), ("Crystal::Unless", ("cond", "then", "else"))],
        "measured direct If/Unless control roster",
    )

    ordinary = copy.deepcopy(all_is_a[0])
    for bad_value in (0, 1, None, "false"):
        bad = copy.deepcopy(ordinary)
        bad["fields"]["nil_check"] = bad_value
        checks.rejects(
            lambda bad=bad: projection.validate_pin_is_a_node(bad),
            f"non-boolean nil_check {bad_value!r}",
            "boolean nil_check",
        )

    bad = copy.deepcopy(ordinary)
    bad["children"].reverse()
    checks.rejects(lambda: projection.validate_pin_is_a_node(bad), "reversed IsA edges", "obj")
    bad = copy.deepcopy(ordinary)
    del bad["children"][0]["node"]["id"]
    checks.rejects(lambda: projection.validate_pin_is_a_node(bad), "incomplete IsA child node")
    bad = copy.deepcopy(ordinary)
    bad["children"][0]["edge"] = "receiver"
    checks.rejects(lambda: projection.validate_pin_is_a_node(bad), "renamed IsA edge")
    bad = copy.deepcopy(ordinary)
    bad["fields"]["extra"] = False
    checks.rejects(lambda: projection.validate_pin_is_a_node(bad), "extra IsA audit field")
    bad = copy.deepcopy(ordinary)
    bad["location"] = None
    checks.rejects(lambda: projection.validate_pin_is_a_node(bad), "IsA without authored location")
    bad = copy.deepcopy(ordinary)
    bad["children"][1]["node"]["location"] = None
    checks.rejects(lambda: projection.validate_pin_is_a_node(bad), "ordinary type target without location")

    nil_wrapper = copy.deepcopy(next(node for node in all_is_a if node["fields"]["nil_check"] is True))
    projection.validate_pin_is_a_node(nil_wrapper)
    for mutation, label in (
        (lambda node: node["children"][1]["node"]["fields"].update(names=["Other"]), "synthetic Nil name"),
        (lambda node: node["children"][1]["node"]["fields"].__setitem__("global", False), "synthetic Nil global flag"),
        (lambda node: node["children"][1]["node"]["fields"].__setitem__("global", 1), "integer synthetic Nil global flag"),
        (lambda node: node["children"][1]["node"].update(location={"byte_offset": 1, "column": 1, "filename": "<source>", "line": 1}), "synthetic Nil location"),
    ):
        bad = copy.deepcopy(nil_wrapper)
        mutation(bad)
        checks.rejects(lambda bad=bad: projection.validate_pin_is_a_node(bad), label, "synthetic global Nil Path")

    ordinary_control = copy.deepcopy(all_controls[0])
    bad = copy.deepcopy(ordinary_control)
    bad["children"].reverse()
    checks.rejects(lambda: projection.validate_pin_is_a_control(bad), "reversed control edges", "cond")
    bad = copy.deepcopy(ordinary_control)
    bad["fields"]["ternary"] = True
    checks.rejects(lambda: projection.validate_pin_is_a_control(bad), "ternary IsA If", "non-ternary")
    bad = copy.deepcopy(ordinary_control)
    bad["fields"]["ternary"] = 0
    checks.rejects(lambda: projection.validate_pin_is_a_control(bad), "bool-like ternary field", "non-ternary")
    bad = copy.deepcopy(ordinary_control)
    bad["fields"]["audit"] = "extra"
    checks.rejects(lambda: projection.validate_pin_is_a_control(bad), "extra If audit field")
    bad = copy.deepcopy(ordinary_control)
    bad["fields"]["else_location"]["byte_offset"] = True
    checks.rejects(lambda: projection.validate_pin_is_a_control(bad), "bool-like else byte offset")
    bad = copy.deepcopy(ordinary_control)
    del bad["fields"]["else_location"]["column"]
    checks.rejects(lambda: projection.validate_pin_is_a_control(bad), "malformed else location")
    bad = copy.deepcopy(ordinary_control)
    bad["fields"]["else_location"]["byte_offset"] = bad["end_location"]["byte_offset"] + 1
    checks.rejects(lambda: projection.validate_pin_is_a_control(bad), "else location outside control")

    # Replace the direct condition with a structurally valid nil-check wrapper;
    # control validation must still reject this separately measured composition.
    bad = copy.deepcopy(ordinary_control)
    condition = bad["children"][0]["node"]
    condition["fields"]["nil_check"] = True
    nil_path = condition["children"][1]["node"]
    nil_path["fields"] = {"global": True, "names": ["Nil"], "visibility": "Public"}
    nil_path["location"] = None
    nil_path["end_location"] = None
    nil_path["name_location"] = None
    nil_path["children"] = []
    checks.rejects(
        lambda: projection.validate_pin_is_a_control(bad),
        "nil-check IsA control condition",
        "ordinary nil_check=false",
    )


def run() -> int:
    checks = Checks()

    args = _selector_args()
    checks.ok(projection.validate_profile_tuple(**args) == "is-a", "exact tuple")
    partial = dict(args)
    partial["unary_not_schema"] = None
    checks.rejects(lambda: projection.validate_profile_tuple(**partial), "partial selector tuple")
    unrelated = dict(args)
    unrelated["selectors"] = dict(args["selectors"], case_schema="case-when-full-ast-v1")
    checks.rejects(lambda: projection.validate_profile_tuple(**unrelated), "unrelated selector composition")
    unknown = dict(args)
    unknown["selectors"] = dict(args["selectors"], future_selector="enabled")
    checks.rejects(lambda: projection.validate_profile_tuple(**unknown), "unknown selector")
    wrong_profile = dict(args, profile="source-span")
    checks.rejects(lambda: projection.validate_profile_tuple(**wrong_profile), "implicit profile")

    for fixture in MEASURED:
        path = FIXTURES / fixture
        raw = projection.load_raw_fixture(path, expected_profile=projection.PROFILE)
        checks.ok(raw["profile"] == "source-span", f"raw lineage {fixture}")
        checks.ok(
            hashlib.sha256(raw["source"].encode("utf-8")).hexdigest() == raw["source_sha256"],
            f"source digest {fixture}",
        )
    _check_pin_ast_helpers(checks)
    for source_name in SIX_METHOD_SOURCES:
        source = (FIXTURES / source_name).read_bytes()
        offsets = []
        cursor = 0
        while True:
            cursor = source.find(b"is_a?", cursor)
            if cursor < 0:
                break
            offsets.append(cursor)
            cursor += len(b"is_a?")
        checks.ok(len(offsets) == 6, f"six measured tokens in {source_name}")
        index = projection.IsAPredicateSourceIndex(source)
        for offset in offsets:
            checks.ok(
                index.authored_is_a_token(offset),
                f"authored token survives earlier qualified path in {source_name}:{offset}",
            )
    raw_path = FIXTURES / MEASURED[0]
    checks.rejects(
        lambda: projection.load_raw_fixture(raw_path, expected_profile="source-span"),
        "missing explicit IsA override",
    )
    with tempfile.TemporaryDirectory(prefix="adamas-is-a-projection-") as temp:
        malformed = json.loads(raw_path.read_text())
        malformed["schema"] = True
        malformed_path = Path(temp) / raw_path.name
        malformed_path.write_text(json.dumps(malformed), encoding="utf-8")
        checks.rejects(
            lambda: projection.load_raw_fixture(malformed_path, expected_profile=projection.PROFILE),
            "bool schema alias",
        )

    for source, receiver in (
        ("value.is_a?(Item)", "value"),
        ("value.is_a? Item", "value"),
        ("value\n .is_a?(Item)", "value"),
        ("value # receiver trivia\n .is_a?(Item)", "value"),
        ("@@registry\nvalue.is_a?(Item)", "value"),
        ("value.is_a?(Ñame)", "value"),
        ("1\nvalue.is_a?(Item)", "value"),
        ("1_u64\nvalue.is_a?(Item)", "value"),
        ("0x01_u8\nvalue.is_a?(Item)", "value"),
    ):
        _validate_text(source, receiver, "Ñame" if "Ñame" in source else "Item")
        checks.count += 1

    _expect_invalid_text(checks, "# value\n.is_a?(Item)", "value", message_part="authored source token")
    _expect_invalid_text(checks, '"value".is_a?(Item)', "value", message_part="authored source token")
    _expect_invalid_text(
        checks,
        "1value.is_a?(Item)",
        "value",
        message_part="authored source token",
    )
    _expect_invalid_text(
        checks,
        "1is_a?(Item)",
        "is_a",
        message_part="authored source token",
    )
    _expect_invalid_text(
        checks,
        "$value.is_a?(Item)",
        "value",
        message_part="authored source token",
    )
    _expect_invalid_text(
        checks,
        ":value.is_a?(Item)",
        "value",
        message_part="authored source token",
    )
    annotation_then_receiver = b"value : Item\nvalue.is_a?(Item)"
    annotation_index = projection.IsAPredicateSourceIndex(annotation_then_receiver)
    checks.ok(
        annotation_index.authored_receiver_start(annotation_then_receiver.rfind(b"value")),
        "ordinary spaced type annotation does not poison a later receiver",
    )
    symbol_index = projection.IsAPredicateSourceIndex(b":symbol")
    checks.ok(
        not symbol_index.authored_receiver_start(len(b":")),
        "lone-colon symbol does not lend its inner identifier as a receiver",
    )
    _expect_invalid_text(
        checks,
        "value.\n# is_a?\n(Item)",
        "value",
        message_part="complete authored is_a? token",
    )
    _expect_invalid_text(checks, "value.is_a?x(Item)", "value", message_part="complete authored is_a? token")
    _expect_invalid_text(
        checks,
        "value.is_a? ItemSuffix",
        "value",
        message_part="identifier prefix",
        type_end_text="Suffix",
    )
    macro = "{{ receiver }} value.is_a?(Item)"
    _expect_invalid_text(checks, macro, "value", message_part="authored source token")

    source = b"value.is_a?(Item)"
    receiver_start = 0
    receiver_end = len(b"value")
    type_start = source.index(b"Item")
    node = _predicate(source.decode("utf-8"), (receiver_start, receiver_end), (type_start, type_start + 4))
    checks.ok(
        projection.validate_is_a_predicate(source, node).type_node["kind"] == "Path",
        "valid payload-free shape",
    )
    bad = json.loads(json.dumps(node))
    bad["children"].append(_node("Path", type_start, type_start + 4, 4))
    checks.rejects(lambda: projection.validate_is_a_predicate(source, bad), "extra child")
    bad = json.loads(json.dumps(node))
    bad["path_is_absolute"] = True
    checks.rejects(lambda: projection.validate_is_a_predicate(source, bad), "forbidden metadata")
    bad = json.loads(json.dumps(node))
    bad["children"][1]["ref"] = True
    checks.rejects(lambda: projection.validate_is_a_predicate(source, bad), "bool child ref")

    print(f"PASS checks={checks.count} raw_fixtures={len(MEASURED)}")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(run())
    except (CheckError, projection.IsAPredicateProjectionError) as error:
        print(f"FAIL {error}")
        raise SystemExit(1)
