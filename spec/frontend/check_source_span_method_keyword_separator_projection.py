#!/usr/bin/env python3
"""Falsifiers for the opt-in method ``*,`` Pin-AST projection."""

from __future__ import annotations

import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import sys
from typing import Any, Callable


ROOT = Path(__file__).resolve().parents[2]
HELPER_PATH = ROOT / "tools/candidate/source_span_method_keyword_separator_projection.py"
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
FIXTURES = (
    ROOT / "spec/frontend/fixtures/parser_source_span_full_file/method_keyword_separator_ordinary.json",
    ROOT / "spec/frontend/fixtures/parser_source_span_full_file/method_keyword_separator_typed_ivar.json",
)


def load_module(path: Path, name: str) -> Any:
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise AssertionError(f"cannot load {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


projection = load_module(HELPER_PATH, "method_keyword_separator_projection_under_test")
normalizer = load_module(NORMALIZER_PATH, "method_keyword_separator_pin_normalizer_under_test")


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def expect_projection_error(label: str, action: Callable[[], Any]) -> None:
    try:
        action()
    except projection.MethodKeywordSeparatorProjectionError:
        return
    raise AssertionError(f"{label}: malformed keyword-separator projection input was accepted")


def expect_normalizer_error(label: str, action: Callable[[], Any]) -> None:
    try:
        action()
    except normalizer.ProjectionError:
        return
    raise AssertionError(f"{label}: malformed keyword-separator Pin AST was accepted")


def find_marker(ast: dict[str, Any]) -> dict[str, Any]:
    pending: list[Any] = [ast]
    definitions: list[dict[str, Any]] = []
    while pending:
        current = pending.pop()
        if type(current) is dict:
            if current.get("kind") == "Crystal::Def":
                definitions.append(current)
            pending.extend(current.values())
        elif type(current) is list:
            pending.extend(current)

    markers: list[dict[str, Any]] = []
    for definition in definitions:
        children = definition.get("children")
        if type(children) is not list:
            continue
        for child in children:
            node = child.get("node") if type(child) is dict else None
            if projection._is_pin_marker_identity(node):
                markers.append(node)
    require(len(markers) == 1, "fixture must contain exactly one direct Def marker sentinel")
    return markers[0]


def fixture_documents() -> list[tuple[dict[str, Any], bytes, dict[str, Any]]]:
    documents: list[tuple[dict[str, Any], bytes, dict[str, Any]]] = []
    for path in FIXTURES:
        fixture = json.loads(path.read_text())
        source = fixture["source"].encode("utf-8")
        ast = fixture["pin"]["ast"]
        documents.append((fixture, source, ast))
    return documents


def test_candidate_leaf_and_gap() -> None:
    source = b"*"
    marker = {
        "ref": 0,
        "kind": "MethodKeywordSeparator",
        "span": [0, 1],
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": [],
    }
    require(projection.validate_candidate_marker(source, marker) == (0, 1), "exact candidate marker refused")
    for extra_key, extra_value in (
        ("name", None),
        ("block_parameters", []),
        ("header_span", [0, 1]),
    ):
        malformed = {**marker, extra_key: extra_value}
        expect_projection_error(
            f"candidate extra {extra_key}",
            lambda malformed=malformed: projection.validate_candidate_marker(source, malformed),
        )
    require(projection.marker_suffix_gap(b" \t,\t\n "), "horizontal trivia/tab marker corridor refused")
    for invalid in (b"\n, value", b" # comment\n, value", b" , # comment\n value", b" value"):
        require(not projection.marker_suffix_gap(invalid), f"invalid marker corridor accepted: {invalid!r}")


def test_fixture_projection_and_legacy_refusal() -> None:
    for fixture, source, ast in fixture_documents():
        require(
            fixture.get("source_sha256") == hashlib.sha256(source).hexdigest(),
            "fixture source digest mismatch",
        )
        marker = find_marker(ast)
        marker_start = marker["location"]["byte_offset"]
        require(source[marker_start:marker_start + 1] == b"*", "Pin marker location does not point to source star")
        projection.validate_pin_ast(ast, source, projection.METHOD_KEYWORD_SEPARATOR_SCHEMA)
        normalizer.SourceSpanProjector.validate_pin_ast_field_schema(
            ast,
            "generic-types-v2",
            method_keyword_separator_schema=projection.METHOD_KEYWORD_SEPARATOR_SCHEMA,
            source_bytes=source,
        )

        # The old API intentionally has no source_bytes parameter. It must
        # still reject marker-bearing trees rather than silently ignoring the
        # new AST shape.
        expect_projection_error(
            "legacy helper without source bytes",
            lambda ast=ast: projection.validate_pin_ast(ast, None, None),
        )
        expect_normalizer_error(
            "legacy SourceSpanProjector API without source bytes",
            lambda ast=ast: normalizer.SourceSpanProjector.validate_pin_ast_field_schema(
                ast, "generic-types-v2"
            ),
        )
        expect_normalizer_error(
            "selected schema without source bytes",
            lambda ast=ast: normalizer.SourceSpanProjector.validate_pin_ast_field_schema(
                ast,
                "generic-types-v2",
                method_keyword_separator_schema=projection.METHOD_KEYWORD_SEPARATOR_SCHEMA,
            ),
        )

        for field in ("has_default_value", "has_restriction", "has_annotations"):
            legacy_mutation = copy.deepcopy(ast)
            selected_mutation = copy.deepcopy(ast)
            find_marker(legacy_mutation)["fields"][field] = True
            find_marker(selected_mutation)["fields"][field] = True
            expect_projection_error(
                f"legacy marker identity survives {field} mutation",
                lambda legacy_mutation=legacy_mutation: projection.validate_pin_ast(
                    legacy_mutation, None, None
                ),
            )
            expect_projection_error(
                f"selected marker rejects {field} mutation",
                lambda selected_mutation=selected_mutation, source=source: projection.validate_pin_ast(
                    selected_mutation, source, projection.METHOD_KEYWORD_SEPARATOR_SCHEMA
                ),
            )
            expect_normalizer_error(
                f"legacy normalizer rejects {field} mutation",
                lambda legacy_mutation=legacy_mutation: normalizer.SourceSpanProjector.validate_pin_ast_field_schema(
                    legacy_mutation, "generic-types-v2"
                ),
            )
            expect_normalizer_error(
                f"selected normalizer rejects {field} mutation",
                lambda selected_mutation=selected_mutation, source=source: normalizer.SourceSpanProjector.validate_pin_ast_field_schema(
                    selected_mutation,
                    "generic-types-v2",
                    method_keyword_separator_schema=projection.METHOD_KEYWORD_SEPARATOR_SCHEMA,
                    source_bytes=source,
                ),
            )

        extra_metadata = copy.deepcopy(ast)
        find_marker(extra_metadata)["unexpected"] = None
        expect_projection_error(
            "Pin marker extra field",
            lambda: projection.validate_pin_ast(
                extra_metadata, source, projection.METHOD_KEYWORD_SEPARATOR_SCHEMA
            ),
        )


def test_profile_tuple() -> None:
    require(
        projection.validate_profile_tuple(
            profile="source-span",
            method_keyword_separator_schema=projection.METHOD_KEYWORD_SEPARATOR_SCHEMA,
            def_field_schema="call-block-full-ast-v1",
            ast_field_schema="generic-types-v2",
        ),
        "selected method keyword separator profile refused",
    )
    expect_projection_error(
        "wrong AST profile",
        lambda: projection.validate_profile_tuple(
            profile="source-span",
            method_keyword_separator_schema=projection.METHOD_KEYWORD_SEPARATOR_SCHEMA,
            def_field_schema="call-block-full-ast-v1",
            ast_field_schema="generic-types-v2",
            projection_profile="other-profile",
        ),
    )
    expect_projection_error(
        "unselected other projection",
        lambda: projection.validate_profile_tuple(
            profile="source-span",
            method_keyword_separator_schema=projection.METHOD_KEYWORD_SEPARATOR_SCHEMA,
            def_field_schema="call-block-full-ast-v1",
            ast_field_schema="generic-types-v2",
            other_selectors={"union_type_schema": "union-type-v1"},
        ),
    )


def main() -> None:
    test_candidate_leaf_and_gap()
    test_fixture_projection_and_legacy_refusal()
    test_profile_tuple()
    print("method keyword separator projection controls: PASS (2 Pin fixtures; exact marker, closed legacy schema)")


if __name__ == "__main__":
    main()
