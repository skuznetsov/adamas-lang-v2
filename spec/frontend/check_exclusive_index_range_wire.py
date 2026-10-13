#!/usr/bin/env python3
"""Falsify exact V5 exclusive-range source ownership for parenthesized calls.

This checker exercises the wire ownership helper directly with small synthetic
trees. It establishes only source-span/owner validation, not capture parity,
Pin equality, or runtime behavior.
"""
from __future__ import annotations

import importlib.util
import json
from pathlib import Path
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
HELPER_PATH = ROOT / "tools/candidate/source_closure_candidate_tree/exclusive_index_range_wire.py"


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def load_helper() -> Any:
    spec = importlib.util.spec_from_file_location("exclusive_index_range_wire_under_test", HELPER_PATH)
    require(spec is not None and spec.loader is not None, "exclusive range helper is not loadable")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def source_node(kind: str, **fields: Any) -> dict[str, Any]:
    node: dict[str, Any] = {
        "kind": kind,
        "value": None,
        "name": None,
        "call_form": None,
        "name_span": None,
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "visibility": None,
        "end_span": None,
        "integer_literal": None,
        "header_span": None,
        "block_parameters": [],
    }
    node.update(fields)
    return node


def build_case(
    form: str,
    *,
    two_arguments: bool = False,
    comment_trivia: bool = False,
    parameter_names: tuple[str, ...] = ("bytes", "lower", "upper"),
    body_prefix: str = "",
    fake_formal_names: tuple[str, ...] = (),
    fake_comment_assignment: bool = False,
    trailing_comma: bool = False,
) -> tuple[bytes, list[dict[str, Any]], list[list[int]], list[tuple[int, int]], dict[str, int]]:
    range_text = "bytes[lower...upper]"
    if comment_trivia:
        if not two_arguments:
            raise ValueError("comment_trivia requires two arguments")
        arguments = f" # lead\n      {range_text}, # separator\n      0 # tail\n    "
    else:
        arguments = range_text + (", 0" if two_arguments else "")
    if trailing_comma:
        if two_arguments:
            raise ValueError("trailing_comma case owns its exact argument list")
        arguments += ","
    if form == "ParenthesizedDirect":
        expression = f"consume({arguments})"
        call_name = "consume"
    elif form == "ReceiverParenthesized":
        expression = f"Builder.consume({arguments})"
        call_name = "consume"
    else:
        raise ValueError(f"unknown call form: {form}")
    signature_text = f"({', '.join(parameter_names)}): Bytes"
    if fake_comment_assignment:
        if body_prefix:
            raise ValueError("fake_comment_assignment owns its exact body prefix")
        body_prefix = "    probe = 0\n    # lower = 0\n"
    body_text = body_prefix + f"    {expression}\n"
    text = (
        "module WireProbe\n"
        f"  def self.read{signature_text}\n"
        f"{body_text}"
        "  end\n"
        "end\n"
    )
    source = text.encode("utf-8")

    def find(spelling: str, start: int = 0) -> tuple[int, int]:
        index = source.find(spelling.encode("utf-8"), start)
        require(index >= 0, f"fixture source lacks {spelling!r}")
        return index, index + len(spelling.encode("utf-8"))

    # Construct a minimal tree in source order. Helpers below address indices
    # through names so adversarial slot mutations remain explicit.
    nodes: list[dict[str, Any]] = []
    children: list[list[int]] = []
    spans: list[tuple[int, int]] = []

    def add(kind: str, span: tuple[int, int], child_ids: list[int] | None = None, **fields: Any) -> int:
        index = len(nodes)
        nodes.append(source_node(kind, **fields))
        children.append([] if child_ids is None else list(child_ids))
        spans.append(span)
        return index

    expression_start, expression_end = find(expression)
    close = expression_end - 1
    if form == "ReceiverParenthesized":
        receiver_span = find("Builder", expression_start)
        receiver = add("Path", receiver_span)
    else:
        receiver = -1
    call_name_span = find(call_name, expression_start)
    arguments_indices: list[int] = []
    array_span = find(range_text, expression_start)
    bytes_span = find("bytes", array_span[0])
    lower_span = find("lower", bytes_span[1])
    upper_span = find("upper", lower_span[1])
    bracket_open = bytes_span[1]
    range_index = add(
        "RangeLiteral",
        (lower_span[0], upper_span[1]),
        value="...",
    )
    lower = add("Var", lower_span, name="lower")
    upper = add("Var", upper_span, name="upper")
    # Reorder the RangeLiteral's already allocated children into their expected
    # ordered endpoint slots; indices are stable and source spans are exact.
    children[range_index] = [lower, upper]
    index_receiver = add("Var", bytes_span, name="bytes")
    index_read = add(
        "Call",
        array_span,
        [index_receiver, range_index],
        name="[]",
        call_form="IndexRead",
        name_span={"revision_ref": "r0", "start_byte": bracket_open, "end_byte": bracket_open},
    )
    arguments_indices.append(index_read)
    if two_arguments:
        number_span = find("0", array_span[1])
        arguments_indices.append(add("NumberLiteral", number_span, value="0"))

    if form == "ParenthesizedDirect":
        call_children = list(arguments_indices)
        call_start = call_name_span[0]
    else:
        call_children = [receiver, *arguments_indices]
        call_start = receiver_span[0]
    call = add(
        "Call",
        (call_start, close + 1),
        call_children,
        name=call_name,
        call_form=form,
        name_span={"revision_ref": "r0", "start_byte": call_name_span[0], "end_byte": call_name_span[1]},
    )

    method_start = find("def self.read")[0]
    method_end_start, _ = find("\n  end\n", method_start)
    method_end_span = find("end", method_end_start)
    self_span = find("self", method_start)
    method_name_span = find("read", self_span[1])
    signature_span = find(signature_text, method_name_span[1])
    parameter_spans: list[tuple[int, int]] = []
    parameter_cursor = signature_span[0]
    for name in parameter_names:
        span = find(name, parameter_cursor)
        parameter_spans.append(span)
        parameter_cursor = span[1]
    parameters = [add("MethodParameter", span, name=name, name_span={
        "revision_ref": "r0", "start_byte": span[0], "end_byte": span[1],
    }) for name, span in zip(parameter_names, parameter_spans, strict=True)]
    result_span = find("Bytes", signature_span[0])
    result = add("TypeName", result_span, value="Bytes")
    signature_children = [*parameters, result]
    signature = add("MethodSignature", signature_span, signature_children)

    statement_roots: list[int] = []
    assignment_prefix = ""
    if body_prefix:
        assignment_prefix = body_prefix.splitlines()[0].strip()
        if assignment_prefix == "probe = 0":
            assignment_start, assignment_end = find("probe = 0")
            target_span = find("probe", assignment_start)
            number_span = find("0", target_span[1])
            target = add("Var", target_span, name="probe")
            number = add("NumberLiteral", number_span, value="0")
            statement_roots.append(add("Assign", (assignment_start, assignment_end), [target, number]))
        elif assignment_prefix == "lower = 0":
            assignment_start, assignment_end = find("lower = 0")
            target_span = find("lower", assignment_start)
            number_span = find("0", target_span[1])
            target = add("Var", target_span, name="lower")
            number = add("NumberLiteral", number_span, value="0")
            statement_roots.append(add("Assign", (assignment_start, assignment_end), [target, number]))
        else:
            raise ValueError(f"unsupported fixture body prefix: {assignment_prefix!r}")

    if fake_comment_assignment:
        comment_start = find("# lower = 0")[0]
        fake_span = find("lower = 0", comment_start)
        fake_target_span = find("lower", fake_span[0])
        fake_number_span = find("0", fake_target_span[1])
        fake_target = add("Var", fake_target_span, name="lower")
        fake_number = add("NumberLiteral", fake_number_span, value="0")
        fake_assign = add("Assign", fake_span, [fake_target, fake_number])
        # The forged assignment is placed between genuine source statements;
        # a tokenized direct-statement inventory must reject this row.
        statement_roots.append(fake_assign)

    statement_roots.append(call)
    expression_span = (spans[statement_roots[0]][0], expression_end)
    expressions = add("Expressions", expression_span, statement_roots)
    body_span = expression_span
    body = add("MethodBody", body_span, [expressions])
    for name in fake_formal_names:
        span = find(name, expression_start)
        fake_parameter = add("MethodParameter", span, name=name, name_span={
            "revision_ref": "r0", "start_byte": span[0], "end_byte": span[1],
        })
        signature_children.insert(-1, fake_parameter)
        children[signature] = list(signature_children)
    self_receiver = add("MethodSelfReceiver", self_span, value="self")
    method = add(
        "MethodDef",
        (method_start, method_end_span[1]),
        [self_receiver, signature, body],
        name="read",
        name_span={"revision_ref": "r0", "start_byte": method_name_span[0], "end_byte": method_name_span[1]},
        end_span={"start_byte": method_end_span[0], "end_byte": method_end_span[1]},
    )
    nominal = add("NominalBody", (method_start, method_end_span[1]), [method])
    root = add("ModuleDef", (0, len(source)), [nominal])
    require(root == len(nodes) - 1, "fixture tree root is not last allocated node")
    return source, nodes, children, spans, {
        "call": call,
        "index_read": index_read,
        "range": range_index,
        "first_argument": arguments_indices[0],
        "last_argument": arguments_indices[-1],
        "second_argument": arguments_indices[1] if len(arguments_indices) > 1 else -1,
        "signature": signature,
        "method": method,
        "expressions": expressions,
    }


def expect_accept(helper: Any, label: str, fixture: tuple[bytes, list[dict[str, Any]], list[list[int]], list[tuple[int, int]], dict[str, int]]) -> None:
    source, nodes, children, spans, _ = fixture
    try:
        helper.validate_exclusive_index_range_wire(nodes, children, spans, source)
    except helper.ExclusiveIndexRangeWireError as exc:
        raise AssertionError(f"{label}: valid source-argument ownership was refused: {exc}") from exc


def expect_refusal(helper: Any, label: str, fixture: tuple[bytes, list[dict[str, Any]], list[list[int]], list[tuple[int, int]], dict[str, int]]) -> str:
    source, nodes, children, spans, _ = fixture
    try:
        helper.validate_exclusive_index_range_wire(nodes, children, spans, source)
    except helper.ExclusiveIndexRangeWireError as exc:
        return str(exc)
    raise AssertionError(f"{label}: invalid source-argument ownership was accepted")


def run() -> dict[str, Any]:
    helper = load_helper()
    passed: list[str] = []

    for form in ("ParenthesizedDirect", "ReceiverParenthesized"):
        fixture = build_case(form, two_arguments=False)
        expect_accept(helper, f"{form} adjacent-last argument", fixture)
        passed.append(f"{form.lower()}_adjacent_last_positive")

        fixture = build_case(form, two_arguments=True, comment_trivia=True)
        expect_accept(helper, f"{form} ordered arguments with trivia", fixture)
        passed.append(f"{form.lower()}_ordered_arguments_with_trivia_positive")

        source, nodes, children, spans, ids = build_case(form, two_arguments=True)
        call_children = children[ids["call"]]
        if form == "ReceiverParenthesized":
            call_children[1], call_children[2] = call_children[2], call_children[1]
        else:
            call_children[0], call_children[1] = call_children[1], call_children[0]
        expect_refusal(helper, f"{form} swapped arguments", (source, nodes, children, spans, ids))
        passed.append(f"{form.lower()}_swapped_arguments_refused")

        source, nodes, children, spans, ids = build_case(form, two_arguments=True)
        if form == "ReceiverParenthesized":
            del children[ids["call"]][2]
        else:
            del children[ids["call"]][1]
        expect_refusal(helper, f"{form} omitted argument", (source, nodes, children, spans, ids))
        passed.append(f"{form.lower()}_omitted_argument_refused")

        source, nodes, children, spans, ids = build_case(form, two_arguments=False)
        index_read = nodes[ids["index_read"]]
        index_read["header_span"] = {"revision_ref": "r0", "start_byte": 0, "end_byte": 0}
        expect_refusal(helper, f"{form} IndexRead unrelated metadata", (source, nodes, children, spans, ids))
        passed.append(f"{form.lower()}_index_read_unrelated_metadata_refused")

    fixture = build_case(
        "ParenthesizedDirect",
        two_arguments=False,
        parameter_names=("bytes", "upper"),
        body_prefix="    lower = 0\n",
    )
    expect_accept(helper, "earlier direct assignment binds lower endpoint", fixture)
    passed.append("earlier_direct_assignment_binding_positive")

    fixture = build_case(
        "ParenthesizedDirect",
        two_arguments=False,
        parameter_names=("bytes", "upper"),
        fake_comment_assignment=True,
    )
    comment_error = expect_refusal(helper, "comment text cannot forge an earlier direct assignment", fixture)
    require(
        "MethodBody children must match ordered tokenized direct statements" in comment_error,
        f"comment-assignment forgery was rejected for an unrelated reason: {comment_error}",
    )
    passed.append("comment_laundered_direct_assignment_refused")

    fixture = build_case(
        "ParenthesizedDirect",
        two_arguments=False,
        parameter_names=("bytes",),
        fake_formal_names=("lower", "upper"),
    )
    formal_error = expect_refusal(helper, "body endpoint names cannot forge formal parameters", fixture)
    require(
        "endpoint parameters are not bound by the source MethodSignature" in formal_error,
        f"formal-parameter forgery was rejected for an unrelated reason: {formal_error}",
    )
    passed.append("body_text_formal_parameter_forgery_refused")

    fixture = build_case("ParenthesizedDirect", trailing_comma=True)
    expect_refusal(helper, "unsupported positional trailing comma has no admitted range row", fixture)
    passed.append("positional_trailing_comma_representation_refused")

    return {"checker": "exclusive_index_range_wire_source_ownership/v2", "cases": passed}


if __name__ == "__main__":
    print(json.dumps(run(), sort_keys=True, separators=(",", ":")))
