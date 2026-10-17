#!/usr/bin/env python3
"""Check semantic SourceSpan projection for explicit decimal _i64 literals."""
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
    spec = importlib.util.spec_from_file_location("decimal_i64_normalizer_under_test", NORMALIZER_PATH)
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
    spelling_bytes = spelling.encode("ascii")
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


def check_positive(normalizer: Any) -> int:
    cases = (
        ("0_i64", "0", 0),
        ("+1_i64", "+1", 1),
        ("65_536_i64", "65536", 65536),
        ("+1_000_i64", "+1000", 1000),
        ("-0_i64", "-0", 0),
        ("-1_i64", "-1", -1),
        ("-9223372036854775808_i64", "-9223372036854775808", -(2**63)),
        ("9223372036854775807_i64", "9223372036854775807", 2**63 - 1),
        (
            "-9_2_2_3_3_7_2_0_3_6_8_5_4_7_7_5_8_0_8_i64",
            "-9223372036854775808",
            -(2**63),
        ),
        (
            "+9_2_2_3_3_7_2_0_3_6_8_5_4_7_7_5_8_0_7_i64",
            "+9223372036854775807",
            2**63 - 1,
        ),
    )
    for spelling, normalized, payload in cases:
        source, raw = candidate_literal(spelling, normalized, payload)
        node = project(normalizer, source, raw)
        require(node["kind"] == "Crystal::NumberLiteral", f"{spelling}: changed Pin node kind")
        require(
            node["fields"] == {"value": normalized, "number_kind": "i64"},
            f"{spelling}: projection did not preserve Pin value/kind: {node['fields']!r}",
        )

    # The established controls prove explicit _i64 does not change bare
    # Decimal or DecimalUInt64 projection.
    bare_source, bare = candidate_literal("42", "42", 42)
    bare["integer_literal"]["raw_spelling"] = "42"
    require(
        project(normalizer, bare_source, bare)["fields"] == {"value": "42", "number_kind": "i32"},
        "bare Decimal no longer projects as i32",
    )
    u64_source, u64 = candidate_literal("42_u64", "42", 42, payload_kind="DecimalUInt64")
    require(
        project(normalizer, u64_source, u64)["fields"] == {"value": "42", "number_kind": "u64"},
        "DecimalUInt64 no longer projects as u64",
    )
    return len(cases) + 2


def check_semantic_mutants(normalizer: Any) -> int:
    source, original = candidate_literal("+1_i64", "+1", 1)
    mutants: list[tuple[str, bytes, dict[str, Any]]] = []

    raw_mismatch = copy.deepcopy(original)
    raw_mismatch["integer_literal"]["raw_spelling"] = "1_i64"
    mutants.append(("raw spelling/source disagreement", source, raw_mismatch))

    grouped_source, grouped_original = candidate_literal("65_536_i64", "65536", 65536)
    grouped_raw_mismatch = copy.deepcopy(grouped_original)
    grouped_raw_mismatch["integer_literal"]["raw_spelling"] = "65536_i64"
    mutants.append(("grouped raw spelling/source disagreement", grouped_source, grouped_raw_mismatch))

    value_mismatch = copy.deepcopy(original)
    value_mismatch["value"] = "1"
    mutants.append(("normalized node value that drops the explicit plus", source, value_mismatch))

    grouped_plus_source, grouped_plus = candidate_literal("+1_000_i64", "+1000", 1000)
    grouped_value_mismatch = copy.deepcopy(grouped_plus)
    grouped_value_mismatch["value"] = "1000"
    mutants.append(("grouped normalized node value that drops the explicit plus", grouped_plus_source, grouped_value_mismatch))

    payload_mismatch = copy.deepcopy(original)
    payload_mismatch["integer_literal"]["value"] = 2
    mutants.append(("decoded Int64 payload disagreement", source, payload_mismatch))

    grouped_payload_mismatch = copy.deepcopy(grouped_original)
    grouped_payload_mismatch["integer_literal"]["value"] = 65537
    mutants.append(("grouped decoded Int64 payload disagreement", grouped_source, grouped_payload_mismatch))

    kind_mismatch = copy.deepcopy(original)
    kind_mismatch["integer_literal"]["kind"] = "HexUInt8"
    mutants.append(("non-Decimal payload kind for an _i64 source token", source, kind_mismatch))

    grouped_kind_mismatch = copy.deepcopy(grouped_original)
    grouped_kind_mismatch["integer_literal"]["kind"] = "HexUInt8"
    mutants.append(("non-Decimal payload kind for a grouped _i64 source token", grouped_source, grouped_kind_mismatch))

    partial_span = copy.deepcopy(original)
    partial_span["span"] = [0, len(source) - len("_i64")]
    mutants.append(("span that omits the suffix", source, partial_span))

    grouped_partial_span = copy.deepcopy(grouped_original)
    grouped_partial_span["span"] = [0, len(grouped_source) - len("_i64")]
    mutants.append(("grouped span that omits the suffix", grouped_source, grouped_partial_span))

    leading_zero_source, leading_zero = candidate_literal("01_i64", "01", 1)
    mutants.append(("noncanonical leading-zero spelling", leading_zero_source, leading_zero))

    for spelling, normalized, payload in (
        ("0_0_i64", "00", 0),
        ("1__0_i64", "10", 10),
        ("1__i64", "1", 1),
    ):
        malformed_source, malformed = candidate_literal(spelling, normalized, payload)
        mutants.append(("malformed decimal separator spelling", malformed_source, malformed))

    for spelling, normalized, payload in (
        ("9223372036854775808_i64", "9223372036854775808", 2**63),
        ("-9223372036854775809_i64", "-9223372036854775809", -(2**63) - 1),
        ("9_223_372_036_854_775_808_i64", "9223372036854775808", 2**63),
        ("-9_223_372_036_854_775_809_i64", "-9223372036854775809", -(2**63) - 1),
    ):
        out_of_range_source, out_of_range = candidate_literal(spelling, normalized, payload)
        mutants.append(("out-of-range Int64 payload", out_of_range_source, out_of_range))

    enormous = "9" * 5000 + "_i64"
    enormous_source, enormous_raw = candidate_literal(enormous, enormous, 0)
    mutants.append(("over-width decimal spelling", enormous_source, enormous_raw))

    grouped_over_width = "9_" * 20 + "9_i64"
    grouped_over_width_source, grouped_over_width_raw = candidate_literal(
        grouped_over_width,
        grouped_over_width[:-4].replace("_", ""),
        0,
    )
    mutants.append(("over-width grouped decimal spelling", grouped_over_width_source, grouped_over_width_raw))

    for label, mutant_source, mutant in mutants:
        must_reject(normalizer, mutant_source, mutant, label)
    return len(mutants)


def check_token_boundaries(normalizer: Any) -> tuple[int, int]:
    invalid = (
        ("ASCII letter suffix", b"1_i64x", [0, 5]),
        ("uppercase letter suffix", b"1_i64A", [0, 5]),
        ("digit suffix", b"1_i647", [0, 5]),
        ("underscore suffix", b"1_i64_", [0, 5]),
        ("non-ASCII suffix", "1_i64é".encode("utf-8"), [0, 5]),
        ("question-mark suffix", b"1_i64?", [0, 5]),
        ("exclamation-mark suffix", b"1_i64!", [0, 5]),
        ("ASCII identifier prefix", b"x1_i64", [1, 6]),
        ("non-ASCII identifier prefix", "é1_i64".encode("utf-8"), [2, 7]),
    )
    for label, source_bytes, span in invalid:
        source, raw = candidate_literal(
            "1_i64", "1", 1, span=span, source_bytes=source_bytes
        )
        must_reject(normalizer, source, raw, label)

    allowed = (
        ("punctuation boundary", b"1_i64."),
        ("operator boundary", b"1_i64+"),
        ("trivia boundary", b"1_i64 "),
    )
    for label, source_bytes in allowed:
        source, raw = candidate_literal("1_i64", "1", 1, source_bytes=source_bytes)
        node = project(normalizer, source, raw)
        require(
            node["fields"] == {"value": "1", "number_kind": "i64"},
            f"{label}: valid token boundary changed projection: {node['fields']!r}",
        )
    return len(invalid), len(allowed)


def main() -> int:
    normalizer = load_normalizer()
    positive_count = check_positive(normalizer)
    mutant_count = check_semantic_mutants(normalizer)
    boundary_refusals, boundary_controls = check_token_boundaries(normalizer)
    print(
        "PASS decimal _i64 SourceSpan projection: "
        f"{positive_count} positive/control cases, {mutant_count} semantic refusals, "
        f"{boundary_refusals} token-boundary refusals, {boundary_controls} boundary controls"
    )
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as error:
        print(f"FAIL decimal _i64 projection: {error}", file=sys.stderr)
        raise SystemExit(1)
