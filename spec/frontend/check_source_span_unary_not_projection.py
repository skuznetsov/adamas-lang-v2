#!/usr/bin/env python3
"""Falsifiers for the opt-in unary-Not Pin AST field contract."""

from __future__ import annotations

import importlib.util
import copy
from pathlib import Path
import sys
from typing import Any, Callable


ROOT = Path(__file__).resolve().parents[2]
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
CAPTURE_PATH = ROOT / "tools/candidate/capture_source_span_fixture.py"
SCHEMA = "unary-not-v1"
BASE_SELECTORS = {
    "def_field_schema": "call-block-full-ast-v1",
    "ast_field_schema": "generic-types-v2",
}


class CheckError(ValueError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckError(message)


def load_normalizer() -> Any:
    name = "_source_span_unary_not_normalizer"
    spec = importlib.util.spec_from_file_location(name, NORMALIZER_PATH)
    if spec is None or spec.loader is None:
        raise CheckError("cannot load the source-span normalizer")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


def load_capture() -> Any:
    name = "_source_span_unary_not_capture"
    spec = importlib.util.spec_from_file_location(name, CAPTURE_PATH)
    if spec is None or spec.loader is None:
        raise CheckError("cannot load the bounded source-span capture CLI")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


def not_ast() -> dict[str, Any]:
    return {
        "kind": "Crystal::Not",
        "fields": {},
        "children": [
            {
                "edge": "exp",
                "node": {"kind": "Crystal::NilLiteral", "fields": {}, "children": []},
            }
        ],
    }


def candidate_node(
    ref: int,
    kind: str,
    start: int,
    end: int,
    children: list[dict[str, Any]] | None = None,
    **extra: Any,
) -> dict[str, Any]:
    return {
        "ref": ref,
        "kind": kind,
        "span": [start, end],
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": children or [],
        **extra,
    }


def not_candidate(source: bytes, *, bang: int = 0, operand_start: int | None = None) -> dict[str, Any]:
    operand_start = bang + 1 if operand_start is None else operand_start
    return candidate_node(
        0,
        "Not",
        bang,
        len(source),
        [candidate_node(1, "NilLiteral", operand_start, len(source))],
    )


def project_not(normalizer: Any, source: bytes, raw: dict[str, Any]) -> dict[str, Any]:
    projector = normalizer.SourceSpanProjector(source, **BASE_SELECTORS, unary_not_schema=SCHEMA)
    return projector.emit(raw).node


def not_call_block_before_plus_candidate(
    prefix_count: int = 1,
    *,
    preceding_statement: bool = False,
) -> tuple[bytes, dict[str, Any]]:
    """Build the measured whole-ClassDef candidate without reading cache output."""
    require(prefix_count in {1, 2}, "the local candidate builder supports the measured one/two-prefix controls")
    source = (
        b"class Probe\n"
        b"  def self.answer(obj : Object) : Int32\n"
        + (b"    0\n" if preceding_statement else b"")
        + b"    " + b"!" * prefix_count + b"obj.call do\n"
        b"      1\n"
        b"    end + 1\n"
        b"  end\n"
        b"end\n"
    )
    next_ref = 0

    def raw(kind: str, start: int, end: int, children: list[dict[str, Any]] | None = None, **extra: Any) -> dict[str, Any]:
        nonlocal next_ref
        ref = next_ref
        next_ref += 1
        return candidate_node(ref, kind, start, end, children, **extra)

    def token_span(token: bytes, start: int = 0) -> tuple[int, int]:
        begin = source.index(token, start)
        return begin, begin + len(token)

    class_name = token_span(b"Probe")
    class_end = (source.rindex(b"end"), source.rindex(b"end") + 3)
    method_start = source.index(b"def self.answer")
    receiver_span = token_span(b"self", method_start)
    method_name_span = token_span(b"answer", receiver_span[1])
    signature_start = source.index(b"(", method_name_span[1])
    parameter_name = token_span(b"obj", signature_start)
    parameter_type = token_span(b"Object", parameter_name[1])
    parameter = raw(
        "MethodParameter",
        parameter_name[0],
        parameter_type[1],
        [raw("Path", *parameter_type, [raw("PathSegment", *parameter_type, name="Object")])],
        name="obj",
        name_span=list(parameter_name),
    )
    return_type = token_span(b"Int32", parameter_type[1])
    signature = raw(
        "MethodSignature",
        signature_start,
        return_type[1],
        [parameter, raw("Path", *return_type, [raw("PathSegment", *return_type, name="Int32")])],
    )

    bang = source.index(b"!" * prefix_count + b"obj.call")
    receiver_name = token_span(b"obj", bang + prefix_count)
    call_name = token_span(b"call", receiver_name[1])
    block_start = source.index(b"do", call_name[1])
    block_body = token_span(b"1", block_start + 2)
    block_end = source.index(b"end", block_body[1])
    block_end_span = (block_end, block_end + 3)
    plus = source.index(b"+", block_end_span[1])
    rhs = token_span(b"1", plus + 1)

    receiver = raw("Var", *receiver_name, name="obj")
    call = raw(
        "Call",
        receiver_name[0],
        call_name[1],
        [receiver],
        name="call",
        call_form="Receiver",
        name_span=list(call_name),
    )
    block = raw(
        "Block",
        block_start,
        block_end_span[1],
        [raw(
            "NumberLiteral",
            *block_body,
            value="1",
            integer_literal={"kind": "Decimal", "raw_spelling": "1", "value": 1},
        )],
        end_span=list(block_end_span),
        block_parameters=[],
        header_span=None,
    )
    call_with_block = raw(
        "CallWithBlock",
        receiver_name[0],
        block_end_span[1],
        [call, block],
    )
    not_node = call_with_block
    for offset in reversed(range(prefix_count)):
        not_node = raw("Not", bang + offset, block_end_span[1], [not_node])
    binary = raw(
        "Call",
        bang,
        rhs[1],
        [
            not_node,
            raw(
                "NumberLiteral",
                *rhs,
                value="1",
                integer_literal={"kind": "Decimal", "raw_spelling": "1", "value": 1},
            ),
        ],
        name="+",
        call_form="Operator",
        name_span=[plus, plus + 1],
    )
    if preceding_statement:
        first_start, first_end = token_span(b"0", method_start)
        first = raw(
            "NumberLiteral",
            first_start,
            first_end,
            value="0",
            integer_literal={"kind": "Decimal", "raw_spelling": "0", "value": 0},
        )
        authored_start = first_start
        authored = raw("Expressions", authored_start, rhs[1], [first, binary])
    else:
        authored = binary
    method_body = raw("MethodBody", authored["span"][0], rhs[1], [authored])
    method_end_span = (source.index(b"  end\nend") + 2, source.index(b"  end\nend") + 5)
    method = raw(
        "MethodDef",
        method_start,
        method_end_span[1],
        [raw("MethodSelfReceiver", *receiver_span, value="self"), signature, method_body],
        name="answer",
        name_span=list(method_name_span),
        end_span=list(method_end_span),
    )
    class_body = raw("NominalBody", method_start, method_end_span[1], [method])
    class_path = raw(
        "Path",
        *class_name,
        [raw("PathSegment", *class_name, name="Probe")],
    )
    root = raw(
        "ClassDef",
        0,
        class_end[1],
        [class_path, class_body],
        end_span=list(class_end),
    )
    return source, root


def expect_projection_error(normalizer: Any, value: Any, message: str) -> None:
    try:
        normalizer.SourceSpanProjector.validate_pin_ast_field_schema(
            value, "generic-types-v2", unary_not_schema=SCHEMA,
        )
    except normalizer.ProjectionError:
        return
    raise CheckError(message)


def test_exact_emitter_wrapper_is_admitted(normalizer: Any) -> None:
    normalizer.SourceSpanProjector.validate_pin_ast_field_schema(
        not_ast(), "generic-types-v2", unary_not_schema=SCHEMA,
    )


def test_not_remains_selector_gated(normalizer: Any) -> None:
    try:
        normalizer.SourceSpanProjector.validate_pin_ast_field_schema(not_ast(), "generic-types-v2")
    except normalizer.ProjectionError:
        pass
    else:
        raise CheckError("Crystal::Not passed without unary-not-v1")


def test_not_fields_must_be_empty(normalizer: Any) -> None:
    value = not_ast()
    value["fields"] = {"operator": "!"}
    expect_projection_error(normalizer, value, "nonempty Not fields passed")


def test_not_requires_exactly_one_child(normalizer: Any) -> None:
    for children in ([], [not_ast()["children"][0], not_ast()["children"][0]]):
        value = not_ast()
        value["children"] = children
        expect_projection_error(normalizer, value, "wrong Not child count passed")


def test_not_child_requires_node(normalizer: Any) -> None:
    value = not_ast()
    value["children"] = [{"edge": "exp"}]
    expect_projection_error(normalizer, value, "missing Not child node passed")


def test_not_child_node_must_be_ast_object(normalizer: Any) -> None:
    for node in (None, "Crystal::NilLiteral", [], {"fields": {}, "children": []}, {"kind": 7}):
        value = not_ast()
        value["children"][0]["node"] = node
        expect_projection_error(normalizer, value, "malformed Not child node passed")


def test_not_child_wrapper_rejects_extra_fields(normalizer: Any) -> None:
    value = not_ast()
    value["children"][0]["span"] = [0, 1]
    expect_projection_error(normalizer, value, "extra Not edge-wrapper field passed")


def test_not_child_edge_must_be_exp(normalizer: Any) -> None:
    value = not_ast()
    value["children"][0]["edge"] = "arg"
    expect_projection_error(normalizer, value, "non-exp Not child edge passed")


def _not_helper(normalizer: Any, source: bytes) -> tuple[Any, Any, Any]:
    index = normalizer._build_unary_not_source_index(source)
    helper = normalizer.sys.modules["_adamas_source_span_not_projection"]
    projector = normalizer.SourceSpanProjector(source, **BASE_SELECTORS, unary_not_schema=SCHEMA)
    return helper, projector, index


def _expect_operand_kind_refusal(
    normalizer: Any,
    source: bytes,
    raw: dict[str, Any],
    message: str,
) -> None:
    helper, projector, index = _not_helper(normalizer, source)
    try:
        helper.validate_not(projector, raw, index)
    except helper.NotProjectionError as error:
        require("operand kind" in str(error), f"{message}: refused for an unrelated reason: {error}")
    else:
        raise CheckError(message)


def test_not_operand_kind_guard_rejects_assignment_type_and_declaration(normalizer: Any) -> None:
    assignment_source = b"!x=1"
    assignment = not_candidate(assignment_source)
    assignment["children"] = [candidate_node(
        1,
        "Assign",
        1,
        4,
        [
            candidate_node(2, "Var", 1, 2, name="x"),
            candidate_node(
                3,
                "NumberLiteral",
                3,
                4,
                value="1",
                integer_literal={"kind": "Decimal", "value": 1, "raw_spelling": "1"},
            ),
        ],
    )]
    _expect_operand_kind_refusal(
        normalizer,
        assignment_source,
        assignment,
        "direct Assign child passed the Not operand boundary",
    )

    type_source = b"!Int32?"
    nilable_type = not_candidate(type_source)
    nilable_type["children"] = [candidate_node(1, "NilableType", 1, len(type_source))]
    _expect_operand_kind_refusal(
        normalizer,
        type_source,
        nilable_type,
        "type node passed the Not operand boundary",
    )

    declaration_source = b"!foo"
    declaration = not_candidate(declaration_source)
    declaration["children"] = [candidate_node(1, "MethodDef", 1, len(declaration_source))]
    _expect_operand_kind_refusal(
        normalizer,
        declaration_source,
        declaration,
        "declaration node passed the Not operand boundary",
    )

    malformed_source = b"!x"
    malformed = not_candidate(malformed_source)
    malformed["children"] = [candidate_node(1, [], 1, 2)]
    _expect_operand_kind_refusal(
        normalizer,
        malformed_source,
        malformed,
        "malformed operand kind escaped the typed Not refusal",
    )


def test_not_operand_kind_guard_rejects_direct_multi_statement_wrapper(normalizer: Any) -> None:
    source = b"!true\nfalse"
    raw = not_candidate(source)
    raw["children"] = [candidate_node(
        1,
        "Expressions",
        1,
        len(source),
        [
            candidate_node(2, "BoolLiteral", 1, 5, value="true"),
            candidate_node(3, "BoolLiteral", 6, 11, value="false"),
        ],
    )]
    _expect_operand_kind_refusal(
        normalizer,
        source,
        raw,
        "direct Expressions operand could swallow a following statement",
    )


def test_existing_expression_atoms_still_project_under_not(normalizer: Any) -> None:
    cases = [
        (
            b"!x",
            candidate_node(1, "Var", 1, 2, name="x"),
            "Crystal::Var",
        ),
        (
            b"!1",
            candidate_node(
                1,
                "NumberLiteral",
                1,
                2,
                value="1",
                integer_literal={"kind": "Decimal", "value": 1, "raw_spelling": "1"},
            ),
            "Crystal::NumberLiteral",
        ),
        (
            b"!(true)",
            candidate_node(
                1,
                "ExpressionsParen",
                1,
                7,
                [candidate_node(2, "BoolLiteral", 2, 6, value="true")],
            ),
            "Crystal::Expressions",
        ),
    ]
    for source, operand, expected_kind in cases:
        raw = not_candidate(source)
        raw["children"] = [operand]
        projected = project_not(normalizer, source, raw)
        actual_kind = projected["children"][0]["node"]["kind"]
        require(actual_kind == expected_kind, f"admitted Not atom projected as {actual_kind}, expected {expected_kind}")


def test_and_accepts_not_only_under_unary_selector_and_still_rejects_call_with_block(normalizer: Any) -> None:
    source = b"!true && false"
    not_operand = candidate_node(1, "Not", 0, 5, [candidate_node(2, "BoolLiteral", 1, 5, value="true")])
    right = candidate_node(3, "BoolLiteral", 9, 14, value="false")
    raw_and = candidate_node(0, "And", 0, len(source), [not_operand, right])

    try:
        normalizer.SourceSpanProjector(source, **BASE_SELECTORS).emit(raw_and)
    except normalizer.ProjectionError as error:
        require("And requires two operands" in str(error), f"unselected Not passed the And operand guard: {error}")
    else:
        raise CheckError("And admitted Not without unary-not-v1")

    projected = project_not_and(normalizer, source, raw_and)
    require(projected["kind"] == "Crystal::And", "And with selected Not did not project")
    require(projected["children"][0]["node"]["kind"] == "Crystal::Not", "selected Not was not retained as And's left operand")

    call_block_source = b"foo && false"
    call_block = candidate_node(1, "CallWithBlock", 0, 3)
    call_and = candidate_node(
        0,
        "And",
        0,
        len(call_block_source),
        [call_block, candidate_node(2, "BoolLiteral", 7, 12, value="false")],
    )
    try:
        normalizer.SourceSpanProjector(
            call_block_source, **BASE_SELECTORS, unary_not_schema=SCHEMA,
        ).emit(call_and)
    except normalizer.ProjectionError as error:
        require("And requires two operands" in str(error), f"direct CallWithBlock was admitted as an And operand: {error}")
    else:
        raise CheckError("And admitted a direct CallWithBlock operand")


def test_nominal_not_call_block_leading_operand_projects_before_binary_rhs(normalizer: Any) -> None:
    def find(node: dict[str, Any], kind: str, *, name: str | None = None) -> dict[str, Any] | None:
        if node.get("kind") == kind and (name is None or node.get("fields", {}).get("name") == name):
            return node
        for edge in node.get("children", []):
            child = edge.get("node")
            if isinstance(child, dict):
                found = find(child, kind, name=name)
                if found is not None:
                    return found
        return None

    for prefix_count in (1, 2):
        source, raw = not_call_block_before_plus_candidate(prefix_count)
        projector = normalizer.SourceSpanProjector(
            source,
            **BASE_SELECTORS,
            block_parameter_schema="call-block-params-v1",
            unary_not_schema=SCHEMA,
        )
        projected = projector.project(raw)
        ast = projected["ast"]
        require(ast["kind"] == "Crystal::ClassDef", "full nominal root was not retained")
        method = find(ast, "Crystal::Def")
        require(method is not None, "direct nominal method was not retained")
        method_body = next(child["node"] for child in method["children"] if child["edge"] == "body")
        binary = find(method_body, "Crystal::Call", name="+")
        require(binary is not None, "leading Not did not remain the binary receiver")
        leading_not = binary["children"][0]["node"]
        require(leading_not["kind"] == "Crystal::Not", "leading operand lost its Not node")
        operand = leading_not
        for _ in range(prefix_count):
            require(operand["kind"] == "Crystal::Not", "leading Not prefix chain was shortened")
            operand = operand["children"][0]["node"]
        require(operand["kind"] == "Crystal::Call", "Not operand did not retain its attached call block")
        require(projector._not_call_block_ownership_plan is None, "successful project retained its owner certificate")


def _find_ast_nodes(value: Any, kind: str) -> list[dict[str, Any]]:
    found: list[dict[str, Any]] = []
    pending = [value]
    while pending:
        node = pending.pop()
        if isinstance(node, dict):
            if node.get("kind") == kind:
                found.append(node)
            pending.extend(node.values())
        elif isinstance(node, list):
            pending.extend(node)
    return found


def test_full_ast_block_selector_is_explicit_and_preserves_legacy_vocabulary(normalizer: Any) -> None:
    source, raw = not_call_block_before_plus_candidate()

    def project(*, block_ast_schema: str | None) -> dict[str, Any]:
        projector = normalizer.SourceSpanProjector(
            source,
            **BASE_SELECTORS,
            block_parameter_schema="call-block-params-v1",
            unary_not_schema=SCHEMA,
            block_ast_schema=block_ast_schema,
        )
        return projector.project(copy.deepcopy(raw))["ast"]

    legacy_blocks = _find_ast_nodes(project(block_ast_schema=None), "Crystal::Block")
    require(len(legacy_blocks) == 1, "legacy projection did not retain exactly one authored Block")
    require(
        legacy_blocks[0]["fields"] == {
            "arg_count": 0,
            "splat_index": None,
            "has_unpacks": False,
            "has_call": True,
        },
        "absence of block_ast_schema changed the historical four-field Block vocabulary",
    )

    modern_blocks = _find_ast_nodes(
        project(block_ast_schema="source-span-full-ast-block-v1"), "Crystal::Block",
    )
    require(len(modern_blocks) == 1, "modern projection did not retain exactly one authored Block")
    require(
        modern_blocks[0]["fields"] == {
            "argument_count": 0,
            "splat_index": None,
            "has_splat": False,
            "has_unpacks": False,
            "unpack_indices": [],
        },
        "full-AST Block selector did not emit the exact five-field Pin vocabulary",
    )


def test_full_ast_block_selector_rejects_wrong_tuples_and_pin_fields(normalizer: Any) -> None:
    valid = {
        **BASE_SELECTORS,
        "property_schema": None,
        "block_parameter_schema": "call-block-params-v1",
        "block_ast_schema": "source-span-full-ast-block-v1",
        "unary_not_schema": SCHEMA,
    }
    normalizer.validate_fixture_profile("source-span", **valid)
    normalizer.SourceSpanProjector(b"!nil", **{
        key: value for key, value in valid.items() if key != "property_schema"
    })

    invalid = [
        {**valid, "block_ast_schema": "unknown-v1"},
        {**valid, "block_parameter_schema": None},
        {**valid, "def_field_schema": "shared-types-v1"},
        {**valid, "ast_field_schema": "call-block-params-v1"},
        {**valid, "source_root_require_prefix_schema": "source-root-require-prefix-v1"},
    ]
    for selectors in invalid:
        try:
            normalizer.validate_fixture_profile("source-span", **selectors)
        except normalizer.ProjectionError:
            pass
        else:
            raise CheckError(f"invalid Block AST selector tuple passed: {selectors}")

    modern_node = {
        "kind": "Crystal::Block",
        "fields": {
            "argument_count": 0,
            "splat_index": None,
            "has_splat": False,
            "has_unpacks": False,
            "unpack_indices": [],
        },
        "children": [],
    }
    normalizer.SourceSpanProjector.validate_pin_ast_field_schema(
        modern_node,
        "generic-types-v2",
        block_parameter_schema="call-block-params-v1",
        block_ast_schema="source-span-full-ast-block-v1",
        unary_not_schema=SCHEMA,
    )
    for mutation in (
        {**modern_node, "fields": {**modern_node["fields"], "has_call": True}},
        {**modern_node, "fields": {
            "arg_count": 0, "splat_index": None, "has_unpacks": False, "has_call": True,
        }},
    ):
        try:
            normalizer.SourceSpanProjector.validate_pin_ast_field_schema(
                mutation,
                "generic-types-v2",
                block_parameter_schema="call-block-params-v1",
                block_ast_schema="source-span-full-ast-block-v1",
                unary_not_schema=SCHEMA,
            )
        except normalizer.ProjectionError:
            pass
        else:
            raise CheckError("modern Block selector accepted a legacy or extra field vocabulary")


def test_nominal_not_call_block_permission_applies_to_each_authored_statement(normalizer: Any) -> None:
    helper = normalizer.sys.modules["_adamas_source_span_not_projection"]
    source, root = not_call_block_before_plus_candidate(preceding_statement=True)
    projector = normalizer.SourceSpanProjector(
        source,
        **BASE_SELECTORS,
        block_parameter_schema="call-block-params-v1",
        unary_not_schema=SCHEMA,
    )
    plan = helper.build_call_block_ownership_plan(
        projector, root, normalizer._build_unary_not_source_index(source),
    )
    require(plan is not None, "second authored MethodBody statement did not receive its own Not/block route")
    projected = projector.project(root)["ast"]
    method = next(node for node in _projected_nodes(projected) if node.get("kind") == "Crystal::Def")
    method_body = next(edge["node"] for edge in method["children"] if edge["edge"] == "body")
    expressions = method_body
    require(expressions["kind"] == "Crystal::Expressions", "multiple direct method statements lost their wrapper")
    require(expressions["children"][0]["node"]["kind"] == "Crystal::NumberLiteral", "preceding statement moved")
    binary = next(
        node for node in _projected_nodes(expressions)
        if node.get("kind") == "Crystal::Call" and node.get("fields", {}).get("name") == "+"
    )
    require(binary["children"][0]["node"]["kind"] == "Crystal::Not", "second statement's initial Not was not retained")
    require(projector._not_call_block_ownership_plan is None, "second-statement project retained its owner plan")


def _projected_nodes(root: dict[str, Any]) -> list[dict[str, Any]]:
    result: list[dict[str, Any]] = []
    pending = [root]
    while pending:
        node = pending.pop()
        result.append(node)
        pending.extend(edge["node"] for edge in reversed(node.get("children", [])))
    return result


def _renumber_candidate_refs(root: dict[str, Any]) -> None:
    next_ref = 0

    def visit(node: dict[str, Any]) -> None:
        nonlocal next_ref
        node["ref"] = next_ref
        next_ref += 1
        for child in node.get("children", []):
            visit(child)

    visit(root)


def test_not_call_block_plan_is_bound_to_complete_direct_nominal_root(normalizer: Any) -> None:
    helper = normalizer.sys.modules["_adamas_source_span_not_projection"]
    source, root = not_call_block_before_plus_candidate()
    projector = normalizer.SourceSpanProjector(
        source, **BASE_SELECTORS,
        block_parameter_schema="call-block-params-v1", unary_not_schema=SCHEMA,
    )
    source_index = normalizer._build_unary_not_source_index(source)
    plan = helper.build_call_block_ownership_plan(projector, root, source_index)
    require(plan is not None, "direct nominal leading Not route did not produce an owner plan")

    copied_root = copy.deepcopy(root)
    original_operator = next(node for node in _raw_nodes(root) if node.get("kind") == "Call" and node.get("name") == "+")
    copied_operator = next(node for node in _raw_nodes(copied_root) if node.get("kind") == "Call" and node.get("name") == "+")
    original_receiver = original_operator["children"][0]
    copied_receiver = copied_operator["children"][0]
    require(
        not plan.authenticates_edge(source, copied_root, copied_operator, copied_receiver),
        "copied tree borrowed the original nominal ownership plan",
    )
    require(
        plan.authenticates_edge(source, root, original_operator, original_receiver),
        "plan lost the exact initial operator-left edge",
    )
    require(
        not plan.authenticates_edge(bytes(bytearray(source)), root, original_operator, original_receiver),
        "equal but distinct source bytes borrowed the ownership plan",
    )

    # A visibility wrapper breaks direct NominalBody ownership even when the
    # wrapped MethodDef and all source geometry remain otherwise identical.
    wrapped = copy.deepcopy(root)
    class_body = next(node for node in _raw_nodes(wrapped) if node.get("kind") == "NominalBody")
    method = class_body["children"][0]
    wrapper = candidate_node(
        method["ref"], "VisibilityModifier", method["span"][0], method["span"][1],
        [method], visibility="Private",
    )
    class_body["children"] = [wrapper]
    _renumber_candidate_refs(wrapped)
    require(
        helper.build_call_block_ownership_plan(projector, wrapped, source_index) is None,
        "visibility-wrapped MethodDef gained direct nominal ownership",
    )

    function_root = copy.deepcopy(root)
    function_root["kind"] = "FunctionDef"
    require(
        helper.build_call_block_ownership_plan(projector, function_root, source_index) is None,
        "FunctionDef root gained nominal MethodDef ownership",
    )

    nested_owner = copy.deepcopy(root)
    nested_body = next(node for node in _raw_nodes(nested_owner) if node.get("kind") == "NominalBody")
    method = nested_body["children"][0]
    nested_body["children"] = [candidate_node(
        method["ref"], "Expressions", method["span"][0], method["span"][1], [method],
    )]
    _renumber_candidate_refs(nested_owner)
    require(
        helper.build_call_block_ownership_plan(projector, nested_owner, source_index) is None,
        "nested Expressions wrapper gained direct MethodDef ownership",
    )

    # Replacing only the five-byte source keyword must not let a forged
    # ClassDef tree borrow nominal ownership from its unchanged candidate kind.
    forged_source = b"while" + source[len(b"class"):]
    forged_projector = normalizer.SourceSpanProjector(
        forged_source,
        **BASE_SELECTORS,
        block_parameter_schema="call-block-params-v1",
        unary_not_schema=SCHEMA,
    )
    forged_index = helper.build_source_index(forged_source)
    require(
        helper.build_call_block_ownership_plan(forged_projector, root, forged_index) is None,
        "same-length class-to-while source forgery gained nominal ownership",
    )
    try:
        forged_projector.project(root)
    except normalizer.ProjectionError:
        pass
    else:
        raise CheckError("source-forged ClassDef root projected after nominal owner proof failed")

    nonfinal_body = copy.deepcopy(root)
    nonfinal_body["children"].append(candidate_node(
        nonfinal_body["ref"] + 1,
        "Nop",
        len(source) - 1,
        len(source) - 1,
    ))
    _renumber_candidate_refs(nonfinal_body)
    require(
        helper.build_call_block_ownership_plan(projector, nonfinal_body, source_index) is None,
        "non-final nominal body received declaration ownership",
    )


def _raw_nodes(root: dict[str, Any]) -> list[dict[str, Any]]:
    result: list[dict[str, Any]] = []
    pending = [root]
    while pending:
        node = pending.pop()
        result.append(node)
        pending.extend(reversed(node.get("children", [])))
    return result


def test_not_call_block_plan_rejects_rhs_aliases_and_duplicate_refs(normalizer: Any) -> None:
    helper = normalizer.sys.modules["_adamas_source_span_not_projection"]
    source, root = not_call_block_before_plus_candidate()
    projector = normalizer.SourceSpanProjector(
        source, **BASE_SELECTORS,
        block_parameter_schema="call-block-params-v1", unary_not_schema=SCHEMA,
    )
    index = normalizer._build_unary_not_source_index(source)
    right_owned = copy.deepcopy(root)
    operator = next(node for node in _raw_nodes(right_owned) if node.get("kind") == "Call" and node.get("name") == "+")
    operator["children"].reverse()
    _renumber_candidate_refs(right_owned)
    require(
        helper.build_call_block_ownership_plan(projector, right_owned, index) is None,
        "operator-right CallWithBlock route received a leading operand plan",
    )

    aliased = copy.deepcopy(root)
    body = next(node for node in _raw_nodes(aliased) if node.get("kind") == "NominalBody")
    body["children"].append(body["children"][0])
    try:
        helper.build_call_block_ownership_plan(projector, aliased, index)
    except helper.NotProjectionError as error:
        require("repeated node object" in str(error), f"alias rejected for an unrelated reason: {error}")
    else:
        raise CheckError("raw node alias passed the owner-plan whole-tree guard")

    duplicate_ref = copy.deepcopy(root)
    duplicate_body = next(node for node in _raw_nodes(duplicate_ref) if node.get("kind") == "NominalBody")
    duplicate_body["children"].append(copy.deepcopy(duplicate_body["children"][0]))
    try:
        helper.build_call_block_ownership_plan(projector, duplicate_ref, index)
    except helper.NotProjectionError as error:
        require("unique nonnegative candidate refs" in str(error), f"duplicate ref rejected unexpectedly: {error}")
    else:
        raise CheckError("duplicate candidate ref passed the owner-plan whole-tree guard")


def test_not_call_block_plan_is_cleared_after_failed_project_and_direct_emit(normalizer: Any) -> None:
    source, root = not_call_block_before_plus_candidate()
    projector = normalizer.SourceSpanProjector(
        source, **BASE_SELECTORS,
        block_parameter_schema="call-block-params-v1", unary_not_schema=SCHEMA,
    )
    bad_root = copy.deepcopy(root)
    class_path = next(node for node in _raw_nodes(bad_root) if node.get("kind") == "Path")
    class_path["kind"] = "NotAPath"
    try:
        projector.project(bad_root)
    except normalizer.ProjectionError:
        pass
    else:
        raise CheckError("malformed nominal root unexpectedly projected")
    require(projector._not_call_block_ownership_plan is None, "failed project retained an owner certificate")
    require(projector._active_projection_root is None, "failed project retained an active root")

    # A caller-provided method-statement context cannot manufacture the
    # missing Not->CallWithBlock edge certificate for detached emission.
    detached_source = b"!obj.call do\n  1\nend"
    block_start = detached_source.index(b"do")
    block_end = detached_source.rindex(b"end") + 3
    receiver_start = detached_source.index(b"obj")
    call_end = detached_source.index(b"call") + 4
    detached_call = candidate_node(
        2, "Call", receiver_start, call_end,
        [candidate_node(3, "Var", receiver_start, receiver_start + 3, name="obj")],
        name="call", call_form="Receiver", name_span=[receiver_start + 4, call_end],
    )
    detached_block = candidate_node(
        4, "Block", block_start, block_end,
        [candidate_node(
            5, "NumberLiteral", detached_source.index(b"1"), detached_source.index(b"1") + 1,
            value="1", integer_literal={"kind": "Decimal", "raw_spelling": "1", "value": 1},
        )],
        end_span=[block_end - 3, block_end], block_parameters=[], header_span=None,
    )
    detached_block_call = candidate_node(
        1, "CallWithBlock", receiver_start, block_end, [detached_call, detached_block],
    )
    detached_not = candidate_node(0, "Not", 0, block_end, [detached_block_call])
    detached_projector = normalizer.SourceSpanProjector(
        detached_source, **BASE_SELECTORS,
        block_parameter_schema="call-block-params-v1", unary_not_schema=SCHEMA,
    )
    try:
        detached_projector.emit(detached_not, context="method-statement")
    except normalizer.ProjectionError:
        pass
    else:
        raise CheckError("caller context string manufactured Not CallWithBlock ownership")


def project_not_and(normalizer: Any, source: bytes, raw: dict[str, Any]) -> dict[str, Any]:
    projector = normalizer.SourceSpanProjector(source, **BASE_SELECTORS, unary_not_schema=SCHEMA)
    return projector.emit(raw).node


def test_unary_selector_tuple_and_existing_block_parameter_composition(normalizer: Any) -> None:
    normalizer.SourceSpanProjector(
        b"!nil",
        def_field_schema="call-block-full-ast-v1",
        ast_field_schema="generic-types-v2",
        unary_not_schema=SCHEMA,
    )
    normalizer.validate_fixture_profile(
        "source-span",
        **BASE_SELECTORS,
        property_schema=None,
        unary_not_schema=SCHEMA,
    )
    normalizer.validate_fixture_profile(
        "source-span",
        **BASE_SELECTORS,
        property_schema=None,
        block_parameter_schema="call-block-params-v1",
        unary_not_schema=SCHEMA,
    )
    normalizer.SourceSpanProjector(
        b"!nil",
        def_field_schema="call-block-full-ast-v1",
        ast_field_schema="generic-types-v2",
        block_parameter_schema="call-block-params-v1",
        unary_not_schema=SCHEMA,
    )
    try:
        normalizer.SourceSpanProjector(
            b"!nil",
            def_field_schema="call-block-full-ast-v1",
            ast_field_schema="generic-types-v2",
            unary_not_schema="unknown-v1",
        )
    except normalizer.ProjectionError:
        pass
    else:
        raise CheckError("unknown unary selector passed")


def test_selector_tuple_rejects_unrelated_owner_capabilities(normalizer: Any) -> None:
    incompatible: list[dict[str, Any]] = [
        {"property_schema": "property-nominal-v1"},
        {"nominal_constant_schema": "nominal-constant-v1"},
        {"union_type_schema": "union-type-v1"},
        {"method_ivar_assignment_schema": "method-ivar-assignment-v1"},
        {"method_ivar_generic_parameter_schema": "method-ivar-generic-parameter-v1"},
        {"index_read_schema": "index-read-v1"},
        {"visibility_receiver_method_schema": "visibility-receiver-method-v1"},
        {"visibility_receiver_class_variable_schema": "visibility-receiver-class-variable-v1"},
        {"index_write_schema": "index-write-v1", "block_parameter_schema": "call-block-params-v1"},
        {"case_schema": "case-when-full-ast-v1"},
        {"case_control_schema": "case-when-control-full-ast-v1"},
        {"shorthand_block_schema": "receiver-shorthand-block-projection-v1"},
    ]
    base = {
        "profile": "source-span",
        "def_field_schema": "call-block-full-ast-v1",
        "ast_field_schema": "generic-types-v2",
        "property_schema": None,
        "unary_not_schema": SCHEMA,
    }
    for extra in incompatible:
        options = {**base, **extra}
        try:
            normalizer.SourceSpanProjector(
                b"!nil",
                def_field_schema=options["def_field_schema"],
                ast_field_schema=options["ast_field_schema"],
                **{key: value for key, value in options.items() if key not in {
                    "profile", "def_field_schema", "ast_field_schema",
                }},
            )
        except normalizer.ProjectionError:
            pass
        else:
            raise CheckError(f"incompatible selector tuple passed: {extra}")

        profile = options["profile"]
        profile_options = {key: value for key, value in options.items() if key != "profile"}
        try:
            normalizer.validate_fixture_profile(profile, **profile_options)
        except normalizer.ProjectionError:
            pass
        else:
            raise CheckError(f"fixture profile accepted incompatible selector tuple: {extra}")


def test_optional_root_selectors_compose_only_through_their_validated_tuple(normalizer: Any) -> None:
    normalizer.SourceSpanProjector(
        b"!nil",
        def_field_schema="call-block-full-ast-v1",
        ast_field_schema="generic-types-v2",
        source_root_require_prefix_schema="source-root-require-prefix-v1",
        nominal_if_else_schema="nominal-if-else-v1",
        unary_not_schema=SCHEMA,
    )
    try:
        normalizer.SourceSpanProjector(
            b"!nil",
            def_field_schema="call-block-full-ast-v1",
            ast_field_schema="generic-types-v2",
            block_parameter_schema="call-block-params-v1",
            source_root_require_prefix_schema="source-root-require-prefix-v1",
            unary_not_schema=SCHEMA,
        )
    except normalizer.ProjectionError:
        pass
    else:
        raise CheckError("root Require selector bypassed its existing block-parameter exclusion")


def test_source_index_admits_prefix_runs_and_existing_expression_boundaries(normalizer: Any) -> None:
    helper = normalizer.sys.modules["_adamas_source_span_not_projection"] if (
        "_adamas_source_span_not_projection" in normalizer.sys.modules
    ) else None
    if helper is None:
        normalizer._build_unary_not_source_index(b"!nil")
        helper = normalizer.sys.modules["_adamas_source_span_not_projection"]
    cases = [
        (b"!nil", [0]),
        (b"!!nil", [0, 1]),
        (b"if !nil", [3]),
        (b"call(!nil)", [5]),
        (b"x = !nil", [4]),
        (b"x : Int32\n!nil", [10]),
        (b"x; !nil", [3]),
    ]
    for source, expected in cases:
        index = helper.build_source_index(source)
        observed = [offset for offset in range(len(source)) if index.prefix_token_at(offset)]
        require(observed == expected, f"prefix index mismatch for {source!r}: {observed}")


def test_source_index_rejects_suffix_member_operator_comment_and_string_bangs(normalizer: Any) -> None:
    normalizer._build_unary_not_source_index(b"!nil")
    helper = normalizer.sys.modules["_adamas_source_span_not_projection"]
    cases = [
        b"foo! # comment\ntrue",
        b"foo!!!true",
        b"obj.!!true",
        b"obj. !true",
        b"obj. # comment\n!true",
        b"# ! ignored\ntrue",
        b'"! ignored"\ntrue',
        b'a != !b',
        b'a !~ !b',
        b'a !== !b',
    ]
    for source in cases:
        index = helper.build_source_index(source)
        bang_offsets = [offset for offset, byte in enumerate(source) if byte == ord("!")]
        if source.startswith(b"foo!"):
            require(
                all(not index.prefix_token_at(offset) for offset in bang_offsets),
                f"identifier suffix or its following bang run passed: {source!r}",
            )
        elif source.startswith(b"obj."):
            require(
                all(not index.prefix_token_at(offset) for offset in bang_offsets),
                f"member bang or its following bang run passed: {source!r}",
            )
        elif source.startswith(b"#") or source.startswith(b'"'):
            require(
                all(not index.prefix_token_at(offset) for offset in bang_offsets),
                f"comment/string bang passed: {source!r}",
            )
        else:
            require(bang_offsets, f"operator control lost its bang bytes: {source!r}")
            require(
                all(not index.prefix_token_at(offset) for offset in bang_offsets[:-1]),
                f"operator bang passed as a prefix token: {source!r}",
            )
            require(index.prefix_token_at(bang_offsets[-1]), f"valid operand-prefix control refused: {source!r}")


def test_source_index_is_query_order_stable_after_unsupported_suffix(normalizer: Any) -> None:
    normalizer._build_unary_not_source_index(b"!nil")
    helper = normalizer.sys.modules["_adamas_source_span_not_projection"]
    source = b"!nil\n'unsupported'"
    index = helper.build_source_index(source)
    require(index.prefix_token_at(0), "initial prefix bang was not indexed")
    require(not index.prefix_token_at(source.index(b"'")), "unsupported literal should fail closed")
    require(index.prefix_token_at(0), "later scanner stop revoked an already indexed prefix token")

    reverse_source = b"!nil\n'unsupported'"
    reverse_index = helper.build_source_index(reverse_source)
    unsupported = reverse_source.index(b"'")
    require(not reverse_index.prefix_token_at(unsupported), "unsupported suffix was not rejected first")
    require(
        reverse_index.prefix_token_at(0),
        "querying an unsupported suffix first hid an earlier indexed prefix token",
    )


def test_not_projection_emits_exact_full_node_and_requires_source_provenance(normalizer: Any) -> None:
    source = b"!nil"
    projected = project_not(normalizer, source, not_candidate(source))
    require(projected["kind"] == "Crystal::Not", "Not did not project to Crystal::Not")
    require(projected["fields"] == {}, "Not projected fields are not empty")
    require(projected["location"]["byte_offset"] == 0, "Not start location is incorrect")
    require(projected["end_location"]["byte_offset"] == len(source) - 1, "Not end location is incorrect")
    require(projected["children"][0]["edge"] == "exp", "Not child edge is not exp")
    require(projected["children"][0]["node"]["kind"] == "Crystal::NilLiteral", "Not operand was not projected")

    nested = b"!!nil"
    nested_raw = candidate_node(
        0,
        "Not",
        0,
        len(nested),
        [candidate_node(1, "Not", 1, len(nested), [candidate_node(2, "NilLiteral", 2, len(nested))])],
    )
    nested_projection = project_not(normalizer, nested, nested_raw)
    require(
        nested_projection["children"][0]["node"]["children"][0]["node"]["kind"] == "Crystal::NilLiteral",
        "nested prefix run lost its operand",
    )

    for source, bang in (
        (b"foo! # comment\ntrue", 3),
        (b"obj. !true", 5),
        (b"obj. # comment\n!true", 15),
    ):
        raw = not_candidate(source, bang=bang, operand_start=bang + 1)
        try:
            project_not(normalizer, source, raw)
        except normalizer.ProjectionError:
            pass
        else:
            raise CheckError(f"source-forged Not projection passed: {source!r}")


def test_not_projection_rejects_wrong_source_geometry_context_and_call_impersonation(normalizer: Any) -> None:
    source = b"!nil"
    bad_parent = not_candidate(source)
    bad_parent["span"] = [0, 3]
    projector = normalizer.SourceSpanProjector(source, **BASE_SELECTORS, unary_not_schema=SCHEMA)
    try:
        projector.emit(bad_parent)
    except normalizer.ProjectionError:
        pass
    else:
        raise CheckError("short Not parent span passed")

    wrong_context = normalizer.SourceSpanProjector(source, **BASE_SELECTORS, unary_not_schema=SCHEMA)
    try:
        wrong_context.emit(not_candidate(source), context="nominal")
    except normalizer.ProjectionError:
        pass
    else:
        raise CheckError("Not escaped the expression owner slots")

    fake_call = candidate_node(0, "Call", 0, 4, name="!", call_form="Implicit")
    fake_call_projector = normalizer.SourceSpanProjector(source, **BASE_SELECTORS, unary_not_schema=SCHEMA)
    try:
        fake_call_projector.emit(fake_call)
    except normalizer.ProjectionError:
        pass
    else:
        raise CheckError("Call(name='!') impersonated Crystal::Not")


def test_normalizer_cli_exposes_only_the_explicit_unary_selector() -> None:
    import subprocess

    completed = subprocess.run(
        [sys.executable, "-I", "-B", str(NORMALIZER_PATH), "--help"],
        check=False,
        capture_output=True,
        text=True,
    )
    require(completed.returncode == 0, "normalizer CLI help failed")
    require("--unary-not-schema" in completed.stdout, "normalizer CLI has no unary Not selector")


def test_compare_cli_exposes_explicit_full_block_field_selector() -> None:
    import subprocess

    completed = subprocess.run(
        [sys.executable, "-I", "-B", str(ROOT / "tools/candidate/compare_parser_slice.py"), "--help"],
        check=False,
        capture_output=True,
        text=True,
    )
    require(completed.returncode == 0, "parser comparison CLI help failed")
    require(
        "--source-span-block-ast-schema" in completed.stdout,
        "parser comparison CLI has no explicit full Block AST selector",
    )


def test_capture_cli_accepts_only_production_or_full_file_fixture_sources() -> None:
    capture = load_capture()
    fixture_source = Path(
        "spec/frontend/fixtures/parser_source_span_full_file/not_call_block_before_plus.cr"
    )
    production_source = Path("src/adamas_v2/semantic/nominal_index.cr")
    require(
        capture.bounded_source_path(str(fixture_source)) == fixture_source,
        "capture CLI refused the authenticated full-file source fixture",
    )
    require(
        capture.bounded_source_path(str(production_source)) == production_source,
        "capture CLI changed its production source corridor",
    )
    for invalid in (
        "spec/frontend/fixtures/parser_source_span_full_file/../escape.cr",
        "spec/frontend/other.cr",
        "/tmp/not_call_block_before_plus.cr",
    ):
        try:
            capture.bounded_source_path(invalid)
        except capture.CaptureError:
            continue
        raise CheckError(f"capture CLI accepted an out-of-corridor source: {invalid}")
    expected = (
        "class Probe\n"
        "  def self.answer(obj : Object) : Int32\n"
        "    !obj.call do\n"
        "      1\n"
        "    end + 1\n"
        "  end\n"
        "end\n"
    ).encode("ascii")
    require((ROOT / fixture_source).read_bytes() == expected, "prepared source differs from the authenticated matrix row")


def main() -> int:
    normalizer = load_normalizer()
    tests: list[Callable[[Any], None]] = [
        test_exact_emitter_wrapper_is_admitted,
        test_not_remains_selector_gated,
        test_not_fields_must_be_empty,
        test_not_requires_exactly_one_child,
        test_not_child_requires_node,
        test_not_child_node_must_be_ast_object,
        test_not_child_wrapper_rejects_extra_fields,
        test_not_child_edge_must_be_exp,
        test_not_operand_kind_guard_rejects_assignment_type_and_declaration,
        test_not_operand_kind_guard_rejects_direct_multi_statement_wrapper,
        test_existing_expression_atoms_still_project_under_not,
        test_and_accepts_not_only_under_unary_selector_and_still_rejects_call_with_block,
        test_nominal_not_call_block_leading_operand_projects_before_binary_rhs,
        test_full_ast_block_selector_is_explicit_and_preserves_legacy_vocabulary,
        test_full_ast_block_selector_rejects_wrong_tuples_and_pin_fields,
        test_nominal_not_call_block_permission_applies_to_each_authored_statement,
        test_unary_selector_tuple_and_existing_block_parameter_composition,
        test_selector_tuple_rejects_unrelated_owner_capabilities,
        test_optional_root_selectors_compose_only_through_their_validated_tuple,
        test_source_index_admits_prefix_runs_and_existing_expression_boundaries,
        test_source_index_rejects_suffix_member_operator_comment_and_string_bangs,
        test_source_index_is_query_order_stable_after_unsupported_suffix,
        test_not_projection_emits_exact_full_node_and_requires_source_provenance,
        test_not_projection_rejects_wrong_source_geometry_context_and_call_impersonation,
        test_not_call_block_plan_is_bound_to_complete_direct_nominal_root,
        test_not_call_block_plan_rejects_rhs_aliases_and_duplicate_refs,
        test_not_call_block_plan_is_cleared_after_failed_project_and_direct_emit,
        lambda _normalizer: test_normalizer_cli_exposes_only_the_explicit_unary_selector(),
        lambda _normalizer: test_compare_cli_exposes_explicit_full_block_field_selector(),
        lambda _normalizer: test_capture_cli_accepts_only_production_or_full_file_fixture_sources(),
    ]
    for test in tests:
        test(normalizer)
    print(f"unary Not projection checks passed: {len(tests)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
