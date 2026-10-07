#!/usr/bin/env python3
"""Falsifiers for the opt-in nominal block-If explicit-else projection."""

from __future__ import annotations

import copy
import importlib.util
from pathlib import Path
import sys
from typing import Any, Callable


ROOT = Path(__file__).resolve().parents[2]
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
SCHEMA = "nominal-if-else-v1"
REQUIRE_SCHEMA = "source-root-require-prefix-v1"


class CheckError(ValueError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckError(message)


def load_normalizer() -> Any:
    name = "_source_span_nominal_if_normalizer"
    spec = importlib.util.spec_from_file_location(name, NORMALIZER_PATH)
    if spec is None or spec.loader is None:
        raise CheckError("cannot load the source-span normalizer")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


def raw_node(
    ref: int,
    kind: str,
    span: tuple[int, int],
    children: list[dict[str, Any]] | None = None,
    **extra: Any,
) -> dict[str, Any]:
    return {
        "ref": ref,
        "kind": kind,
        "span": list(span),
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": list(children or []),
        **extra,
    }


def if_tree(source: bytes | None = None) -> tuple[bytes, dict[str, Any]]:
    if source is None:
        source = b"if check\n  left\nelse\n  right\nend"
    check_start = source.find(b"check")
    left_start = source.find(b"left")
    else_start = source.find(b"else")
    right_start = source.find(b"right")
    end_start = source.rfind(b"end")
    if min(check_start, left_start, right_start, end_start) < 0:
        raise CheckError("test source is missing an expected token")
    condition = raw_node(
        1, "Call", (check_start, check_start + 5), name="check", name_span=[check_start, check_start + 5],
        call_form="Implicit",
    )
    then = raw_node(
        2, "Call", (left_start, left_start + 4), name="left", name_span=[left_start, left_start + 4],
        call_form="Implicit",
    )
    otherwise = raw_node(
        3, "Call", (right_start, right_start + 5), name="right", name_span=[right_start, right_start + 5],
        call_form="Implicit",
    )
    root = raw_node(
        0,
        "If",
        (0, len(source)),
        [condition, then, otherwise],
        end_span=[end_start, end_start + 3],
    )
    return source, root


def if_tree_with_adjacent_condition_then() -> tuple[bytes, dict[str, Any]]:
    """Keep both leaf tokens authentic while removing their required corridor."""
    source = b"if check()left\nelse\n  right\nend"
    check_start = source.index(b"check")
    condition_end = source.index(b")", check_start) + 1
    left_start = source.index(b"left")
    right_start = source.index(b"right")
    else_start = source.index(b"else")
    end_start = source.rindex(b"end")
    require(condition_end == left_start, "condition/then falsifier must have a zero-width corridor")
    condition = raw_node(
        1,
        "Call",
        (check_start, condition_end),
        name="check",
        name_span=[check_start, check_start + len(b"check")],
        call_form="ParenthesizedDirect",
    )
    then = raw_node(
        2,
        "Call",
        (left_start, left_start + len(b"left")),
        name="left",
        name_span=[left_start, left_start + len(b"left")],
        call_form="Implicit",
    )
    otherwise = raw_node(
        3,
        "Call",
        (right_start, right_start + len(b"right")),
        name="right",
        name_span=[right_start, right_start + len(b"right")],
        call_form="Implicit",
    )
    root = raw_node(
        0,
        "If",
        (0, len(source)),
        [condition, then, otherwise],
        end_span=[end_start, end_start + len(b"end")],
    )
    require(source[check_start:condition_end] == b"check()", "condition spelling must own its source span")
    require(source[left_start:left_start + 4] == b"left", "then spelling must own its source span")
    return source, root


def if_tree_with_adjacent_else_body() -> tuple[bytes, dict[str, Any]]:
    """Use a quoted literal so the else keyword and body are distinct adjacent tokens."""
    source = b'if check\n  left\nelse"right"\nend'
    check_start = source.index(b"check")
    left_start = source.index(b"left")
    else_start = source.index(b"else")
    quote_start = source.index(b'"', else_start)
    quote_end = source.index(b'"', quote_start + 1) + 1
    end_start = source.rindex(b"end")
    require(else_start + len(b"else") == quote_start, "else/body falsifier must have a zero-width corridor")
    condition = raw_node(
        1,
        "Call",
        (check_start, check_start + len(b"check")),
        name="check",
        name_span=[check_start, check_start + len(b"check")],
        call_form="Implicit",
    )
    then = raw_node(
        2,
        "Call",
        (left_start, left_start + len(b"left")),
        name="left",
        name_span=[left_start, left_start + len(b"left")],
        call_form="Implicit",
    )
    otherwise = raw_node(3, "StringLiteral", (quote_start, quote_end), value="right")
    root = raw_node(
        0,
        "If",
        (0, len(source)),
        [condition, then, otherwise],
        end_span=[end_start, end_start + len(b"end")],
    )
    require(source[quote_start:quote_end] == b'"right"', "else literal must own its complete source span")
    return source, root


def projector(normalizer: Any, source: bytes, **selectors: Any) -> Any:
    return normalizer.SourceSpanProjector(
        source,
        def_field_schema="call-block-full-ast-v1",
        ast_field_schema="generic-types-v2",
        **selectors,
    )


def emit_method_if(projector_instance: Any, raw: dict[str, Any]) -> Any:
    return projector_instance.emit(
        raw,
        context="method-statement",
        nominal_if_else_statement=True,
    )


def function_with_explicit_else(source: bytes) -> dict[str, Any]:
    body_text = b"if check\n    left\n  else\n    right\n  end"
    body_start = source.index(body_text)
    _inner_source, inner_if = if_tree(body_text)

    def offset(node: dict[str, Any]) -> None:
        node["span"] = [value + body_start for value in node["span"]]
        if "name_span" in node:
            node["name_span"] = [value + body_start for value in node["name_span"]]
        if "end_span" in node:
            node["end_span"] = [value + body_start for value in node["end_span"]]
        for child in node["children"]:
            offset(child)

    offset(inner_if)
    name_start = source.index(b"inspect")
    signature_start = source.index(b"(", name_start)
    type_start = source.index(b"Int32", signature_start)
    type_end = type_start + len(b"Int32")
    type_segment = raw_node(5, "PathSegment", (type_start, type_end), name="Int32")
    return_type = raw_node(4, "Path", (type_start, type_end), [type_segment])
    signature = raw_node(
        3,
        "FunctionSignature",
        (signature_start, type_end),
        [return_type],
    )
    body = raw_node(6, "FunctionBody", tuple(inner_if["span"]), [inner_if])
    return renumber_refs(raw_node(
        0,
        "FunctionDef",
        (0, len(source)),
        [signature, body],
        name="inspect",
        name_span=[name_start, name_start + len(b"inspect")],
    ))


def renumber_refs(root: dict[str, Any]) -> dict[str, Any]:
    next_ref = 0

    def visit(node: dict[str, Any]) -> None:
        nonlocal next_ref
        node["ref"] = next_ref
        next_ref += 1
        for child in node["children"]:
            visit(child)

    visit(root)
    return root


def shift_spans(root: dict[str, Any], amount: int) -> None:
    root["span"] = [value + amount for value in root["span"]]
    for field in ("name_span", "end_span"):
        if field in root:
            root[field] = [value + amount for value in root[field]]
    for child in root["children"]:
        shift_spans(child, amount)


def receiver_method_with_explicit_else(source: bytes) -> dict[str, Any]:
    body_start = source.index(b"if check")
    line_start = source.rfind(b"\n", 0, body_start) + 1
    indentation = source[line_start:body_start]
    method_end_start = source.index(b"\n  end\nend", body_start) + 3
    if_end_marker = b"\n" + indentation + b"end"
    if_end_start = source.index(if_end_marker, body_start) + 1
    if_end = if_end_start + len(indentation) + len(b"end")
    _inner_source, inner_if = if_tree(source[body_start:if_end])

    def offset(node: dict[str, Any]) -> None:
        node["span"] = [value + body_start for value in node["span"]]
        if "name_span" in node:
            node["name_span"] = [value + body_start for value in node["name_span"]]
        if "end_span" in node:
            node["end_span"] = [value + body_start for value in node["end_span"]]
        for child in node["children"]:
            offset(child)

    offset(inner_if)
    receiver_start = source.index(b"self")
    name_start = source.index(b"build")
    signature_start = source.index(b":", name_start)
    type_start = source.index(b"Int32", signature_start)
    type_end = type_start + len(b"Int32")
    receiver = raw_node(
        1,
        "MethodSelfReceiver",
        (receiver_start, receiver_start + len(b"self")),
        value="self",
    )
    result_type = raw_node(
        4,
        "Path",
        (type_start, type_end),
        [raw_node(5, "PathSegment", (type_start, type_end), name="Int32")],
    )
    signature = raw_node(3, "MethodSignature", (signature_start, type_end), [result_type])
    body = raw_node(6, "MethodBody", tuple(inner_if["span"]), [inner_if])
    method_start = source.index(b"def self.build")
    return renumber_refs(raw_node(
        0,
        "MethodDef",
        (method_start, method_end_start + len(b"end")),
        [receiver, signature, body],
        name="build",
        name_span=[name_start, name_start + len(b"build")],
        end_span=[method_end_start, method_end_start + len(b"end")],
    ))


def class_with_receiver_method(source: bytes) -> dict[str, Any]:
    method = receiver_method_with_explicit_else(source)
    class_end = source.rindex(b"end")
    name_start = source.index(b"Widget")
    name_end = name_start + len(b"Widget")
    path_segment = raw_node(2, "PathSegment", (name_start, name_end), name="Widget")
    path = raw_node(1, "Path", (name_start, name_end), [path_segment])
    body = raw_node(4, "NominalBody", tuple(method["span"]), [method])
    return renumber_refs(raw_node(
        0,
        "ClassDef",
        (0, len(source)),
        [path, body],
        end_span=[class_end, class_end + len(b"end")],
    ))


def expect_error(normalizer: Any, label: str, action: Callable[[], Any]) -> None:
    try:
        action()
    except normalizer.ProjectionError:
        return
    raise CheckError(f"{label}: expected ProjectionError")


def expect_error_message(
    normalizer: Any, label: str, fragment: str, action: Callable[[], Any]
) -> None:
    try:
        action()
    except normalizer.ProjectionError as error:
        if fragment not in str(error):
            raise CheckError(f"{label}: expected {fragment!r} refusal, got {str(error)!r}") from error
        return
    raise CheckError(f"{label}: expected ProjectionError containing {fragment!r}")


def validate_profile(normalizer: Any, **selectors: Any) -> None:
    normalizer.validate_fixture_profile(
        "source-span",
        def_field_schema="call-block-full-ast-v1",
        ast_field_schema="generic-types-v2",
        property_schema=None,
        **selectors,
    )


def main() -> int:
    normalizer = load_normalizer()
    source, raw = if_tree()

    # This is the intentional pre-edit RED: the old selector set has no
    # nominal-if-else-v1 capability yet.
    try:
        validate_profile(normalizer, nominal_if_else_schema=SCHEMA)
    except TypeError as error:
        raise CheckError(f"RED: normalizer has no {SCHEMA} selector ({error})") from error
    except normalizer.ProjectionError as error:
        raise CheckError(f"RED: normalizer refuses the intended {SCHEMA} tuple ({error})") from error

    selected = projector(normalizer, source, nominal_if_else_schema=SCHEMA)
    expect_error(
        normalizer,
        "method-statement alone cannot grant the nominal owner corridor",
        lambda: selected.emit(raw, context="method-statement"),
    )
    # The refusal above claims its raw ref before failing; use a fresh
    # projector for the successful path so repeated-ref validation remains real.
    selected = projector(normalizer, source, nominal_if_else_schema=SCHEMA)
    projected = emit_method_if(selected, raw).node
    marker = source.index(b"else")
    require(
        projected["fields"] == {
            "ternary": False,
            "else_location": selected.positions.at(marker),
        },
        "explicit If fields must preserve the derived else location",
    )
    require(
        [edge["edge"] for edge in projected["children"]] == ["cond", "then", "else"],
        "If children must remain in Crystal cond/then/else order",
    )
    require(
        [edge["node"]["fields"].get("name") for edge in projected["children"]]
        == ["check", "left", "right"],
        "the actual else expression must be projected instead of a synthetic Nop",
    )

    receiver_source = (
        b"class Widget\n"
        b"  def self.build : Int32\n"
        b"    if check\n"
        b"      left\n"
        b"    else\n"
        b"      right\n"
        b"    end\n"
        b"  end\n"
        b"end"
    )
    receiver_class = class_with_receiver_method(receiver_source)
    receiver_projected = projector(
        normalizer, receiver_source, nominal_if_else_schema=SCHEMA
    ).project(receiver_class)["ast"]
    receiver_if = receiver_projected["children"][1]["node"]["children"][2]["node"]
    require(
        receiver_if["kind"] == "Crystal::If"
        and receiver_if["fields"]["else_location"] == projector(
            normalizer, receiver_source, nominal_if_else_schema=SCHEMA
        ).positions.at(receiver_source.index(b"else")),
        "direct nominal self.build MethodDef must retain the explicit-else projection",
    )
    require_source = b'require "./types"\n' + receiver_source
    require_size = len(b'require "./types"\n')
    require_class = class_with_receiver_method(receiver_source)
    shift_spans(require_class, require_size)
    require_root = renumber_refs(
        raw_node(
            0,
            "Expressions",
            (0, len(require_source)),
            [
                raw_node(1, "Require", (0, len(b'require "./types"')), value="./types"),
                require_class,
            ],
        )
    )
    composed_projected = projector(
        normalizer,
        require_source,
        nominal_if_else_schema=SCHEMA,
        source_root_require_prefix_schema=REQUIRE_SCHEMA,
    ).project(require_root)["ast"]
    require(
        [child["node"]["kind"] for child in composed_projected["children"]]
        == ["Crystal::Require", "Crystal::ClassDef"],
        "nominal If/else must compose with the independently reviewed direct root Require prefix",
    )

    # The capability works on a nominal-only root tuple, with or without the
    # independently reviewed top-level Require selector.
    validate_profile(normalizer, nominal_if_else_schema=SCHEMA)
    validate_profile(
        normalizer,
        nominal_if_else_schema=SCHEMA,
        source_root_require_prefix_schema=REQUIRE_SCHEMA,
    )
    expect_error(
        normalizer,
        "unknown selector value",
        lambda: validate_profile(normalizer, nominal_if_else_schema="nominal-if-else-v9"),
    )
    expect_error(
        normalizer,
        "unrelated selector composition",
        lambda: validate_profile(
            normalizer,
            nominal_if_else_schema=SCHEMA,
            block_parameter_schema="call-block-params-v1",
        ),
    )
    expect_error(
        normalizer,
        "Case-control selector composition",
        lambda: projector(
            normalizer,
            source,
            nominal_if_else_schema=SCHEMA,
            case_schema="case-when-full-ast-v1",
            case_control_schema="case-when-control-full-ast-v1",
        ),
    )

    # Historical default and Case-control routes keep rejecting explicit else.
    expect_error(
        normalizer,
        "default explicit else refusal",
        lambda: projector(normalizer, source).emit(raw, context="method-statement"),
    )
    case_control = normalizer.SourceSpanProjector(
        source,
        def_field_schema="call-block-full-ast-v1",
        ast_field_schema="call-block-full-ast-v1",
        case_schema="case-when-full-ast-v1",
        case_control_schema="case-when-control-full-ast-v1",
    )
    expect_error(
        normalizer,
        "Case-control explicit else refusal",
        lambda: case_control.emit(raw, context="method-statement"),
    )

    # Explicit else is admitted only in the reviewed direct method-statement
    # corridor, with exact tokens and ordered branch spans.
    expect_error(
        normalizer,
        "expression-context explicit else refusal",
        lambda: projector(normalizer, source, nominal_if_else_schema=SCHEMA).emit(raw, context="expression"),
    )
    for label, mutate in (
        ("If keyword forgery", lambda node: node["span"].__setitem__(0, 1)),
        ("end span mismatch", lambda node: node["end_span"].__setitem__(0, node["end_span"][0] - 1)),
        ("swapped branch children", lambda node: node["children"].__setitem__(1, node["children"][2])),
        ("swapped branch spans", lambda node: node["children"][1]["span"].__setitem__(0, node["children"][2]["span"][0])),
    ):
        bad = copy.deepcopy(raw)
        mutate(bad)
        expect_error(
            normalizer,
            label,
            lambda bad=bad: emit_method_if(
                projector(normalizer, source, nominal_if_else_schema=SCHEMA), bad
            ),
        )

    # A comment containing the word `else` cannot serve as the marker, and a
    # missing marker cannot be borrowed from a child span.
    forged_source = b"if check\n  left # else is only a comment\n  right\nend"
    forged_source, forged_tree = if_tree(forged_source)
    expect_error(
        normalizer,
        "comment marker forgery",
        lambda: emit_method_if(
            projector(normalizer, forged_source, nominal_if_else_schema=SCHEMA), forged_tree
        ),
    )
    # An end-looking substring inside an unterminated separator comment cannot
    # be borrowed as the control's closing token.
    forged_end_source, forged_end_tree = if_tree(b"if check\n  left\nelse\n  right\n# end")
    expect_error(
        normalizer,
        "comment end forgery",
        lambda: emit_method_if(
            projector(normalizer, forged_end_source, nominal_if_else_schema=SCHEMA),
            forged_end_tree,
        ),
    )

    # Words inside comments are harmless when the actual markers occur after
    # the comment's newline and own their respective source bytes.
    comment_source, comment_tree = if_tree(
        b"if check # else\n  left # end\nelse # end\n  right # else\nend"
    )
    comment_projector = projector(normalizer, comment_source, nominal_if_else_schema=SCHEMA)
    comment_projected = emit_method_if(comment_projector, comment_tree).node
    require(
        comment_projected["fields"]["else_location"] == comment_projector.positions.at(
            comment_source.index(b"\nelse") + 1
        ),
        "comments may contain marker words when the real else token follows on a later line",
    )

    omitted_source, omitted_tree = if_tree(b"if check\n  left\n  right\nend")
    expect_error(
        normalizer,
        "omitted else marker",
        lambda: emit_method_if(
            projector(normalizer, omitted_source, nominal_if_else_schema=SCHEMA), omitted_tree
        ),
    )
    for denied_context in ("expression", "nominal", "method-block-statement"):
        expect_error(
            normalizer,
            f"wrong owner context {denied_context}",
            lambda denied_context=denied_context: projector(
                normalizer, source, nominal_if_else_schema=SCHEMA
            ).emit(raw, context=denied_context, nominal_if_else_statement=True),
        )

    # A FunctionDef uses the same method-statement rendering context internally,
    # but must not inherit nominal MethodDef authority for this selector.
    function_source = (
        b"def inspect() : Int32\n"
        b"  if check\n"
        b"    left\n"
        b"  else\n"
        b"    right\n"
        b"  end\n"
        b"end"
    )
    function = function_with_explicit_else(function_source)
    expect_error(
        normalizer,
        "FunctionDef body cannot borrow nominal MethodDef else permission",
        lambda: projector(
            normalizer, function_source, nominal_if_else_schema=SCHEMA
        ).project(function),
    )

    # The same receiver MethodDef remains excluded when nested in a visibility
    # wrapper, whose MethodDef is emitted through visibility-method context.
    visibility_source = (
        b"class Widget\n"
        b"  private def self.build : Int32\n"
        b"    if check\n"
        b"      left\n"
        b"    else\n"
        b"      right\n"
        b"    end\n"
        b"  end\n"
        b"end"
    )
    visibility_method = receiver_method_with_explicit_else(visibility_source)
    visibility_start = visibility_source.index(b"private")
    visibility_modifier = raw_node(
        7,
        "VisibilityModifier",
        (visibility_start, visibility_method["span"][1]),
        [visibility_method],
        visibility="Private",
    )
    visibility_name_start = visibility_source.index(b"Widget")
    visibility_path = raw_node(
        1,
        "Path",
        (visibility_name_start, visibility_name_start + len(b"Widget")),
        [raw_node(2, "PathSegment", (visibility_name_start, visibility_name_start + len(b"Widget")), name="Widget")],
    )
    visibility_class_end = visibility_source.rindex(b"end")
    visibility_class = renumber_refs(raw_node(
        0,
        "ClassDef",
        (0, len(visibility_source)),
        [
            visibility_path,
            raw_node(8, "NominalBody", tuple(visibility_modifier["span"]), [visibility_modifier]),
        ],
        end_span=[visibility_class_end, visibility_class_end + len(b"end")],
    ))
    expect_error(
        normalizer,
        "visibility-wrapped MethodDef cannot borrow direct nominal else permission",
        lambda: projector(
            normalizer, visibility_source, nominal_if_else_schema=SCHEMA
        ).project(visibility_class),
    )

    # Required block separators cannot be replaced with horizontal whitespace.
    for label, gap_source, rejection in (
        (
            "horizontal-only condition/then gap",
            b"if check   left\nelse\n  right\nend",
            "If condition/then boundary lacks a required newline or semicolon",
        ),
        (
            "horizontal-only else/body gap",
            b"if check\n  left\nelse   right\nend",
            "If else marker/body boundary lacks a required newline or semicolon",
        ),
        (
            "horizontal-only then/else gap",
            b"if check\n  left else\n  right\nend",
            "If then/else boundary lacks a required newline or semicolon",
        ),
        (
            "horizontal-only else-body/end gap",
            b"if check\n  left\nelse\n  right end",
            "If else body/end boundary lacks a required newline or semicolon",
        ),
    ):
        gap_source, gap_tree = if_tree(gap_source)
        expect_error_message(
            normalizer,
            label,
            rejection,
            lambda gap_source=gap_source, gap_tree=gap_tree: emit_method_if(
                projector(normalizer, gap_source, nominal_if_else_schema=SCHEMA), gap_tree
            ),
        )

    adjacent_condition_source, adjacent_condition_tree = if_tree_with_adjacent_condition_then()
    expect_error_message(
        normalizer,
        "zero-width condition/then gap with distinct source-owned leaves",
        "If condition/then boundary lacks a required newline or semicolon",
        lambda: emit_method_if(
            projector(normalizer, adjacent_condition_source, nominal_if_else_schema=SCHEMA),
            adjacent_condition_tree,
        ),
    )
    adjacent_else_source, adjacent_else_tree = if_tree_with_adjacent_else_body()
    expect_error_message(
        normalizer,
        "zero-width else/body gap with source-owned keyword and literal",
        "If else marker/body boundary lacks a required newline or semicolon",
        lambda: emit_method_if(
            projector(normalizer, adjacent_else_source, nominal_if_else_schema=SCHEMA),
            adjacent_else_tree,
        ),
    )

    # Empty then retains the parser's zero-width Nop policy, anchored at the
    # exact else token; the else body remains required and nonempty.
    empty_then_source = b"if check\nelse\n  right\nend"
    empty_else_start = empty_then_source.index(b"else")
    empty_then_end = empty_then_source.rindex(b"end")
    empty_check = empty_then_source.index(b"check")
    empty_right = empty_then_source.index(b"right")
    empty_then = raw_node(2, "Nop", (empty_else_start, empty_else_start))
    empty_tree = raw_node(
        0,
        "If",
        (0, len(empty_then_source)),
        [
            raw_node(
                1,
                "Call",
                (empty_check, empty_check + len(b"check")),
                name="check",
                name_span=[empty_check, empty_check + len(b"check")],
                call_form="Implicit",
            ),
            empty_then,
            raw_node(
                3,
                "Call",
                (empty_right, empty_right + len(b"right")),
                name="right",
                name_span=[empty_right, empty_right + len(b"right")],
                call_form="Implicit",
            ),
        ],
        end_span=[empty_then_end, empty_then_end + len(b"end")],
    )
    empty_projector = projector(normalizer, empty_then_source, nominal_if_else_schema=SCHEMA)
    empty_projected = emit_method_if(empty_projector, empty_tree).node
    require(
        empty_projected["children"][1]["node"]["kind"] == "Crystal::Nop",
        "empty then must preserve Pin's Nop child in its source-ordered slot",
    )
    moved_empty_tree = copy.deepcopy(empty_tree)
    moved_empty_tree["children"][1]["span"] = [empty_then_end, empty_then_end]
    expect_error(
        normalizer,
        "empty then Nop must be anchored at else, not end",
        lambda: emit_method_if(
            projector(normalizer, empty_then_source, nominal_if_else_schema=SCHEMA),
            moved_empty_tree,
        ),
    )

    # Pin field-schema validation must distinguish absent else from a valid
    # location object, and reject malformed location metadata.
    pin_if = {
        "kind": "Crystal::If",
        "fields": {"ternary": False, "else_location": selected.positions.at(marker)},
        "children": [],
    }
    normalizer.SourceSpanProjector.validate_pin_ast_field_schema(
        pin_if, "generic-types-v2", nominal_if_else_schema=SCHEMA
    )
    for bad_location in ("else", {"byte_offset": marker}, {"filename": "<source>", "line": True, "column": 2, "byte_offset": marker}):
        bad_pin = copy.deepcopy(pin_if)
        bad_pin["fields"]["else_location"] = bad_location
        expect_error(
            normalizer,
            "malformed Pin else_location",
            lambda bad_pin=bad_pin: normalizer.SourceSpanProjector.validate_pin_ast_field_schema(
                bad_pin, "generic-types-v2", nominal_if_else_schema=SCHEMA
            ),
        )
    require(
        normalizer.first_difference(
            projected,
            {**projected, "fields": {**projected["fields"], "else_location": selected.positions.at(marker + 1)}},
        )
        is not None,
        "Pin else_location mismatch must remain visible in full-AST comparison",
    )

    print("source-span nominal-if-else checker passed")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except CheckError as error:
        print(error, file=sys.stderr)
        raise SystemExit(1)
