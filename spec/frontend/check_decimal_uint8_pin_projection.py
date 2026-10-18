#!/usr/bin/env python3
"""Check source-authentic DecimalUInt8 projection and boundary refusals."""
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
        "decimal_uint8_normalizer_under_test", NORMALIZER_PATH
    )
    if spec is None or spec.loader is None:
        raise CheckFailure("could not load the fixed SourceSpan normalizer")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def candidate_literal(
    source: bytes,
    spelling: str,
    value: int | bool,
    *,
    payload_kind: str = "DecimalUInt8",
    normalized_value: str | None = None,
    span: list[int] | None = None,
) -> dict[str, Any]:
    start, end = span if span is not None else (0, len(spelling.encode("utf-8")))
    return {
        "ref": 0,
        "kind": "NumberLiteral",
        "span": [start, end],
        "value": str(value) if normalized_value is None else normalized_value,
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": [],
        "integer_literal": {
            "kind": payload_kind,
            "raw_spelling": spelling,
            "value": value,
        },
    }


def project(normalizer: Any, source: bytes, raw: dict[str, Any]) -> dict[str, Any]:
    projector = normalizer.SourceSpanProjector(
        source,
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
    )
    return projector.emit(copy.deepcopy(raw), context="expression").node


def must_reject(
    normalizer: Any, source: bytes, raw: dict[str, Any], label: str
) -> None:
    try:
        project(normalizer, source, raw)
    except normalizer.ProjectionError:
        return
    raise CheckFailure(f"semantic projection accepted {label}")


def check_positives(normalizer: Any) -> int:
    for spelling, value in (("0_u8", 0), ("255_u8", 255), ("2_5_5_u8", 255)):
        source = spelling.encode("ascii")
        node = project(normalizer, source, candidate_literal(source, spelling, value))
        expected = {"value": str(value), "number_kind": "u8"}
        require(
            node["kind"] == "Crystal::NumberLiteral" and node["fields"] == expected,
            f"{spelling}: projection differs from the pinned u8 shape: {node!r}",
        )

    # Member access remains a valid boundary after the complete literal token.
    source = b"0_u8.to_s"
    member = candidate_literal(source, "0_u8", 0, span=[0, 4])
    node = project(normalizer, source, member)
    require(
        node["fields"] == {"value": "0", "number_kind": "u8"},
        f"member-access control changed: {node!r}",
    )
    return 4


def check_refusals(normalizer: Any) -> int:
    refusals: list[tuple[str, bytes, dict[str, Any]]] = []

    for spelling, value in (
        ("01_u8", 1),
        ("0_1_u8", 1),
        ("00_u8", 0),
        ("1__2_u8", 12),
        ("256_u8", 256),
        ("1_u8x", 1),
    ):
        source = spelling.encode("ascii")
        refusals.append(
            (f"malformed or out-of-range spelling {spelling}", source,
             candidate_literal(source, spelling, value))
        )

    source = b"1_u8"
    for kind in ("Decimal", "HexUInt8", "UnknownIntegerKind"):
        refusals.append(
            (f"wrong payload kind {kind}", source,
             candidate_literal(source, "1_u8", 1, payload_kind=kind))
        )

    refusals.append(
        ("boolean payload value", source,
         candidate_literal(source, "1_u8", True))
    )
    refusals.append(
        ("payload value disagrees with source spelling", b"255_u8",
         candidate_literal(b"255_u8", "255_u8", 254))
    )
    refusals.append(
        ("normalized value disagrees with source spelling", b"255_u8",
         candidate_literal(b"255_u8", "255_u8", 255, normalized_value="254"))
    )
    refusals.append(
        ("payload raw spelling disagrees with owned bytes", b"1_u8",
         candidate_literal(b"1_u8", "2_u8", 2))
    )

    # These spans forge a bare integer by slicing a decimal token or a numeric
    # continuation. The member-access positive above limits this to numeric use
    # of the dot, rather than banning dots after valid literals wholesale.
    tail_source = b"1.0_u8"
    refusals.append(
        ("fractional-token tail slice", tail_source,
         candidate_literal(tail_source, "0_u8", 0, span=[2, 6]))
    )
    prefix_source = b"0_u8.5"
    refusals.append(
        ("fractional-token prefix slice", prefix_source,
         candidate_literal(prefix_source, "0_u8", 0, span=[0, 4]))
    )

    for label, source, raw in refusals:
        must_reject(normalizer, source, raw, label)
    return len(refusals)


def main() -> int:
    normalizer = load_normalizer()
    positives = check_positives(normalizer)
    refusals = check_refusals(normalizer)
    print(
        "PASS DecimalUInt8 SourceSpan projection: "
        f"{positives} positive/member controls, {refusals} semantic/span refusals"
    )
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as error:
        print(f"FAIL DecimalUInt8 SourceSpan projection: {error}", file=sys.stderr)
        raise SystemExit(1)
