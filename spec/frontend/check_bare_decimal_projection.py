#!/usr/bin/env python3
"""Contract checker for source-authentic bare signed-decimal projection.

This checks isolated NumberLiteral projections only. A range-dot control proves
that the literal slice is not rejected by a blanket dot rule; it does not prove
that the scanner or parser admits a complete range expression.
"""
from __future__ import annotations

import copy
import importlib.util
from pathlib import Path
import sys
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"


class CheckFailure(AssertionError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckFailure(message)


def load_normalizer():
    spec = importlib.util.spec_from_file_location(
        "bare_decimal_normalizer_under_test", NORMALIZER_PATH
    )
    if spec is None or spec.loader is None:
        raise CheckFailure("could not load the fixed SourceSpan normalizer")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def candidate_literal(
    spelling: str,
    normalized_value: str,
    payload_value: int,
    *,
    payload_kind: str = "Decimal",
    span: list[int] | None = None,
    source_bytes: bytes | None = None,
) -> tuple[bytes, dict[str, Any]]:
    spelling_bytes = spelling.encode("utf-8")
    source = spelling_bytes if source_bytes is None else source_bytes
    return source, {
        "ref": 0,
        "kind": "NumberLiteral",
        "span": span if span is not None else [0, len(spelling_bytes)],
        "value": normalized_value,
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": [],
        "integer_literal": {
            "kind": payload_kind,
            "raw_spelling": spelling,
            "value": payload_value,
        },
    }


def project(normalizer: Any, source: bytes, raw: dict[str, Any]) -> dict[str, Any]:
    projector = normalizer.SourceSpanProjector(
        source,
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
    )
    return projector.emit(copy.deepcopy(raw), context="expression").node


def must_reject(normalizer: Any, source: bytes, raw: dict[str, Any], label: str) -> None:
    try:
        project(normalizer, source, raw)
    except normalizer.ProjectionError:
        return
    raise CheckFailure(f"semantic projection accepted {label}")


def expected_kind(value: int) -> str:
    return "i32" if -(2**31) <= value < 2**31 else "i64"


def check_positive(normalizer: Any) -> int:
    cases = (
        ("0", "0", 0),
        ("42", "42", 42),
        ("+1", "+1", 1),
        ("20_000", "20000", 20_000),
        ("+20_000", "+20000", 20_000),
        ("-20_000", "-20000", -20_000),
        ("+0", "+0", 0),
        ("-0", "-0", 0),
        ("2147483647", "2147483647", 2**31 - 1),
        ("-2147483648", "-2147483648", -(2**31)),
        ("2147483648", "2147483648", 2**31),
        ("-2147483649", "-2147483649", -(2**31) - 1),
        ("9223372036854775807", "9223372036854775807", 2**63 - 1),
        ("+9_223_372_036_854_775_807", "+9223372036854775807", 2**63 - 1),
        ("-9223372036854775808", "-9223372036854775808", -(2**63)),
        ("-9_223_372_036_854_775_808", "-9223372036854775808", -(2**63)),
    )
    for spelling, normalized, payload in cases:
        source, raw = candidate_literal(spelling, normalized, payload)
        node = project(normalizer, source, raw)
        require(node["kind"] == "Crystal::NumberLiteral", f"{spelling}: changed Pin node kind")
        expected_fields = {"value": normalized, "number_kind": expected_kind(payload)}
        require(
            node["fields"] == expected_fields,
            f"{spelling}: projected fields differ: {node['fields']!r}",
        )

    return len(cases)


def check_semantic_refusals(normalizer: Any) -> int:
    refusals: list[tuple[str, bytes, dict[str, Any]]] = []

    # Source, raw spelling, normalized value, and typed payload must agree.
    source, raw = candidate_literal(
        "12345", "12345", 12_345, span=[0, 6], source_bytes=b"12_345"
    )
    refusals.append(("raw spelling/source disagreement", source, raw))

    source, raw = candidate_literal(
        "12_345", "12345", 12_345, span=[0, 5], source_bytes=b"12_345"
    )
    refusals.append(("span that omits the final source byte", source, raw))

    source, raw = candidate_literal("+1_000", "1000", 1_000)
    refusals.append(("normalized value that drops the authored plus", source, raw))

    source, raw = candidate_literal("1_000", "1_000", 1_000)
    refusals.append(("normalized value that retains a separator", source, raw))

    source, raw = candidate_literal("42", "42", 42)
    raw["integer_literal"]["value"] = 43
    refusals.append(("payload value disagreement", source, raw))

    source, raw = candidate_literal("42", "42", 42, payload_kind="HexUInt8")
    refusals.append(("non-Decimal payload kind for a bare decimal token", source, raw))

    for spelling, normalized, payload in (
        ("01", "01", 1),
        ("0_0", "00", 0),
        ("1__0", "10", 10),
        ("1_", "1", 1),
        ("_1", "1", 1),
    ):
        source, raw = candidate_literal(spelling, normalized, payload)
        refusals.append(("noncanonical or malformed separator spelling", source, raw))

    for spelling, normalized, payload in (
        ("9223372036854775808", "9223372036854775808", 2**63),
        ("9_223_372_036_854_775_808", "9223372036854775808", 2**63),
        ("-9223372036854775809", "-9223372036854775809", -(2**63) - 1),
        ("-9_223_372_036_854_775_809", "-9223372036854775809", -(2**63) - 1),
    ):
        source, raw = candidate_literal(spelling, normalized, payload)
        refusals.append(("signed value outside Int64", source, raw))

    for label, source_bytes, span, spelling in (
        ("omitted leading plus sign", b"+1", [1, 2], "1"),
        ("omitted leading minus sign", b"-20_000", [1, 7], "20_000"),
        ("omitted unary plus after opening delimiter", b"(+1)", [2, 3], "1"),
        ("omitted inner unary plus in -+2", b"-+2", [2, 3], "2"),
        ("omitted inner unary minus in +-2", b"+-2", [2, 3], "2"),
        ("omitted grouped inner unary plus in -+2_000", b"-+2_000", [2, 7], "2_000"),
        ("omitted grouped inner unary minus in +-2_000", b"+-2_000", [2, 7], "2_000"),
        ("omitted unary plus after return keyword", b"return +1", [8, 9], "1"),
        ("omitted unary plus after if keyword", b"if +1", [4, 5], "1"),
        ("omitted unary minus after return keyword", b"return -20_000", [8, 14], "20_000"),
        ("ASCII identifier prefix", b"x1", [1, 2], "1"),
        ("ASCII identifier suffix", b"1x", [0, 1], "1"),
        ("decimal digit continuation", b"12", [0, 1], "1"),
        ("exponent continuation", b"1e3", [0, 1], "1"),
        ("explicit _i64 suffix continuation", b"1_i64", [0, 1], "1"),
        ("explicit _u64 suffix continuation", b"1_u64", [0, 1], "1"),
        ("Unicode identifier prefix", "é1".encode("utf-8"), [2, 3], "1"),
        ("Unicode identifier suffix", "1é".encode("utf-8"), [0, 1], "1"),
        ("Unicode non-XID continuation", "1💩".encode("utf-8"), [0, 1], "1"),
        ("fractional-token prefix", b"12_345.5", [0, 6], "12_345"),
        ("fractional-token interior slice", b"1.12_345", [2, 8], "12_345"),
    ):
        source, raw = candidate_literal(
            spelling,
            spelling.replace("_", ""),
            int(spelling.replace("_", "")),
            span=span,
            source_bytes=source_bytes,
        )
        refusals.append((label, source, raw))

    for label, source, raw in refusals:
        must_reject(normalizer, source, raw, label)
    return len(refusals)


def check_boundary_controls(normalizer: Any) -> tuple[int, int]:
    # A literal immediately before a member dot remains a complete numeric
    # slice. The range row has the same narrow projection-only meaning: range
    # punctuation remains opaque to the scanner, and this does not assert that
    # a complete range expression is supported.
    allowed = (
        ("member-access dot", b"12.method", [0, 2], "12", 12),
        ("range punctuation after literal slice", b"12..3", [0, 2], "12", 12),
        ("range punctuation before grouped literal slice", b"1..12_345", [3, 9], "12_345", 12_345),
        ("inequality operator after literal slice", b"1!=2", [0, 1], "1", 1),
        ("binary subtraction RHS", b"1-2", [2, 3], "2", 2),
        ("inner unary plus in -+2", b"-+2", [1, 3], "+2", 2),
        ("inner unary minus in +-2", b"+-2", [1, 3], "-2", -2),
        ("grouped inner unary plus in -+2_000", b"-+2_000", [1, 7], "+2_000", 2_000),
        ("grouped inner unary minus in +-2_000", b"+-2_000", [1, 7], "-2_000", -2_000),
        ("unary-not operand", b"!1", [1, 2], "1", 1),
        ("binary addition RHS after identifier", b"x+2", [2, 3], "2", 2),
        ("binary addition RHS", b"1+2", [2, 3], "2", 2),
        ("binary addition after true value keyword", b"true+2", [5, 6], "2", 2),
        ("binary addition after false value keyword", b"false+2", [6, 7], "2", 2),
        ("binary addition after nil value keyword", b"nil+2", [4, 5], "2", 2),
        ("binary addition after self value keyword", b"self+2", [5, 6], "2", 2),
        ("signed subtraction RHS", b"1--2_000", [2, 8], "-2_000", -2_000),
    )
    for label, source_bytes, span, spelling, payload in allowed:
        normalized = spelling.replace("_", "")
        source, raw = candidate_literal(
            spelling, normalized, payload, span=span, source_bytes=source_bytes
        )
        node = project(normalizer, source, raw)
        require(
            node["fields"] == {"value": normalized, "number_kind": "i32"},
            f"{label}: valid literal-slice projection changed: {node['fields']!r}",
        )

    # The pre-existing suffixed forms are controls only; this checker does not
    # modify or broaden either branch.
    i64_source, i64_raw = candidate_literal("42_i64", "42", 42)
    require(
        project(normalizer, i64_source, i64_raw)["fields"]
        == {"value": "42", "number_kind": "i64"},
        "explicit _i64 control changed",
    )
    u64_source, u64_raw = candidate_literal(
        "42_u64", "42", 42, payload_kind="DecimalUInt64"
    )
    require(
        project(normalizer, u64_source, u64_raw)["fields"]
        == {"value": "42", "number_kind": "u64"},
        "explicit _u64 control changed",
    )
    return len(allowed), 2


def main() -> int:
    normalizer = load_normalizer()
    positive_count = check_positive(normalizer)
    refusal_count = check_semantic_refusals(normalizer)
    boundary_controls, suffix_controls = check_boundary_controls(normalizer)
    print(
        "PASS bare signed-decimal SourceSpan projection: "
        f"{positive_count} positive rows, {refusal_count} semantic/boundary refusals, "
        f"{boundary_controls} boundary controls, {suffix_controls} frozen suffix controls"
    )
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as error:
        print(f"FAIL bare signed-decimal projection: {error}", file=sys.stderr)
        raise SystemExit(1)
