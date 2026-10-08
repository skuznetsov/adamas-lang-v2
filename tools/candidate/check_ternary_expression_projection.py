#!/usr/bin/env python3
"""Pure offline shape, selector, Pin-tree, and consumer-route checks."""

from __future__ import annotations

import copy
import importlib.util
import json
from pathlib import Path
import sys
from typing import Any, Callable


ROOT = Path(__file__).resolve().parents[2]
FIXTURES = ROOT / "spec/frontend/fixtures/parser_source_span_full_file"
ROWS = (
    ("ternary_expression_operator_matrix.json", 83, 10),
    ("ternary_expression_is_a_nullable.json", 14, 1),
    ("ternary_expression_receiver_free_inventory_arms.json", 27, 1),
    ("ternary_expression_typed_self_owner.json", 21, 0),
    ("ternary_expression_nominal_inventory_production.json", 28, 1),
    ("ternary_expression_scalar_entries.json", 13, 2),
    ("ternary_expression_nil_question_boundary.json", 20, 2),
)
COMPOSED = {
    "profile": "ternary-expression-full-ast-v1",
    "ternary_expression_schema": "ternary-expression-v1",
    "is_a_predicate_schema": "is-a-predicate-v1",
    "def_field_schema": "call-block-full-ast-v1",
    "ast_field_schema": "generic-types-v2",
    "union_type_schema": "union-type-v1",
    "unary_not_schema": "unary-not-v1",
}


def _load(name: str, path: Path) -> Any:
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"cannot load {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


projection = _load(
    "ternary_expression_projection_offline_check",
    ROOT / "tools/candidate/ternary_expression_projection.py",
)
is_a_projection = _load(
    "is_a_projection_ternary_cli_check",
    ROOT / "tools/candidate/is_a_predicate_projection.py",
)
empty_hash_projection = _load(
    "empty_hash_projection_ternary_cli_check",
    ROOT / "tools/candidate/empty_typed_hash_projection.py",
)
empty_array_projection = _load(
    "empty_array_projection_ternary_cli_check",
    ROOT / "tools/candidate/empty_typed_array_projection.py",
)
normalizer = _load(
    "source_span_pin_normalizer_ternary_offline_check",
    ROOT / "tools/candidate/source_span_pin_normalizer.py",
)
compare_slice = _load(
    "compare_parser_slice_ternary_offline_check",
    ROOT / "tools/candidate/compare_parser_slice.py",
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

    def rejects(
        self,
        action: Callable[[], Any],
        label: str,
        errors: tuple[type[BaseException], ...] = (projection.TernaryProjectionError,),
    ) -> None:
        self.count += 1
        try:
            action()
        except errors:
            return
        except Exception as error:
            raise CheckError(f"{label}: unexpected refusal type {type(error).__name__}: {error}") from error
        raise CheckError(f"{label}: accepted an out-of-scope case")


def _walk_pin(root: dict[str, Any]):
    pending = [root]
    while pending:
        node = pending.pop()
        yield node
        pending.extend(edge["node"] for edge in reversed(node["children"]))


def _candidate_node(
    kind: str,
    start: int,
    end: int,
    ref: int,
    children: list[dict[str, Any]] | None = None,
) -> dict[str, Any]:
    return {
        "ref": ref,
        "kind": kind,
        "span": [start, end],
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": [] if children is None else children,
    }


def _ternary(source: bytes, *, start: int, condition: tuple[int, int],
             true_arm: tuple[int, int], false_arm: tuple[int, int],
             end: int, ref: int = 3) -> dict[str, Any]:
    return _candidate_node(
        "Ternary", start, end, ref,
        [
            _candidate_node("Var", *condition, 0),
            _candidate_node("Var", *true_arm, 1),
            _candidate_node("Var", *false_arm, 2),
        ],
    )


def _selector_args() -> dict[str, Any]:
    return {
        **COMPOSED,
        "selectors": {
            "ternary_expression_schema": projection.SCHEMA,
            "is_a_predicate_schema": projection.IS_A_SCHEMA,
            "def_field_schema": projection.DEF_SCHEMA,
            "ast_field_schema": projection.AST_SCHEMA,
            "union_type_schema": projection.UNION_SCHEMA,
            "unary_not_schema": projection.NOT_SCHEMA,
            "case_schema": None,
        },
    }


def _check_raw_roots(checks: Checks) -> list[dict[str, Any]]:
    loaded = []
    for filename, expected_nodes, expected_ternaries in ROWS:
        raw = projection.load_raw_fixture(FIXTURES / filename, expected_profile=projection.PROFILE)
        source = raw["source"].encode("utf-8")
        ast = raw["pin"]["ast"]
        checks.ok(raw["pin"]["node_count"] == expected_nodes, f"complete Pin count {filename}")
        checks.ok(raw["pin"]["root_kind"] == ast["kind"], f"Pin root identity {filename}")
        ternaries = [node for node in _walk_pin(ast) if node["kind"] == "Crystal::If" and
                     node["fields"].get("ternary") is True]
        checks.ok(len(ternaries) == expected_ternaries, f"complete ternary census {filename}")
        before = copy.deepcopy(ast)
        normalizer.SourceSpanProjector.validate_pin_def_field_schema(
            ast, projection.DEF_SCHEMA,
        )
        normalizer.SourceSpanProjector.validate_pin_ast_field_schema(
            ast,
            projection.AST_SCHEMA,
            is_a_predicate_schema=projection.IS_A_SCHEMA,
            unary_not_schema=projection.NOT_SCHEMA,
            ternary_expression_schema=projection.SCHEMA,
            source_length=len(source),
        )
        checks.ok(ast == before, f"full raw Pin tree remains unchanged {filename}")
        if filename == "ternary_expression_scalar_entries.json":
            checks.ok(raw["pin"]["root_kind"] == "Crystal::Expressions", "row49 retains its full Expressions root")
            checks.ok(
                [edge["node"]["kind"] for edge in ast["children"]] == ["Crystal::If", "Crystal::Def"],
                "row49 retains top-level ternary plus typed free FunctionDef",
            )
            first = ternaries[0]
            number_spans = [
                (edge["node"]["location"]["byte_offset"], edge["node"]["end_location"]["byte_offset"])
                for edge in first["children"][1:]
            ]
            checks.ok(number_spans == [(7, 7), (11, 11)], "Pin-inclusive one-byte literal spans are admitted")
        loaded.append(raw)
    return loaded


def _check_selector_routes(checks: Checks) -> None:
    checks.ok(
        projection.validate_profile_tuple(**_selector_args()) == "ternary-expression",
        "explicit composed profile tuple admits known unrelated None selectors",
    )
    projector = normalizer.SourceSpanProjector(
        b"x ? y : z",
        profile=projection.PROFILE,
        **{key: value for key, value in COMPOSED.items() if key != "profile"},
    )
    checks.ok(
        projector._is_a_predicate_route == "ternary-expression" and projector.profile == projection.PROFILE,
        "actual normalizer constructor selects the composed profile",
    )
    checks.rejects(
        lambda: projection.validate_profile_tuple(
            **{**_selector_args(), "selectors": {**_selector_args()["selectors"], "unknown_selector": None}},
        ),
        "unknown None selector rejected",
    )
    checks.rejects(
        lambda: projection.validate_profile_tuple(
            **{**_selector_args(), "selectors": {**_selector_args()["selectors"], "case_schema": "case-v1"}},
        ),
        "known unrelated non-None selector rejected",
    )
    checks.rejects(
        lambda: normalizer.SourceSpanProjector(
            b"x ? y : z",
            **{key: value for key, value in COMPOSED.items() if key != "profile"},
            case_schema="case-v1",
        ),
        "actual normalizer constructor rejects unrelated active selector",
        (normalizer.ProjectionError,),
    )


def _check_candidate_shapes(checks: Checks) -> None:
    source = b"x ? y : z"
    node = _ternary(source, start=0, condition=(0, 1), true_arm=(4, 5), false_arm=(8, 9), end=9)
    shape = projection.validate_ternary_node(source, node)
    checks.ok((shape.start, shape.end) == (0, 9), "simple ternary exact span and ordered refs")

    commented = b"x # hidden ?\n ? y : z"
    commented_node = _ternary(
        commented, start=0, condition=(0, 1),
        true_arm=(commented.index(b"y"), commented.index(b"y") + 1),
        false_arm=(commented.index(b"z"), commented.index(b"z") + 1),
        end=len(commented),
    )
    projection.validate_ternary_node(commented, commented_node)
    checks.ok(True, "complete comment trivia does not steal the authored delimiter")

    nested_source = b"x ? y : z ? a : b"
    z = nested_source.index(b"z")
    a = nested_source.index(b"a")
    b = nested_source.index(b"b")
    nested = _candidate_node(
        "Ternary", z, len(nested_source), 6,
        [
            _candidate_node("Var", z, z + 1, 7),
            _candidate_node("Var", a, a + 1, 8),
            _candidate_node("Var", b, b + 1, 9),
        ],
    )
    outer = _candidate_node(
        "Ternary", 0, len(nested_source), 3,
        [
            _candidate_node("Var", 0, 1, 4),
            _candidate_node("Var", 4, 5, 5),
            nested,
        ],
    )
    projection.validate_ternary_node(nested_source, outer)
    projection.validate_ternary_node(nested_source, nested)
    checks.ok(True, "nested false-arm association remains recursively source-owned")

    malformed = copy.deepcopy(node)
    malformed["children"].reverse()
    checks.rejects(lambda: projection.validate_ternary_node(source, malformed), "wrong child association/order rejected")

    malformed = copy.deepcopy(node)
    malformed["children"][2] = copy.deepcopy(malformed["children"][1])
    checks.rejects(lambda: projection.validate_ternary_node(source, malformed), "duplicate NodeRef identity rejected")

    malformed = copy.deepcopy(node)
    malformed["is_struct"] = 0
    checks.rejects(lambda: projection.validate_ternary_node(source, malformed), "candidate bool field cannot be int")

    malformed = copy.deepcopy(node)
    malformed["name"] = "if"
    checks.rejects(lambda: projection.validate_ternary_node(source, malformed), "extra candidate payload rejected")

    malformed = copy.deepcopy(node)
    del malformed["is_abstract"]
    checks.rejects(lambda: projection.validate_ternary_node(source, malformed), "missing candidate payload/base field rejected")

    malformed = copy.deepcopy(node)
    malformed["span"][0] = 1
    checks.rejects(lambda: projection.validate_ternary_node(source, malformed), "shifted parent start rejected")

    malformed = copy.deepcopy(node)
    malformed["children"][2]["span"][1] = 8
    checks.rejects(lambda: projection.validate_ternary_node(source, malformed), "clipped false-arm span rejected")

    wrong_delimiter_source = b"x ; y : z"
    wrong_delimiter = _ternary(
        wrong_delimiter_source, start=0, condition=(0, 1), true_arm=(4, 5), false_arm=(8, 9), end=9,
    )
    checks.rejects(
        lambda: projection.validate_ternary_node(wrong_delimiter_source, wrong_delimiter),
        "wrong delimiter rejected",
    )

    borrowed_source = b"x # ?\n y : z"
    borrowed = _ternary(
        borrowed_source, start=0, condition=(0, 1),
        true_arm=(borrowed_source.index(b"y"), borrowed_source.index(b"y") + 1),
        false_arm=(borrowed_source.index(b"z"), borrowed_source.index(b"z") + 1),
        end=len(borrowed_source),
    )
    checks.rejects(
        lambda: projection.validate_ternary_node(borrowed_source, borrowed),
        "commented-out question mark cannot be borrowed",
    )

    string_source = b'x "?" y : z'
    string_node = _ternary(
        string_source, start=0, condition=(0, 1),
        true_arm=(string_source.index(b"y"), string_source.index(b"y") + 1),
        false_arm=(string_source.index(b"z"), string_source.index(b"z") + 1),
        end=len(string_source),
    )
    checks.rejects(
        lambda: projection.validate_ternary_node(string_source, string_node),
        "string delimiter cannot be borrowed",
    )


def _check_pin_mutations(checks: Checks, loaded: list[dict[str, Any]]) -> None:
    scalar = next(raw for raw in loaded if raw["pin"]["root_kind"] == "Crystal::Expressions")
    scalar_ternary = next(
        node for node in _walk_pin(scalar["pin"]["ast"])
        if node["kind"] == "Crystal::If" and node["fields"].get("ternary") is True
    )
    source_length = len(scalar["source"].encode("utf-8"))
    projection.validate_pin_ternary_node(scalar_ternary, source_length)

    for value in (1, 0, "true", None):
        bad = copy.deepcopy(scalar_ternary)
        bad["fields"]["ternary"] = value
        checks.rejects(
            lambda bad=bad: projection.validate_pin_ternary_node(bad, source_length),
            f"Pin ternary field preserves Boolean type ({value!r})",
        )

    bad = copy.deepcopy(scalar_ternary)
    bad["fields"]["audit"] = False
    checks.rejects(lambda: projection.validate_pin_ternary_node(bad, source_length), "extra Pin ternary payload rejected")

    bad = copy.deepcopy(scalar_ternary)
    del bad["fields"]["else_location"]
    checks.rejects(lambda: projection.validate_pin_ternary_node(bad, source_length), "missing Pin ternary field rejected")

    bad = copy.deepcopy(scalar_ternary)
    bad["children"][1], bad["children"][2] = bad["children"][2], bad["children"][1]
    checks.rejects(lambda: projection.validate_pin_ternary_node(bad, source_length), "Pin edge association/order mutation rejected")

    bad = copy.deepcopy(scalar_ternary)
    bad["location"]["byte_offset"] += 1
    checks.rejects(lambda: projection.validate_pin_ternary_node(bad, source_length), "shifted Pin ternary location rejected")

    bad = copy.deepcopy(scalar_ternary)
    bad["children"][2]["node"]["end_location"]["byte_offset"] -= 1
    checks.rejects(lambda: projection.validate_pin_ternary_node(bad, source_length), "clipped Pin false-arm location rejected")

    operator = next(raw for raw in loaded if raw["pin"]["root_kind"] == "Crystal::ClassDef")
    outer = next(
        node for node in _walk_pin(operator["pin"]["ast"])
        if node["kind"] == "Crystal::If" and node["fields"].get("ternary") is True
        and node["children"][2]["node"]["kind"] == "Crystal::If"
    )
    bad = copy.deepcopy(outer)
    bad["children"][1]["node"], bad["children"][2]["node"] = (
        bad["children"][2]["node"], bad["children"][1]["node"],
    )
    checks.rejects(
        lambda: projection.validate_pin_ternary_node(bad, len(operator["source"].encode("utf-8"))),
        "wrong nested false-arm association rejected by ordered source spans",
    )
    difference = normalizer.first_difference(outer, bad)
    checks.ok(difference is not None and ".children" in difference, "complete-AST comparison exposes wrong association mutation")

    full_bad = copy.deepcopy(scalar["pin"]["ast"])
    full_bad["id"] = True
    checks.rejects(
        lambda: projection.validate_pin_ternary_tree(full_bad, source_length),
        "Pin id identity cannot be bool-like integer",
    )


def _check_legacy_preservation(checks: Checks) -> None:
    raw = json.loads((FIXTURES / "is_a_expression_slots.json").read_bytes())
    ast = raw["pin"]["ast"]
    before = copy.deepcopy(ast)
    ordinary_ifs = [
        node for node in _walk_pin(ast)
        if node["kind"] == "Crystal::If" and node["fields"].get("ternary") is False
    ]
    is_a_nodes = [node for node in _walk_pin(ast) if node["kind"] == "Crystal::IsA"]
    checks.ok(len(ordinary_ifs) == 1, "legacy ordinary If ternary=false remains in the IsA fixture")
    checks.ok(len(is_a_nodes) == 6, "legacy IsA metadata census retained")
    normalizer.SourceSpanProjector.validate_pin_ast_field_schema(
        ast,
        projection.AST_SCHEMA,
        is_a_predicate_schema=projection.IS_A_SCHEMA,
        unary_not_schema=projection.NOT_SCHEMA,
        source_length=len(raw["source"].encode("utf-8")),
    )
    checks.ok(ast == before, "legacy If and IsA fields survive generic AST validation unchanged")
    checks.ok(
        all(type(node["fields"]["nil_check"]) is bool for node in is_a_nodes),
        "legacy IsA nil_check remains an exact Boolean, not an integer",
    )


def _check_number_literal_schema(checks: Checks, loaded: list[dict[str, Any]]) -> None:
    """Compare real projector output with immutable Pin numeric fields."""
    operator = next(raw for raw in loaded if raw["pin"]["root_kind"] == "Crystal::ClassDef")
    pin_number = next(node for node in _walk_pin(operator["pin"]["ast"])
                      if node["kind"] == "Crystal::NumberLiteral")
    source = operator["source"].encode("utf-8")
    start = pin_number["location"]["byte_offset"]
    end = pin_number["end_location"]["byte_offset"] + 1  # Pin spans are inclusive.
    spelling = source[start:end].decode("utf-8")
    candidate_number = _candidate_node("NumberLiteral", start, end, 0)
    candidate_number["value"] = spelling
    candidate_number["integer_literal"] = {
        "kind": "Decimal",
        "raw_spelling": spelling,
        "value": int(spelling),
    }

    projector = normalizer.SourceSpanProjector(
        source,
        profile=projection.PROFILE,
        **{key: value for key, value in COMPOSED.items() if key != "profile"},
    )
    projected = projector.emit(candidate_number, context="expression")
    difference = normalizer.first_difference(projected.node["fields"], pin_number["fields"])
    checks.ok(
        difference is None,
        "composed ternary projector preserves authentic i32 NumberLiteral fields: "
        f"{difference}",
    )

    # The union-only route deliberately retains its separately measured `kind`
    # field. The ternary fix must not rewrite that existing schema.
    union_projector = normalizer.SourceSpanProjector(
        source,
        def_field_schema="shared-types-v1",
        ast_field_schema="generic-types-v2",
        union_type_schema=projection.UNION_SCHEMA,
    )
    union_number = union_projector.emit(candidate_number, context="expression")
    checks.ok(
        union_number.node["fields"] == {"kind": "i32", "value": spelling},
        "union-only NumberLiteral continues to use its measured kind field",
    )

    wrong_value = copy.deepcopy(projected.node["fields"])
    wrong_value["value"] = int(wrong_value["value"])
    checks.ok(
        normalizer.first_difference(wrong_value, pin_number["fields"]) is not None,
        "NumberLiteral comparison distinguishes string value from integer value",
    )


def _check_composed_call_schema(checks: Checks, loaded: list[dict[str, Any]]) -> None:
    """Audit every captured Call field schema through the real projector."""
    def pin_span(node: dict[str, Any]) -> tuple[int, int]:
        start = node["location"]["byte_offset"]
        end_location = node.get("end_location")
        if not isinstance(end_location, dict):
            return start, start
        return start, end_location["byte_offset"] + 1  # Pin spans are inclusive.

    def candidate_child(node: dict[str, Any], source: bytes, ref: int) -> dict[str, Any]:
        start, end = pin_span(node)
        kind = node["kind"]
        if kind == "Crystal::Var":
            candidate = _candidate_node("Var", start, end, ref)
            candidate["name"] = node["fields"]["name"]
            return candidate
        if kind == "Crystal::NilLiteral":
            return _candidate_node("NilLiteral", start, end, ref)
        if kind == "Crystal::NumberLiteral":
            spelling = source[start:end].decode("utf-8")
            value = int(spelling)
            candidate = _candidate_node("NumberLiteral", start, end, ref)
            candidate["value"] = spelling
            candidate["integer_literal"] = {
                "kind": "Decimal", "raw_spelling": spelling, "value": value,
            }
            return candidate
        raise CheckError(f"captured Call child kind is outside the offline audit: {kind}")

    projected_calls = 0
    for raw_fixture in loaded:
        source = raw_fixture["source"].encode("utf-8")
        calls = [node for node in _walk_pin(raw_fixture["pin"]["ast"])
                 if node["kind"] == "Crystal::Call"]
        for pin_call in calls:
            fields = pin_call["fields"]
            name = fields["name"]
            has_receiver = fields["has_obj"]
            operator_names = {"+", "-", "*", "/", "%", "**", "==", "!=", "<", "<=", ">", ">=", "==="}
            call_form = (
                "Operator" if has_receiver and name in operator_names else
                "Receiver" if has_receiver else
                "ParenthesizedDirect" if fields["has_parentheses"] else "Implicit"
            )
            start, end = pin_span(pin_call)
            children = [
                candidate_child(edge["node"], source, index + 1)
                for index, edge in enumerate(pin_call["children"])
            ]
            candidate = _candidate_node("Call", start, end, 0, children)
            candidate.update({"name": name, "call_form": call_form})
            if call_form != "Operator":
                name_location = pin_call.get("name_location")
                if not isinstance(name_location, dict):
                    raise CheckError(f"captured Call {name!r} has no name location")
                name_start = name_location["byte_offset"]
                candidate["name_span"] = [name_start, name_start + len(name.encode("utf-8"))]

            projector = normalizer.SourceSpanProjector(
                source,
                profile=projection.PROFILE,
                **{key: value for key, value in COMPOSED.items() if key != "profile"},
            )
            projected = projector.emit(candidate, context="expression")
            difference = normalizer.first_difference(projected.node["fields"], fields)
            checks.ok(
                difference is None,
                f"composed ternary Call {name!r} preserves frozen Pin fields: {difference}",
            )
            expected_name_size = len(name.encode("utf-8")) - int(name.endswith(("=", "@")))
            checks.ok(
                type(fields.get("name_size")) is int and fields["name_size"] == expected_name_size,
                f"captured Pin Call {name!r} has its exact integer name_size",
            )
            projected_calls += 1

            if raw_fixture["pin"]["root_kind"] == "Crystal::ClassDef" and name == ">":
                union_only = normalizer.SourceSpanProjector(
                    source,
                    def_field_schema="shared-types-v1",
                    ast_field_schema="generic-types-v2",
                    union_type_schema=projection.UNION_SCHEMA,
                )
                legacy_union_fields = union_only.emit(candidate, context="expression").node["fields"]
                expected_legacy_union_fields = {
                    key: value for key, value in fields.items() if key != "name_size"
                }
                checks.ok(
                    legacy_union_fields == expected_legacy_union_fields,
                    "union-only Call retains its measured no-name_size field schema",
                )

    checks.ok(projected_calls == 6, f"all six captured Call schemas audited ({projected_calls})")


def _check_composed_is_a_nullable_type(checks: Checks) -> None:
    """Exercise the measured nullable IsA target through the composed projector."""
    raw_fixture = json.loads((FIXTURES / "ternary_expression_is_a_nullable.json").read_bytes())

    pin_is_a = next(
        node for node in _walk_pin(raw_fixture["pin"]["ast"])
        if node["kind"] == "Crystal::IsA"
    )
    pin_target = pin_is_a["children"][1]["node"]
    checks.ok(
        pin_target["kind"] == "Crystal::Union"
        and pin_target["fields"] == {"parens": False, "singleton": False}
        and [edge["node"]["fields"].get("names") for edge in pin_target["children"]]
        == [["Item"], ["Nil"]],
        "row44 Pin IsA target is the complete Item? Union schema",
    )

    source = raw_fixture["source"].encode("utf-8")
    item = pin_target["children"][0]["node"]
    start = item["location"]["byte_offset"]
    item_end = item["end_location"]["byte_offset"] + 1  # Pin spans are inclusive.
    nilable_end = pin_target["end_location"]["byte_offset"] + 1
    item_name = item["fields"]["names"][0]
    def candidate_nilable() -> dict[str, Any]:
        path_segment = _candidate_node("PathSegment", start, item_end, 0)
        path_segment["name"] = item_name
        path = _candidate_node("Path", start, item_end, 1, [path_segment])
        return _candidate_node("NilableType", start, nilable_end, 2, [path])

    def composed_projector() -> Any:
        return normalizer.SourceSpanProjector(
            source,
            profile=projection.PROFILE,
            **{key: value for key, value in COMPOSED.items() if key != "profile"},
        )

    def legacy_projector() -> Any:
        return normalizer.SourceSpanProjector(
            source,
            profile=is_a_projection.PROFILE,
            is_a_predicate_schema=is_a_projection.SCHEMA,
            def_field_schema=is_a_projection.DEF_SCHEMA,
            ast_field_schema=is_a_projection.AST_SCHEMA,
            union_type_schema=is_a_projection.UNION_SCHEMA,
            unary_not_schema=is_a_projection.NOT_SCHEMA,
        )

    projector = composed_projector()
    nilable = candidate_nilable()
    projected = projector.emit(nilable, context="is-a-type")

    def without_ids(node: dict[str, Any]) -> dict[str, Any]:
        result = copy.deepcopy(node)
        result.pop("id", None)
        for edge in result["children"]:
            edge["node"] = without_ids(edge["node"])
        return result

    difference = normalizer.first_difference(without_ids(projected.node), without_ids(pin_target))
    checks.ok(
        difference is None,
        "composed NilableType projection preserves the complete frozen row44 IsA target: "
        f"{difference}",
    )

    legacy = legacy_projector().emit(candidate_nilable(), context="is-a-type")
    checks.ok(
        normalizer.first_difference(without_ids(legacy.node), without_ids(pin_target)) is None,
        "legacy IsA route retains its complete nullable target projection",
    )
    checks.ok(
        not projector._is_a_type_context("expression"),
        "composed nullable type admission remains limited to the IsA target context",
    )

    wrong_route = composed_projector()
    wrong_route._is_a_predicate_route = "is-a"
    checks.ok(
        not wrong_route._is_a_type_context("is-a-type"),
        "ternary profile cannot borrow the legacy IsA route discriminator",
    )

    malformed = candidate_nilable()
    malformed["name"] = "Item"
    checks.rejects(
        lambda: composed_projector().emit(malformed, context="is-a-type"),
        "composed NilableType still rejects unrelated metadata",
        (normalizer.ProjectionError,),
    )

    malformed = candidate_nilable()
    malformed["span"][0] += 1
    checks.rejects(
        lambda: composed_projector().emit(malformed, context="is-a-type"),
        "composed NilableType still rejects shifted source geometry",
        (normalizer.ProjectionError,),
    )

    malformed = candidate_nilable()
    malformed["children"][0]["kind"] = "GenericType"
    checks.rejects(
        lambda: composed_projector().emit(malformed, context="is-a-type"),
        "composed NilableType retains its simple Path child restriction",
        (normalizer.ProjectionError,),
    )


def _check_field_selector_census(checks: Checks, loaded: list[dict[str, Any]]) -> tuple[int, int]:
    """Cross-check selector-sensitive fields and aggregate counts in all roots."""
    expected_fields = {
        "Crystal::Call": {
            "args_in_brackets", "expansion", "global", "has_block", "has_block_arg",
            "has_doc", "has_named_args", "has_obj", "has_parentheses", "name", "name_size", "visibility",
        },
        "Crystal::ClassDef": {"abstract", "has_doc", "splat_index", "struct", "type_vars", "visibility"},
        "Crystal::Def": {
            "abstract", "assigns_special_var", "block_arity", "calls_initialize", "calls_previous_def",
            "calls_super", "has_doc", "has_free_vars", "has_receiver", "macro_def", "name", "splat_index",
            "uses_block_arg", "visibility",
        },
        "Crystal::If": {"else_location", "ternary"},
        "Crystal::IsA": {"nil_check"},
        "Crystal::ModuleDef": {"has_doc", "splat_index", "type_vars", "visibility"},
        "Crystal::NumberLiteral": {"number_kind", "value"},
        "Crystal::Union": {"parens", "singleton"},
    }
    counts: dict[str, int] = {}
    ternary_count = 0
    node_count = 0
    for raw_fixture in loaded:
        for node in _walk_pin(raw_fixture["pin"]["ast"]):
            node_count += 1
            kind = node["kind"]
            counts[kind] = counts.get(kind, 0) + 1
            if kind in expected_fields:
                checks.ok(
                    set(node["fields"]) == expected_fields[kind],
                    f"captured {kind} fields match the selected composed schema",
                )
            fields = node["fields"]
            if kind == "Crystal::If" and fields.get("ternary") is True:
                ternary_count += 1
                checks.ok(fields.get("else_location") is None, "ternary Pin else_location remains null")
            if kind == "Crystal::IsA":
                checks.ok(type(fields.get("nil_check")) is bool, "Pin IsA nil_check remains Boolean")
            if kind == "Crystal::NumberLiteral":
                checks.ok(
                    fields.get("number_kind") == "i32" and type(fields.get("value")) is str,
                    "composed generic AST NumberLiteral retains number_kind and string value",
                )
            if kind == "Crystal::Union":
                checks.ok(
                    fields.get("parens") is False and fields.get("singleton") is False,
                    "union-type-v1 captured Union flags remain exact Booleans",
                )
    checks.ok(node_count == 206, f"seven complete captured roots contain 206 Pin nodes ({node_count})")
    checks.ok(ternary_count == 17, f"seven complete captured roots contain 17 ternary If nodes ({ternary_count})")
    checks.ok(counts.get("Crystal::Not", 0) == 0, "unary-not selector has no Not node in this capture set")
    return node_count, ternary_count


def _check_foreign_self_owner(checks: Checks) -> None:
    source = b"def self.pick(flag : Bool) : Int32\n  flag.is_a?(Bool) ? 1 : 2\nend\n"
    start = source.index(b"flag.is_a?(Bool)")
    predicate_end = start + len(b"flag.is_a?(Bool)")
    true_start = source.index(b"1", predicate_end)
    false_start = source.index(b"2", true_start + 1)
    ternary = _candidate_node(
        "Ternary", start, false_start + 1, 6,
        [
            _candidate_node("IsAPredicate", start, predicate_end, 7),
            _candidate_node("NumberLiteral", true_start, true_start + 1, 8),
            _candidate_node("NumberLiteral", false_start, false_start + 1, 9),
        ],
    )
    receiver_start = source.index(b"self")
    signature_start = source.index(b"(", receiver_start)
    signature_end = source.index(b"\n", signature_start)
    body_start = source.index(b"  flag", signature_end)
    body_end = source.index(b"\nend", body_start)
    end_start = source.index(b"end", body_end)
    self_receiver = _candidate_node("MethodSelfReceiver", receiver_start, receiver_start + 4, 3)
    self_receiver["value"] = "self"
    signature = _candidate_node("MethodSignature", signature_start, signature_end, 4)
    body = _candidate_node("MethodBody", body_start, body_end, 5, [ternary])
    method = _candidate_node("MethodDef", 0, end_start + 3, 2, [self_receiver, signature, body])
    method["end_span"] = [end_start, end_start + 3]
    root = _candidate_node("Expressions", 0, len(source) - 1, 1, [method])
    projector = normalizer.SourceSpanProjector(
        source,
        profile=projection.PROFILE,
        **{key: value for key, value in COMPOSED.items() if key != "profile"},
    )
    plan = projection.build_direct_self_is_a_owner_plan(projector, root)
    checks.ok(plan.requires_direct_self_owner(ternary["children"][0], start, predicate_end), "self-method IsA requires a direct owner")
    checks.ok(not plan.authenticates(source, root, ternary["children"][0]), "top-level foreign self method receives no IsA owner grant")


def _row47_private_self_owner_tree(raw: dict[str, Any]) -> tuple[bytes, dict[str, Any], dict[str, Any], dict[str, Any]]:
    """Build a minimal candidate tree from row47's immutable Pin source geometry."""
    source = raw["source"].encode("utf-8")

    def edge(node: dict[str, Any], name: str) -> dict[str, Any]:
        for item in node["children"]:
            if item["edge"] == name:
                return item["node"]
        raise CheckError(f"row47 Pin tree has no {name} edge under {node['kind']}")

    def span(node: dict[str, Any]) -> tuple[int, int]:
        start = node["location"]["byte_offset"]
        end = node["end_location"]["byte_offset"] + 1
        return start, end

    pin_module = raw["pin"]["ast"]
    pin_module_path = edge(pin_module, "name")
    pin_visibility = edge(pin_module, "body")
    pin_class = edge(pin_visibility, "exp")
    pin_class_path = edge(pin_class, "name")
    pin_method = edge(pin_class, "body")
    pin_receiver = edge(pin_method, "receiver")
    pin_argument = next(item["node"] for item in pin_method["children"] if item["edge"].startswith("args"))
    pin_argument_path = edge(pin_argument, "restriction")
    pin_result = edge(pin_method, "return_type")
    pin_result_path = next(
        item["node"] for item in pin_result["children"]
        if item["node"]["kind"] == "Crystal::Path" and item["node"]["fields"].get("global") is False
    )
    pin_expressions = edge(pin_method, "body")
    pin_assignment = edge(pin_expressions, "expressions[0]")
    pin_if = edge(pin_expressions, "expressions[1]")
    pin_is_a = edge(pin_if, "cond")
    pin_true = edge(pin_if, "then")
    pin_false = edge(pin_if, "else")

    next_ref = 0

    def candidate(kind: str, pin_node: dict[str, Any], children: list[dict[str, Any]] | None = None, **fields: Any) -> dict[str, Any]:
        nonlocal next_ref
        start, end = span(pin_node)
        node = _candidate_node(kind, start, end, next_ref, children)
        next_ref += 1
        node.update(fields)
        return node

    def path(pin_path: dict[str, Any]) -> dict[str, Any]:
        nonlocal next_ref
        path_start, path_end = span(pin_path)
        names = pin_path["fields"].get("names")
        if not isinstance(names, list) or not names or any(not isinstance(name, str) or not name for name in names):
            raise CheckError("row47 Pin Path has no ordered names")
        segments = []
        cursor = path_start
        for name in names:
            encoded = name.encode("utf-8")
            segment_start = source.find(encoded, cursor, path_end)
            if segment_start < 0:
                raise CheckError("row47 Pin Path name has no matching source segment")
            segment_end = segment_start + len(encoded)
            segment = _candidate_node("PathSegment", segment_start, segment_end, next_ref + len(segments))
            segment["name"] = name
            segments.append(segment)
            cursor = segment_end
        if segments[0]["span"][0] != path_start or segments[-1]["span"][1] != path_end:
            raise CheckError("row47 Pin Path span does not match its ordered source names")
        next_ref += len(segments)
        return candidate("Path", pin_path, segments)

    module_path = path(pin_module_path)
    class_path = path(pin_class_path)
    parameter_path = path(pin_argument_path)
    result_path = path(pin_result_path)

    pin_start, pin_end = span(pin_method)
    name = pin_method["fields"]["name"]
    name_start = source.index(name.encode("utf-8"), pin_start)
    name_end = name_start + len(name.encode("utf-8"))
    parameter_name = pin_argument["fields"]["name"].encode("utf-8")
    parameter_start = source.index(parameter_name, name_end)
    parameter_name_end = parameter_start + len(parameter_name)
    parameter_end = span(pin_argument_path)[1]
    result_start, result_end = span(pin_result)
    signature = _candidate_node(
        "MethodSignature", name_end, result_end, next_ref,
        [
            _candidate_node(
                "MethodParameter", parameter_start, parameter_end, next_ref + 1,
                [parameter_path],
            ) | {"name": "result", "name_span": [parameter_start, parameter_name_end]},
            _candidate_node(
                "NilableType", result_start, result_end, next_ref + 2, [result_path],
            ),
        ],
    )
    next_ref += 3

    receiver = candidate("MethodSelfReceiver", pin_receiver, value="self")
    pin_body_span = span(pin_expressions)
    assignment = candidate("Assign", pin_assignment)
    condition = candidate("IsAPredicate", pin_is_a)
    true_arm = candidate("Call", pin_true)
    false_arm = candidate("NilLiteral", pin_false)
    ternary = candidate("Ternary", pin_if, [condition, true_arm, false_arm])
    expressions = _candidate_node("Expressions", *pin_body_span, next_ref, [assignment, ternary])
    next_ref += 1
    method_body = _candidate_node("MethodBody", *pin_body_span, next_ref, [expressions])
    next_ref += 1
    method = _candidate_node(
        "MethodDef", pin_start, pin_end, next_ref,
        [receiver, signature, method_body],
    )
    method.update({"name": name, "name_span": [name_start, name_end], "end_span": [pin_end - 3, pin_end]})
    next_ref += 1

    class_body = _candidate_node("NominalBody", pin_start, pin_end, next_ref, [method])
    next_ref += 1
    pin_class_span = span(pin_class)
    class_node = _candidate_node(
        "ClassDef", *pin_class_span, next_ref, [class_path, class_body],
    )
    class_node["end_span"] = [pin_class_span[1] - 3, pin_class_span[1]]
    next_ref += 1

    pin_visibility_span = span(pin_visibility)
    wrapper = _candidate_node(
        "VisibilityModifier", *pin_visibility_span, next_ref, [class_node],
    )
    wrapper["visibility"] = "Private"
    next_ref += 1
    outer_body = _candidate_node("NominalBody", *pin_visibility_span, next_ref, [wrapper])
    next_ref += 1

    pin_module_span = span(pin_module)
    root = _candidate_node("ModuleDef", *pin_module_span, next_ref, [module_path, outer_body])
    root["end_span"] = [pin_module_span[1] - 3, pin_module_span[1]]
    return source, root, wrapper, condition


def _check_direct_self_private_class_owner(checks: Checks, loaded: list[dict[str, Any]]) -> None:
    raw = loaded[4]
    source, root, wrapper, predicate = _row47_private_self_owner_tree(raw)
    checks.ok(
        raw["source_sha256"] == "38b259c523f0406863273a925997331bcdd4f3351526ab89584d9560278025c1",
        "owner regression uses the frozen row47 source bytes",
    )
    projector = normalizer.SourceSpanProjector(
        source,
        profile=projection.PROFILE,
        **{key: value for key, value in COMPOSED.items() if key != "profile"},
    )

    def plan_for(tree: dict[str, Any], selected_source: bytes = source):
        selected_projector = normalizer.SourceSpanProjector(
            selected_source,
            profile=projection.PROFILE,
            **{key: value for key, value in COMPOSED.items() if key != "profile"},
        )
        return projection.build_direct_self_is_a_owner_plan(selected_projector, tree)

    spare_ref = max(node["ref"] for node in _walk_candidate(root)) + 1

    plan = projection.build_direct_self_is_a_owner_plan(projector, root)
    predicate_start, predicate_end = predicate["span"]
    checks.ok(
        plan.requires_direct_self_owner(predicate, predicate_start, predicate_end),
        "row47 predicate is inside the authored direct self method",
    )
    checks.ok(
        plan.authenticates(source, root, predicate),
        "row47 Private ClassDef wrapper preserves the direct-self IsA owner route",
    )

    checks.ok(
        not plan.authenticates(bytes(bytearray(source)), root, predicate),
        "owner grant is bound to the exact SourceRevision object",
    )
    copied_root = copy.deepcopy(root)
    copied_predicate = copy.deepcopy(predicate)
    checks.ok(not plan.authenticates(source, copied_root, predicate), "owner grant is bound to the exact root object")
    checks.ok(not plan.authenticates(source, root, copied_predicate), "owner grant is bound to the exact IsA node object")

    def rejects_tree(tree: dict[str, Any], label: str) -> None:
        candidate_plan = plan_for(tree)
        candidate_predicate = next(
            node for node in _walk_candidate(tree)
            if node["kind"] == "IsAPredicate" and node["span"] == predicate["span"]
        )
        checks.ok(
            not candidate_plan.authenticates(source, tree, candidate_predicate),
            label,
        )

    bad_visibility = copy.deepcopy(root)
    bad_visibility_wrapper = next(node for node in _walk_candidate(bad_visibility) if node["kind"] == "VisibilityModifier")
    bad_visibility_wrapper["visibility"] = "Protected"
    rejects_tree(bad_visibility, "Protected does not inherit the Private class-owner grant")

    public_visibility = copy.deepcopy(root)
    public_wrapper = next(node for node in _walk_candidate(public_visibility) if node["kind"] == "VisibilityModifier")
    public_wrapper["visibility"] = "Public"
    rejects_tree(public_visibility, "Public wrapper does not inherit the Private class-owner grant")

    unrelated_kind = copy.deepcopy(root)
    kind_wrapper = next(node for node in _walk_candidate(unrelated_kind) if node["kind"] == "VisibilityModifier")
    kind_wrapper["kind"] = "ModuleDef"
    rejects_tree(unrelated_kind, "ModuleDef wrapper is outside the nested Private ClassDef corridor")

    extra_child = copy.deepcopy(root)
    extra_wrapper = next(node for node in _walk_candidate(extra_child) if node["kind"] == "VisibilityModifier")
    extra_wrapper["children"].append(_candidate_node("Path", *extra_wrapper["span"], spare_ref + 100))
    rejects_tree(extra_child, "visibility wrapper with an extra child is rejected")

    unrelated_flags = copy.deepcopy(root)
    flag_wrapper = next(node for node in _walk_candidate(unrelated_flags) if node["kind"] == "VisibilityModifier")
    flag_wrapper["is_struct"] = True
    rejects_tree(unrelated_flags, "visibility wrapper with unrelated declaration flags is rejected")

    bad_keyword = copy.deepcopy(root)
    keyword_wrapper = next(node for node in _walk_candidate(bad_keyword) if node["kind"] == "VisibilityModifier")
    keyword_wrapper["span"][0] += 1
    rejects_tree(bad_keyword, "wrapper must begin at the authored private keyword")

    bad_gap_source = bytearray(source)
    gap_offset = wrapper["span"][0] + len(b"private")
    bad_gap_source[gap_offset] = ord("\n")
    bad_gap_bytes = bytes(bad_gap_source)
    bad_gap_plan = plan_for(root, bad_gap_bytes)
    checks.ok(
        not bad_gap_plan.authenticates(bad_gap_bytes, root, predicate),
        "visibility-to-class gap must be nonempty horizontal trivia",
    )

    bad_end = copy.deepcopy(root)
    end_wrapper = next(node for node in _walk_candidate(bad_end) if node["kind"] == "VisibilityModifier")
    end_wrapper["span"][1] -= 1
    rejects_tree(bad_end, "visibility wrapper must end with the exact ClassDef span")

    reparented = copy.deepcopy(root)
    reparented_wrapper = next(node for node in _walk_candidate(reparented) if node["kind"] == "VisibilityModifier")
    outer_body = reparented["children"][1]
    outer_body["children"] = [
        _candidate_node("Assign", *reparented_wrapper["span"], spare_ref + 101, [reparented_wrapper]),
    ]
    rejects_tree(reparented, "visibility wrapper reparented under a non-NominalBody node is rejected")

    stacked = copy.deepcopy(root)
    stacked_wrapper = next(node for node in _walk_candidate(stacked) if node["kind"] == "VisibilityModifier")
    stacked_outer = _candidate_node(
        "VisibilityModifier", *stacked_wrapper["span"], spare_ref + 102, [stacked_wrapper],
    )
    stacked_outer["visibility"] = "Private"
    stacked["children"][1]["children"] = [stacked_outer]
    rejects_tree(stacked, "stacked visibility wrappers are rejected")

    wrapped_method = copy.deepcopy(root)
    class_node = next(node for node in _walk_candidate(wrapped_method) if node["kind"] == "ClassDef")
    method_wrapper = _candidate_node(
        "VisibilityModifier", *class_node["children"][1]["children"][0]["span"], spare_ref + 103,
        [class_node["children"][1]["children"][0]],
    )
    method_wrapper["visibility"] = "Private"
    class_node["children"][1]["children"] = [method_wrapper]
    rejects_tree(wrapped_method, "visibility-wrapped MethodDef does not inherit class-owner admission")

    nonfinal_owner = copy.deepcopy(root)
    nonfinal_owner["children"].append(_candidate_node("Path", 0, 1, spare_ref + 104))
    rejects_tree(nonfinal_owner, "owner whose NominalBody is not the final declaration child is rejected")


def _walk_candidate(root: dict[str, Any]):
    pending = [root]
    while pending:
        node = pending.pop()
        yield node
        pending.extend(reversed(node.get("children", [])))


def _check_nominal_header_prefix_boundaries(checks: Checks, loaded: list[dict[str, Any]]) -> None:
    """Exercise the source-authenticated nominal header boundary on row45 bytes."""
    raw = loaded[2]
    source = raw["source"].encode("utf-8")
    owner_module = projection._not_projection_module()
    pin_nodes = list(_walk_pin(raw["pin"]["ast"]))
    class_node = next(node for node in pin_nodes if node["kind"] == "Crystal::ClassDef")
    class_start = class_node["location"]["byte_offset"]
    class_owner = {
        "is_struct": class_node["fields"]["struct"],
        "is_abstract": class_node["fields"]["abstract"],
    }
    checks.ok(source[class_start - 1 : class_start] == b" ", "row45 class header starts after its authored separator")
    checks.ok(
        owner_module._nominal_header_prefix(source, class_owner, "ClassDef", class_start) == len(b"class "),
        "row45 nonzero class header accepts a real separator",
    )

    identifier_before_header = source[: class_start - 1] + b"x" + source[class_start:]
    checks.ok(
        owner_module._nominal_header_prefix(identifier_before_header, class_owner, "ClassDef", class_start) is None,
        "nominal header refuses a preceding identifier byte",
    )
    utf8_before_header = source[: class_start - 1] + b"\xc3" + source[class_start:]
    checks.ok(
        owner_module._nominal_header_prefix(utf8_before_header, class_owner, "ClassDef", class_start) is None,
        "nominal header conservatively refuses a preceding UTF-8 byte",
    )

    module_node = next(node for node in pin_nodes if node["kind"] == "Crystal::ModuleDef")
    module_start = module_node["location"]["byte_offset"]
    module_owner = {"is_struct": False, "is_abstract": False}
    checks.ok(
        module_start == 0
        and owner_module._nominal_header_prefix(source, module_owner, "ModuleDef", module_start) == len(b"module "),
        "legacy start-zero module header remains admitted",
    )
    checks.ok(
        owner_module._nominal_header_prefix(source, class_owner, "ClassDef", -1) is None
        and owner_module._nominal_header_prefix(source, class_owner, "ClassDef", len(source)) is None,
        "nominal header span bounds remain enforced",
    )
    checks.ok(
        owner_module._nominal_header_prefix(
            source, {"is_struct": 0, "is_abstract": False}, "ClassDef", class_start,
        ) is None
        and owner_module._nominal_header_prefix(
            source, {"is_struct": True, "is_abstract": True}, "ClassDef", class_start,
        ) is None,
        "nominal header owner flag type and combination guards remain enforced",
    )
    checks.ok(
        owner_module._nominal_header_prefix(
            source, {"is_struct": True, "is_abstract": False}, "ModuleDef", module_start,
        ) is None,
        "module header retains its owner flag guard",
    )


def _check_cli_prevalidation(checks: Checks) -> None:
    fixture = FIXTURES / "ternary_expression_scalar_entries.json"
    original_spec = importlib.util.spec_from_file_location
    runner_attempted = False

    def guarded_spec(name: str, location: Any, *args: Any, **kwargs: Any):
        nonlocal runner_attempted
        if Path(location).name == "compare_native_slice.py":
            runner_attempted = True
            raise CheckError("invalid selector tuple reached the bounded runner import")
        return original_spec(name, location, *args, **kwargs)

    importlib.util.spec_from_file_location = guarded_spec
    try:
        try:
            compare_slice.compare_source_span_fixture(
                fixture_path=fixture,
                candidate_path=ROOT / "candidate-must-not-run.cr",
                crystal=ROOT / "crystal-must-not-run",
                repository=ROOT,
                env={},
                def_field_schema=projection.DEF_SCHEMA,
                ast_field_schema=projection.AST_SCHEMA,
                projection_profile=projection.PROFILE,
                ternary_expression_schema=projection.SCHEMA,
                is_a_predicate_schema=projection.IS_A_SCHEMA,
                union_type_schema=projection.UNION_SCHEMA,
                unary_not_schema=projection.NOT_SCHEMA,
                empty_typed_array_schema="empty-typed-array-v1",
            )
        except RuntimeError as error:
            checks.ok("unrelated selectors" in str(error) or "cannot compose" in str(error),
                      "real comparator rejects a composed invalid selector before child setup")
        else:
            raise CheckError("real comparator accepted a mixed ternary/empty-Array selector tuple")
    finally:
        importlib.util.spec_from_file_location = original_spec
    checks.ok(not runner_attempted, "invalid CLI tuple never imports or calls the bounded runner")


def _check_cross_profile_cli_guard(checks: Checks) -> None:
    fixtures = FIXTURES
    cases = (
        (
            "legacy IsA",
            fixtures / "is_a_expression_slots.json",
            [
                "--source-span-projection-profile", is_a_projection.PROFILE,
                "--source-span-is-a-predicate-schema", is_a_projection.SCHEMA,
                "--source-span-union-type-schema", is_a_projection.UNION_SCHEMA,
                "--source-span-unary-not-schema", is_a_projection.NOT_SCHEMA,
            ],
            lambda: (
                is_a_projection.load_raw_fixture(
                    fixtures / "is_a_expression_slots.json",
                    expected_profile=is_a_projection.PROFILE,
                ),
                is_a_projection.validate_profile_tuple(
                    profile=is_a_projection.PROFILE,
                    is_a_predicate_schema=is_a_projection.SCHEMA,
                    def_field_schema=is_a_projection.DEF_SCHEMA,
                    ast_field_schema=is_a_projection.AST_SCHEMA,
                    union_type_schema=is_a_projection.UNION_SCHEMA,
                    unary_not_schema=is_a_projection.NOT_SCHEMA,
                    selectors={
                        "is_a_predicate_schema": is_a_projection.SCHEMA,
                        "def_field_schema": is_a_projection.DEF_SCHEMA,
                        "ast_field_schema": is_a_projection.AST_SCHEMA,
                        "union_type_schema": is_a_projection.UNION_SCHEMA,
                        "unary_not_schema": is_a_projection.NOT_SCHEMA,
                    },
                ),
            ),
        ),
        (
            "empty Hash inventory",
            fixtures / "empty_typed_hash_inventory_owner_hash_projection.json",
            [
                "--source-span-projection-profile", empty_hash_projection.PROFILE,
                "--source-span-empty-typed-hash-schema", empty_hash_projection.SCHEMA,
                "--source-span-visibility-multiline-signature-schema", empty_hash_projection.VISIBILITY_SCHEMA,
                "--source-span-method-ivar-generic-parameter-schema", empty_hash_projection.IVAR_GENERIC_SCHEMA,
                "--source-span-union-type-schema", empty_hash_projection.UNION_SCHEMA,
                "--source-span-method-ivar-assignment-schema", empty_hash_projection.IVAR_ASSIGNMENT_SCHEMA,
            ],
            lambda: (
                empty_hash_projection.load_derived_fixture(
                    fixtures / "empty_typed_hash_inventory_owner_hash_projection.json"
                ),
                empty_hash_projection.validate_profile_tuple(
                    profile=empty_hash_projection.PROFILE,
                    empty_typed_hash_schema=empty_hash_projection.SCHEMA,
                    def_field_schema=empty_hash_projection.DEF_SCHEMA,
                    ast_field_schema=empty_hash_projection.AST_SCHEMA,
                    selectors={
                        "visibility_multiline_signature_schema": empty_hash_projection.VISIBILITY_SCHEMA,
                        "method_ivar_generic_parameter_schema": empty_hash_projection.IVAR_GENERIC_SCHEMA,
                        "union_type_schema": empty_hash_projection.UNION_SCHEMA,
                        "method_ivar_assignment_schema": empty_hash_projection.IVAR_ASSIGNMENT_SCHEMA,
                    },
                ),
            ),
        ),
        (
            "empty Array inventory",
            fixtures / "empty_typed_array_inventory_owner_type_declarations_array_projection.json",
            [
                "--source-span-projection-profile", empty_array_projection.PROFILE,
                "--source-span-empty-typed-array-schema", empty_array_projection.SCHEMA,
                "--source-span-empty-typed-hash-schema", empty_array_projection.HASH_SCHEMA,
                "--source-span-visibility-multiline-signature-schema", empty_array_projection.VISIBILITY_SCHEMA,
                "--source-span-method-ivar-generic-parameter-schema", empty_array_projection.IVAR_GENERIC_SCHEMA,
                "--source-span-union-type-schema", empty_array_projection.UNION_SCHEMA,
                "--source-span-method-ivar-assignment-schema", empty_array_projection.IVAR_ASSIGNMENT_SCHEMA,
            ],
            lambda: (
                empty_array_projection.load_derived_fixture(
                    fixtures / "empty_typed_array_inventory_owner_type_declarations_array_projection.json"
                ),
                empty_array_projection.validate_profile_tuple(
                    profile=empty_array_projection.PROFILE,
                    empty_typed_array_schema=empty_array_projection.SCHEMA,
                    empty_typed_hash_schema=empty_array_projection.HASH_SCHEMA,
                    def_field_schema=empty_array_projection.DEF_SCHEMA,
                    ast_field_schema=empty_array_projection.AST_SCHEMA,
                    selectors={
                        "visibility_multiline_signature_schema": empty_array_projection.VISIBILITY_SCHEMA,
                        "method_ivar_generic_parameter_schema": empty_array_projection.IVAR_GENERIC_SCHEMA,
                        "union_type_schema": empty_array_projection.UNION_SCHEMA,
                        "method_ivar_assignment_schema": empty_array_projection.IVAR_ASSIGNMENT_SCHEMA,
                    },
                ),
            ),
        ),
    )

    original_argv = sys.argv
    original_run = compare_slice.run
    original_spec = importlib.util.spec_from_file_location
    try:
        for label, fixture, selectors, validate in cases:
            validate()
            runner_attempted = False

            def guarded_spec(name: str, location: Any, *args: Any, **kwargs: Any):
                nonlocal runner_attempted
                if Path(location).name == "compare_native_slice.py":
                    runner_attempted = True
                    raise CheckError(f"{label} selector reached the bounded runner import")
                return original_spec(name, location, *args, **kwargs)

            compare_slice.run = lambda *args, **kwargs: None
            importlib.util.spec_from_file_location = guarded_spec
            sys.argv = [
                "compare_parser_slice.py",
                "--fixture", str(fixture),
                "--candidate", str(ROOT / "candidate-must-not-run.cr"),
                "--crystal", str(ROOT / ".cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal"),
                "--profile", "source-span",
                "--source-span-def-schema", "call-block-full-ast-v1",
                "--source-span-ast-schema", "generic-types-v2",
                "--source-span-ternary-expression-schema", projection.SCHEMA,
                *selectors,
            ]
            try:
                try:
                    compare_slice.main()
                except RuntimeError as error:
                    checks.ok(
                        "requires the explicit ternary-expression full-AST profile" in str(error),
                        f"{label} CLI rejects a ternary selector outside the ternary profile",
                    )
                else:
                    raise CheckError(f"{label} CLI accepted a cross-profile ternary selector")
            finally:
                checks.ok(not runner_attempted, f"{label} rejection precedes bounded-runner import")
    finally:
        sys.argv = original_argv
        compare_slice.run = original_run
        importlib.util.spec_from_file_location = original_spec


def main() -> int:
    checks = Checks()
    loaded = _check_raw_roots(checks)
    _check_nominal_header_prefix_boundaries(checks, loaded)
    pin_nodes, pin_ternaries = _check_field_selector_census(checks, loaded)
    _check_selector_routes(checks)
    _check_candidate_shapes(checks)
    _check_pin_mutations(checks, loaded)
    _check_legacy_preservation(checks)
    _check_number_literal_schema(checks, loaded)
    _check_composed_call_schema(checks, loaded)
    _check_composed_is_a_nullable_type(checks)
    _check_foreign_self_owner(checks)
    _check_direct_self_private_class_owner(checks, loaded)
    _check_cli_prevalidation(checks)
    _check_cross_profile_cli_guard(checks)
    print(
        f"ternary projection offline checks: {checks.count} passed; "
        f"7 Pin roots, {pin_nodes} nodes, {pin_ternaries} ternary If nodes; "
        "no Crystal or candidate child launched"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
