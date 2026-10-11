#!/usr/bin/env python3
"""Focused guards for the explicitly selected raw CharLiteral projection."""

from __future__ import annotations

import importlib.util
from pathlib import Path
import sys
from typing import Any, Callable


ROOT = Path(__file__).resolve().parents[2]


def load_module(path: Path, name: str) -> Any:
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise AssertionError(f"cannot load {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


projection = load_module(
    ROOT / "tools/candidate/source_span_raw_char_literal_projection.py",
    "raw_char_literal_projection_under_test",
)
normalizer = load_module(
    ROOT / "tools/candidate/source_span_pin_normalizer.py",
    "raw_char_literal_pin_normalizer_under_test",
)


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def expect_projection_error(label: str, action: Callable[[], Any]) -> None:
    try:
        action()
    except projection.RawCharLiteralProjectionError:
        return
    raise AssertionError(f"{label}: malformed raw CharLiteral projection input was accepted")


def expect_normalizer_error(label: str, action: Callable[[], Any]) -> None:
    try:
        action()
    except normalizer.ProjectionError:
        return
    raise AssertionError(f"{label}: malformed Pin CharLiteral AST was accepted")


def test_selector_tuple() -> None:
    require(
        projection.validate_profile_tuple(
            profile="source-span",
            raw_char_literal_schema="raw-char-literal-v1",
            def_field_schema="call-block-full-ast-v1",
            ast_field_schema="generic-types-v2",
            projection_profile=None,
            other_selectors={"block_parameter_schema": None, "union_type_schema": None},
        ),
        "the selected full-AST raw CharLiteral tuple was refused",
    )
    expect_projection_error(
        "legacy Def schema",
        lambda: projection.validate_profile_tuple(
            profile="source-span",
            raw_char_literal_schema="raw-char-literal-v1",
            def_field_schema="legacy-v1",
            ast_field_schema="generic-types-v2",
        ),
    )
    expect_projection_error(
        "comparison-only profile composition",
        lambda: projection.validate_profile_tuple(
            profile="source-span",
            raw_char_literal_schema="raw-char-literal-v1",
            def_field_schema="call-block-full-ast-v1",
            ast_field_schema="generic-types-v2",
            projection_profile="some-other-profile",
        ),
    )
    expect_projection_error(
        "unknown raw CharLiteral selector",
        lambda: projection.validate_profile_tuple(
            profile="source-span",
            raw_char_literal_schema="raw-char-literal-v99",
            def_field_schema="call-block-full-ast-v1",
            ast_field_schema="generic-types-v2",
        ),
    )
    expect_projection_error(
        "selector composition",
        lambda: projection.validate_profile_tuple(
            profile="source-span",
            raw_char_literal_schema="raw-char-literal-v1",
            def_field_schema="call-block-full-ast-v1",
            ast_field_schema="generic-types-v2",
            other_selectors={"union_type_schema": "union-type-v1"},
        ),
    )


def test_raw_scalar_binding() -> None:
    require(
        projection.codepoint_for_raw_source(b"'!'", (0, 3), "!") == ord("!"),
        "ASCII scalar did not map to its source-owned codepoint",
    )
    require(
        projection.codepoint_for_raw_source("'π'".encode("utf-8"), (0, 4), "π") == ord("π"),
        "multibyte scalar did not bind its quote-inclusive byte span",
    )
    expect_projection_error("wrong source value", lambda: projection.codepoint_for_raw_source(b"'!'", (0, 3), "?"))
    expect_projection_error("partial quote span", lambda: projection.codepoint_for_raw_source(b"'!'", (1, 2), "!"))
    expect_projection_error("boolean span bound", lambda: projection.codepoint_for_raw_source(b"'!'", (False, 3), "!"))
    expect_projection_error("noninteger span bound", lambda: projection.codepoint_for_raw_source(b"'!'", (0, 3.0), "!"))
    expect_projection_error("non-tuple span", lambda: projection.codepoint_for_raw_source(b"'!'", [0, 3], "!"))
    expect_projection_error("NUL", lambda: projection.codepoint_for_raw_source(b"'\0'", (0, 3), "\0"))
    expect_projection_error(
        "escaped NUL spelling",
        lambda: projection.codepoint_for_raw_source(b"'\\0'", (0, 4), "\0"),
    )
    expect_projection_error("line feed projection", lambda: projection.codepoint_for_raw_source(b"'\n'", (0, 3), "\n"))
    expect_projection_error("carriage return projection", lambda: projection.codepoint_for_raw_source(b"'\r'", (0, 3), "\r"))
    expect_projection_error("escaped spelling", lambda: projection.codepoint_for_raw_source(b"'\\n'", (0, 4), "\n"))
    expect_projection_error("unpaired surrogate", lambda: projection.codepoint_for_raw_source(b"'?'", (0, 3), "\ud800"))


def test_pin_leaf_contract() -> None:
    valid = {
        "kind": "Crystal::CharLiteral",
        "fields": {"value": {"$char": ord("!")}},
        "children": [],
        "name_location": None,
    }
    normalizer.SourceSpanProjector.validate_pin_char_literal_schema(valid, "raw-char-literal-v1")
    expect_normalizer_error(
        "missing selector",
        lambda: normalizer.SourceSpanProjector.validate_pin_char_literal_schema(valid, None),
    )
    expect_normalizer_error(
        "missing AST object",
        lambda: normalizer.SourceSpanProjector.validate_pin_char_literal_schema(None, "raw-char-literal-v1"),
    )
    for label, fields, children in (
        ("extra metadata", {"value": {"$char": ord("!")}, "doc": None}, []),
        ("boolean codepoint", {"value": {"$char": True}}, []),
        ("surrogate codepoint", {"value": {"$char": 0xD800}}, []),
        ("child on leaf", {"value": {"$char": ord("!")}}, [{"kind": "Crystal::Nop"}]),
    ):
        malformed = {**valid, "fields": fields, "children": children}
        expect_normalizer_error(
            label,
            lambda malformed=malformed: normalizer.SourceSpanProjector.validate_pin_char_literal_schema(
                malformed, "raw-char-literal-v1"
            ),
        )


def main() -> None:
    test_selector_tuple()
    test_raw_scalar_binding()
    test_pin_leaf_contract()
    print("raw CharLiteral projection controls: PASS")


if __name__ == "__main__":
    main()
