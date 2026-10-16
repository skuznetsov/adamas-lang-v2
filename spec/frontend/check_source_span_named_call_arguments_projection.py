#!/usr/bin/env python3
"""Private review draft: falsifiers for byte-derived named-call wire ownership.

Every constructed tree below is synthetic and exists only to exercise the
candidate wire guard. It is not authenticated live capture or Pin AST parity.
"""
from __future__ import annotations

import importlib.util
from pathlib import Path
import re
import sys
from typing import Any, Callable

ROOT = Path(__file__).resolve().parents[2]
GUARD_PATH = ROOT / "tools/candidate/source_closure_candidate_tree/named_call_arguments_validation.py"
WIRE_PATH = ROOT / "tools/candidate/source_closure_candidate_tree/wire.py"


def load_guard() -> Any:
    spec = importlib.util.spec_from_file_location("named_call_arguments_guard_under_test", GUARD_PATH)
    if spec is None or spec.loader is None:
        raise AssertionError(f"cannot load named-call guard: {GUARD_PATH}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


guard = load_guard()


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def expect_error(label: str, action: Callable[[], Any]) -> None:
    try:
        action()
    except ValueError:
        return
    raise AssertionError(f"{label}: malformed source or synthetic tree was accepted")


def source_index(source: bytes) -> Any:
    return guard._SourceIndex(source)


def node(kind: str, span: tuple[int, int], **fields: Any) -> dict[str, Any]:
    result = {
        "kind": kind,
        "span": span,
        "name": None,
        "value": None,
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
    result.update(fields)
    return result


def build_candidate(source: bytes, index: Any | None = None) -> tuple[list[dict[str, Any]], list[list[int]], list[tuple[int, int]], dict[str, Any]]:
    """Build a small synthetic MethodDef tree for all indexed named calls."""
    index = source_index(source) if index is None else index
    nodes: list[dict[str, Any]] = []
    children: list[list[int]] = []
    spans: list[tuple[int, int]] = []

    def add(kind: str, span: tuple[int, int], child_indices: list[int] | None = None,
            **fields: Any) -> int:
        node_index = len(nodes)
        nodes.append(node(kind, span, **fields))
        children.append([] if child_indices is None else child_indices)
        spans.append(span)
        return node_index

    source_span = (0, len(source))
    body_span = index.method_ranges[0] if index.method_ranges else source_span
    method_start_candidates = [
        token for token in index.tokens
        if token.text == b"def" and token.start < body_span[0]
    ]
    if not method_start_candidates:
        raise AssertionError("synthetic projection fixture has no authored method header")
    def_token = method_start_candidates[-1]
    name_token = next((
        token for token in index.tokens
        if token.start >= def_token.end and token.end <= body_span[0] and token.identifier
    ), None)
    end_token = next((
        token for token in index.tokens
        if token.start == body_span[1] and token.text == b"end"
    ), None)
    if name_token is None or end_token is None:
        raise AssertionError("synthetic projection fixture has no authored method name or closer")

    method_span = (def_token.start, end_token.end)
    module = add("ModuleDef", source_span)
    nominal = add("NominalBody", source_span)
    method = add(
        "MethodDef", method_span,
        name=name_token.text.decode("utf-8"),
        name_span={"start_byte": name_token.start, "end_byte": name_token.end},
        end_span={"start_byte": end_token.start, "end_byte": end_token.end},
    )
    signature = add("MethodSignature", (def_token.start, body_span[0]))
    body = add("MethodBody", body_span)
    top_expression_span = (
        min((call.start for call in index.calls), default=body_span[0]),
        max((call.end for call in index.calls), default=body_span[0]),
    )
    expressions = add("Expressions", top_expression_span)
    children[module] = [nominal]
    children[nominal] = [method]
    children[method] = [signature, body]
    children[body] = [expressions]

    calls_by_span: dict[tuple[int, int], Any] = {}
    for call in index.calls:
        key = (call.start, call.end)
        require(key not in calls_by_span, "source index has duplicate named Call spans")
        calls_by_span[key] = call

    building: set[tuple[int, int]] = set()
    built: dict[tuple[int, int], int] = {}

    def expression_for(span: tuple[int, int]) -> int:
        nested = calls_by_span.get(span)
        if nested is not None:
            return call_node(nested)
        authored = source[span[0]:span[1]]
        raw = authored.strip()
        fields: dict[str, Any] = {}
        if raw.startswith(b"{"):
            kind = "HashLiteral"
        elif raw[:1].isalpha() and raw[:1].isupper() or b"::" in raw:
            kind = "Path"
        elif raw[:1].isdigit():
            kind = "NumberLiteral"
        elif raw[:1] in (b"'", b'"'):
            kind = "StringLiteral"
        elif authored == raw and re.fullmatch(rb"[a-z_][A-Za-z0-9_]*[?!]?", raw):
            kind = "Var"
            fields["name"] = raw.decode("ascii")
        elif b"." in raw or b"&." in raw:
            kind = "Call"
        else:
            kind = "ExpressionsParen"
        return add(kind, span, **fields)

    def call_node(call: Any) -> int:
        call_span = (call.start, call.end)
        if call_span in built:
            return built[call_span]
        require(call_span not in building, "source call graph contains a cycle")
        building.add(call_span)
        call_children: list[int] = []
        if call.receiver is not None:
            call_children.append(expression_for(call.receiver))
        for argument in call.arguments:
            argument_span = (argument.start, argument.end)
            if argument.key is None:
                call_children.append(expression_for(argument_span))
                continue
            value_span = (argument.value_start, argument.value_end)
            value_child = expression_for(value_span)
            wrapper = add(
                "NamedArgument", argument_span, [value_child],
                name=argument.key,
                name_span={"start_byte": argument.key_start, "end_byte": argument.key_end},
            )
            call_children.append(wrapper)
        call_index = add(
            "Call", call_span, call_children,
            call_form=call.form,
            name=call.name,
            name_span={"start_byte": call.name_start, "end_byte": call.name_end},
        )
        building.remove(call_span)
        built[call_span] = call_index
        return call_index

    # Only calls not nested as a complete argument expression are statement roots.
    nested_spans = {
        (argument.start, argument.end)
        for call in index.calls
        for argument in call.arguments
        if argument.key is None and (argument.start, argument.end) in calls_by_span
    }
    roots = [call for call in index.calls if (call.start, call.end) not in nested_spans]
    children[expressions] = [call_node(call) for call in roots]
    spans[expressions] = top_expression_span
    nodes[expressions]["span"] = top_expression_span
    tree = {"module": module, "nominal": nominal, "method": method,
            "signature": signature, "body": body, "expressions": expressions,
            "calls_by_span": {span: built.get(span) for span in calls_by_span}}
    return nodes, children, spans, tree


def validate(source: bytes, candidate: tuple[list[dict[str, Any]], list[list[int]], list[tuple[int, int]], dict[str, Any]]) -> None:
    nodes, children, spans, _ = candidate
    guard.validate_named_call_arguments_wire(nodes, children, spans, source)


def expect_valid(source: bytes, label: str) -> tuple[Any, tuple[list[dict[str, Any]], list[list[int]], list[tuple[int, int]], dict[str, Any]]]:
    index = source_index(source)
    candidate = build_candidate(source, index)
    validate(source, candidate)
    return index, candidate


def test_source_facts_and_decoys() -> None:
    source = (
        b"module M\n"
        b" def f(key : Int32)\n"
        b"  note = \"fake(key: 1)\" # ghost(key: 2)\n"
        b"  letter = 'x'\n"
        b"  receiver.run({key: key}, value: key)\n"
        b"  receiver.run(key: key)\n"
        b"  receiver.run(key::TypeName)\n"
        b" end\n"
        b"end\n"
    )
    index, candidate = expect_valid(source, "source decoys")
    require(len(index.occurrences) == 2, "type/hash/literal/comment/:: decoys changed named-key count")
    require([item[1].key for item in index.occurrences] == ["value", "key"],
            "source named key facts are not ordered or exact")
    validate(source, candidate)

    qualified = b"module M\n def f\n  receiver::run(key: 1)\n end\nend\n"
    qualified_index = source_index(qualified)
    require(not qualified_index.occurrences,
            "double-colon qualification was mistaken for a parenthesized named call")


def test_receiver_lexing_and_direct_path_control() -> None:
    source = (
        b"module M\n def f\n"
        b"  1.configure(key: 1)\n"
        b"  root   . run (key: 2)\n"
        b"  root.a.b.c.configure(key: 3)\n"
        b" end\nend\n"
    )
    index, candidate = expect_valid(source, "receiver lexing")
    require(len(index.occurrences) == 3, "numeric/spaced/long receiver call was missed")
    require([call.receiver for call in index.calls] == [
        (source.index(b"1.configure"), source.index(b"1.configure") + 1),
        (source.index(b"root   ."), source.index(b"root   .") + 4),
        (source.index(b"root.a.b.c"), source.index(b"root.a.b.c") + len(b"root.a.b.c")),
    ], "receiver source spans swallowed trivia or lost a receiver chain")
    validate(source, candidate)

    direct = b"module M\n def f\n  decode(Config, key: 1)\n end\nend\n"
    direct_index, direct_candidate = expect_valid(direct, "direct Path positional")
    direct_call = direct_index.calls[0]
    direct_call_node = next(node for node in direct_candidate[0] if node.get("kind") == "Call")
    first_child = direct_candidate[1][direct_candidate[0].index(direct_call_node)][0]
    require(direct_call.form == "ParenthesizedDirect" and direct_candidate[0][first_child]["kind"] == "Path",
            "parenthesized-direct positional Path was not preserved as a non-receiver child")


def test_method_ancestry_and_nearest_nested_owner() -> None:
    source = b"module M\n def f\n  outer(inner(key: 1), tail: 2)\n end\nend\n"
    index, candidate = expect_valid(source, "nested nearest owner")
    require(len(index.calls) == 2 and [item[1].key for item in index.occurrences] == ["key", "tail"],
            "nested named calls do not retain their nearest source Call facts")
    validate(source, candidate)

    # Preserve the named wrapper but reroot the candidate at its Call subtree.
    nodes, children, spans, info = build_candidate(
        b"module M\n def f\n  run(key: 1)\n end\nend\n"
    )
    call_index = next(i for i, item in enumerate(nodes) if item.get("kind") == "Call")
    keep = {call_index, *children[call_index]}
    for child_index in children[call_index]:
        keep.update(children[child_index])
    ordered = sorted(keep)
    remap = {old: new for new, old in enumerate(ordered)}
    reroot_nodes = [nodes[old] for old in ordered]
    reroot_children = [[remap[child] for child in children[old] if child in remap] for old in ordered]
    reroot_spans = [spans[old] for old in ordered]
    expect_error("rerooted Call subtree detached from MethodDef", lambda: guard.validate_named_call_arguments_wire(
        reroot_nodes, reroot_children, reroot_spans, b"module M\n def f\n  run(key: 1)\n end\nend\n"
    ))


def test_reject_source_suffix_and_omission_attacks() -> None:
    invalid = b"module M\n def f\n  decode(key: 1, 2, tail: 3)\n end\nend\n"
    expect_error("interleaved named suffix indices 0 and 2", lambda: source_index(invalid))
    duplicate = b"module M\n def f\n  decode(key: 1, key: 2)\n end\nend\n"
    expect_error("duplicate named keys", lambda: source_index(duplicate))
    for double_trailing in (
        b"module M\n def f\n  run(key: 1,,)\n end\nend\n",
        b"module M\n def f\n  run(key: 1, \n ,)\n end\nend\n",
    ):
        expect_error("repeated trailing comma after named suffix", lambda double_trailing=double_trailing:
                     source_index(double_trailing))

    constant_key = b"module M\n def f\n  run(Key: 1)\n end\nend\n"
    expect_error("constant-style named key spelling", lambda: validate(
        constant_key, build_candidate(constant_key)
    ))

    source = b"module M\n def f\n  run(key: 1)\n end\nend\n"
    nodes, children, spans, _ = build_candidate(source)
    named = next(i for i, item in enumerate(nodes) if item.get("kind") == "NamedArgument")
    omitted = [dict(item) for item in nodes]
    omitted[named]["kind"] = "Var"
    expect_error("retagging the only NamedArgument", lambda: guard.validate_named_call_arguments_wire(
        omitted, children, spans, source
    ))
    no_named_nodes = [dict(item) for item in nodes]
    for item in no_named_nodes:
        if item.get("kind") == "NamedArgument":
            item["kind"] = "Var"
    require(not any(item.get("kind") == "NamedArgument" for item in no_named_nodes),
            "omission control accidentally retained a NamedArgument")
    expect_error("omitting every NamedArgument while retaining source topology", lambda: guard.validate_named_call_arguments_wire(
        no_named_nodes, children, spans, source
    ))


def test_nested_theft_and_exact_slots() -> None:
    source = b"module M\n def f\n  run(key: 1)\n end\nend\n"
    nodes, children, spans, _ = build_candidate(source)
    named = next(i for i, item in enumerate(nodes) if item.get("kind") == "NamedArgument")
    call = next(i for i, item in enumerate(nodes) if item.get("kind") == "Call")
    # Insert a same-span intermediary so the key is nested below the nearest Call.
    intermediary = len(nodes)
    nodes.append(node("Var", spans[named]))
    spans.append(spans[named])
    children.append([named])
    children[call] = [intermediary]
    expect_error("nested theft below the exact Call child slot", lambda: guard.validate_named_call_arguments_wire(
        nodes, children, spans, source
    ))

    source = b"module M\n def f\n  receiver.run(key: 1)\n end\nend\n"
    nodes, children, spans, _ = build_candidate(source)
    call = next(i for i, item in enumerate(nodes) if item.get("kind") == "Call")
    children[call].reverse()
    expect_error("receiver child moved out of slot zero", lambda: guard.validate_named_call_arguments_wire(
        nodes, children, spans, source
    ))


def test_named_shape_and_closed_value_domain() -> None:
    source = b"module M\n def f\n  run(key: value)\n end\nend\n"
    nodes, children, spans, _ = build_candidate(source)
    named = next(i for i, item in enumerate(nodes) if item.get("kind") == "NamedArgument")
    value = children[named][0]

    labels = (
        "wrong key name", "wrong key span", "wrong full key-through-value span",
        "non-neutral metadata", "unsupported value kind", "declaration value kind",
        "type value kind", "block value kind", "nested NamedArgument value",
        "wrong value span", "wrong Call name",
    )
    for label in labels:
        candidate_nodes, candidate_children, candidate_spans, _ = build_candidate(source)
        candidate_named = next(i for i, item in enumerate(candidate_nodes) if item.get("kind") == "NamedArgument")
        candidate_value = candidate_children[candidate_named][0]
        if label == "wrong key name":
            candidate_nodes[candidate_named]["name"] = "other"
        elif label == "wrong key span":
            candidate_nodes[candidate_named]["name_span"] = {
                "start_byte": candidate_spans[candidate_named][0] + 1,
                "end_byte": candidate_spans[candidate_named][0] + 6,
            }
        elif label == "wrong full key-through-value span":
            start, end = candidate_spans[candidate_named]
            candidate_spans[candidate_named] = (start, end - 1)
        elif label == "non-neutral metadata":
            candidate_nodes[candidate_named]["value"] = "forged"
        elif label == "unsupported value kind":
            candidate_nodes[candidate_value]["kind"] = "Expressions"
        elif label == "declaration value kind":
            candidate_nodes[candidate_value]["kind"] = "MethodDef"
        elif label == "type value kind":
            candidate_nodes[candidate_value]["kind"] = "TypeDeclaration"
        elif label == "block value kind":
            candidate_nodes[candidate_value]["kind"] = "Block"
        elif label == "nested NamedArgument value":
            candidate_nodes[candidate_value]["kind"] = "NamedArgument"
        elif label == "wrong value span":
            start, end = candidate_spans[candidate_value]
            candidate_spans[candidate_value] = (start, end - 1)
        elif label == "wrong Call name":
            next(item for item in candidate_nodes if item.get("kind") == "Call")["name"] = "other"
        expect_error(label, lambda nodes=candidate_nodes, children=candidate_children, spans=candidate_spans:
                     guard.validate_named_call_arguments_wire(nodes, children, spans, source))


def test_named_value_var_source_authentication_falsifiers() -> None:
    direct_source = b"module M\n def f\n  run(key: value)\n end\nend\n"
    direct_nodes, direct_children, direct_spans, _ = build_candidate(direct_source)
    direct_named = next(i for i, item in enumerate(direct_nodes) if item.get("kind") == "NamedArgument")
    direct_value = direct_children[direct_named][0]
    validate(direct_source, (direct_nodes, direct_children, direct_spans, {}))
    direct_nodes[direct_value]["name"] = "forged"
    expect_error("direct Var value name forged against its exact source span", lambda:
                 guard.validate_named_call_arguments_wire(
                     direct_nodes, direct_children, direct_spans, direct_source
                 ))

    nested_source = b"module M\n def f\n  run(key: value.call)\n end\nend\n"
    nested_nodes, nested_children, nested_spans, _ = build_candidate(nested_source)
    named = next(i for i, item in enumerate(nested_nodes) if item.get("kind") == "NamedArgument")
    value_root = nested_children[named][0]
    require(nested_nodes[value_root].get("kind") != "NamedArgument",
            "nested variable control unexpectedly uses a NamedArgument expression root")
    nested_name_start = nested_source.index(b"call")
    nested_nodes[value_root].update(
        call_form="Receiver",
        name="call",
        name_span={"start_byte": nested_name_start, "end_byte": nested_name_start + len(b"call")},
    )
    nested_var_start = nested_source.index(b"value")
    nested_var = len(nested_nodes)
    nested_nodes.append(node(
        "Var", (nested_var_start, nested_var_start + len(b"value")),
        name="value",
    ))
    nested_children.append([])
    nested_spans.append((nested_var_start, nested_var_start + len(b"value")))
    nested_children[value_root] = [nested_var]
    require(nested_nodes[value_root].get("kind") == "Call",
            "nested variable control lost its non-Named expression root")
    validate(nested_source, (nested_nodes, nested_children, nested_spans, {}))
    nested_nodes[nested_var]["name"] = "forged"
    expect_error("nested Var descendant name forged under a Call value root", lambda:
                 guard.validate_named_call_arguments_wire(
                     nested_nodes, nested_children, nested_spans, nested_source
                 ))



def test_wire_integration_preserves_typed_error() -> None:
    spec = importlib.util.spec_from_file_location("named_call_arguments_wire_under_test", WIRE_PATH)
    if spec is None or spec.loader is None:
        raise AssertionError(f"cannot load candidate wire module: {WIRE_PATH}")
    wire = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = wire
    spec.loader.exec_module(wire)
    source = b"module M\n def f\n  run(key: 1)\n end\nend\n"
    nodes, children, spans, _ = build_candidate(source)
    named = next(i for i, item in enumerate(nodes) if item.get("kind") == "NamedArgument")
    nodes[named]["kind"] = "Var"
    try:
        wire._validate_named_call_arguments_family(nodes, children, spans, source)
    except wire.CandidateWireError:
        return
    raise AssertionError("wire integration did not surface CandidateWireError for source-key omission")

def test_bad_lexical_boundaries_fail_closed() -> None:
    for malformed in (
        b"module M\n def f\n  run(key: \"unfinished)\n end\nend\n",
        b"module M\n def f\n  run(key: 1\n end\nend\n",
        b"module M\n def f\n  run(key: 1, , tail: 2)\n end\nend\n",
    ):
        expect_error("ambiguous lexical/delimiter boundary", lambda malformed=malformed: source_index(malformed))


def test_inline_method_source_index_boundaries() -> None:
    # This is an existing parser-positive root-function shape. Its same-line
    # empty/value bodies must not make the source index incomplete or create
    # phantom named-call facts.
    old_root_function = b"def empty() : Int32 end; def same() : Int32 7 end; empty()"
    old_index = source_index(old_root_function)
    require(not old_index.calls and not old_index.occurrences,
            "same-line root functions created named-call facts or made indexing incomplete")

    inline_sources = (
        b"def inline() : Int32 decode(key: 1) end\n",
        b"class InlineNamedProbe\n  def inline() : Int32 decode(key: 1) end\nend\n",
    )
    for source in inline_sources:
        try:
            index = source_index(source)
        except ValueError:
            # Ambiguous inline ownership is an admissible fail-closed result.
            continue
        require(len(index.calls) == 1 and len(index.occurrences) == 1,
                "inline named source was indexed as complete with zero or partial facts")
        call, argument, argument_index, order_index = index.occurrences[0]
        name_start = source.index(b"decode")
        key_start = source.index(b"key:")
        require(
            call.name == "decode"
            and call.form == "ParenthesizedDirect"
            and (call.start, call.end) == (name_start, source.index(b")", name_start) + 1)
            and argument.key == "key"
            and (argument.key_start, argument.key_end) == (key_start, key_start + 3)
            and argument_index == 0
            and order_index == 0,
            "inline named source facts do not exactly own decode(key: 1)",
        )

    # A depth-zero assignment on a def line is not enough to prove an
    # assignment-style declaration: it can occur in the inline method body.
    # Keep this source-index-only control independent of parser admission.
    inline_body_assignment = b"def f() : Int32 x = decode(key: 1) end\n"
    try:
        assignment_index = source_index(inline_body_assignment)
    except ValueError:
        pass  # Ambiguous inline ownership may fail closed.
    else:
        require(len(assignment_index.calls) == 1 and len(assignment_index.occurrences) == 1,
                "inline body assignment was mistaken for an assignment-style declaration")
        call, argument, argument_index, order_index = assignment_index.occurrences[0]
        call_start = inline_body_assignment.index(b"decode")
        key_start = inline_body_assignment.index(b"key:")
        require(
            call.name == "decode"
            and call.form == "ParenthesizedDirect"
            and (call.start, call.end) == (
                call_start,
                inline_body_assignment.index(b")", call_start) + 1,
            )
            and argument.key == "key"
            and (argument.key_start, argument.key_end) == (key_start, key_start + 3)
            and argument_index == 0
            and order_index == 0,
            "inline body assignment did not retain exact decode(key: 1) ownership",
        )

    # Without a closing method terminator, a same-line body must never be
    # silently classified as an empty/assignment-style declaration. The
    # parameter-default case also proves that its `=` is not a declaration
    # assignment marker.
    unterminated_inline_sources = (
        b"def f() : Int32 decode(key: 1)\n",
        b"def f(value = 0) : Int32 decode(key: 1)\n",
    )
    for source in unterminated_inline_sources:
        expect_error(
            "unterminated inline method body boundary",
            lambda source=source: source_index(source),
        )

    unsupported_typed_headers = (
        b"def f() : Array(Int32) decode(key: 1) end\n",
        b"def f() : Int32 | Nil decode(key: 1) end\n",
        b"def f() : Int32? decode(key: 1) end\n",
        b"def f() : (Int32 | Nil) decode(key: 1) end\n",
    )
    for source in unsupported_typed_headers:
        expect_error(
            "unsupported inline result-type continuation",
            lambda source=source: source_index(source),
        )

    adjacent = (
        b"class AdjacentNamedMethods\n"
        b"  def first(value = receiver.defaulted(hidden: 1))\n"
        b"    receiver.end(label: 2)\n"
        b"    decode(real: 3)\n"
        b"  end\n"
        b"  def second\n"
        b"    receiver.configure(mode: 4)\n"
        b"  end\n"
        b"end\n"
    )
    adjacent_index = source_index(adjacent)
    require([call.name for call in adjacent_index.calls] == ["end", "decode", "configure"],
            "multiline sibling or member .end boundary changed source call ownership")
    require([item[1].key for item in adjacent_index.occurrences] == ["label", "real", "mode"],
            "method parameter-default decoy was indexed or a sibling named call was lost")
    require(
        [(item[0].name, item[1].key) for item in adjacent_index.occurrences]
        == [("end", "label"), ("decode", "real"), ("configure", "mode")],
        "adjacent method named facts do not retain their exact ordered owners",
    )


def main() -> None:
    test_source_facts_and_decoys()
    test_receiver_lexing_and_direct_path_control()
    test_method_ancestry_and_nearest_nested_owner()
    test_reject_source_suffix_and_omission_attacks()
    test_nested_theft_and_exact_slots()
    test_named_shape_and_closed_value_domain()
    test_named_value_var_source_authentication_falsifiers()
    test_wire_integration_preserves_typed_error()
    test_bad_lexical_boundaries_fail_closed()
    test_inline_method_source_index_boundaries()
    print("PASS: named-call source-byte guard falsifiers (synthetic guard-only controls)")


if __name__ == "__main__":
    main()
