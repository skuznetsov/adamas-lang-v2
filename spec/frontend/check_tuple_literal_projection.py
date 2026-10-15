#!/usr/bin/env python3
"""Focused guards for the explicit TupleLiteral source-span projection."""

from __future__ import annotations

import hashlib
import importlib.util
import inspect
import json
from pathlib import Path
import sys
import tempfile
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
SELECTOR = "tuple-full-ast-v1"


def load_module(path: Path, name: str) -> Any:
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise AssertionError(f"cannot load {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


schema = load_module(
    ROOT / "tools/candidate/source_closure_candidate_schema_v5.py",
    "tuple_projection_candidate_schema_v5",
)
wire = load_module(
    ROOT / "tools/candidate/source_closure_candidate_tree/wire.py",
    "tuple_projection_candidate_wire",
)
normalizer = load_module(
    ROOT / "tools/candidate/source_span_pin_normalizer.py",
    "tuple_projection_pin_normalizer",
)
projection = load_module(
    ROOT / "tools/candidate/tuple_literal_projection.py",
    "tuple_literal_source_projection",
)
constant_projection = load_module(
    ROOT / "tools/candidate/source_span_constant_projection.py",
    "tuple_literal_nominal_constant_projection",
)


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def test_successor_map_and_selector_surface() -> None:
    missing: list[str] = []
    if "TupleLiteral" not in schema.EXPECTED_ENUM_DOMAINS["SyntaxNodeKind"]:
        missing.append("active V5 enum domain")

    init_parameters = inspect.signature(normalizer.SourceSpanProjector.__init__).parameters
    pin_validator_parameters = inspect.signature(
        normalizer.SourceSpanProjector.validate_pin_ast_field_schema
    ).parameters
    compare_parameters = inspect.signature(normalizer.compare_files).parameters
    for label, parameters in (
        ("SourceSpanProjector", init_parameters),
        ("Pin AST validator", pin_validator_parameters),
        ("compare_files", compare_parameters),
    ):
        if "tuple_literal_schema" not in parameters:
            missing.append(f"{label} tuple_literal_schema selector")

    candidate_wire = (ROOT / "tools/candidate/source_span_candidate_wire.cr").read_text()
    normalizer_source = (ROOT / "tools/candidate/source_span_pin_normalizer.py").read_text()
    if "tuple_literal_schema" not in candidate_wire:
        missing.append("standalone source-span candidate wire selector")
    if "--tuple-literal-schema" not in normalizer_source:
        missing.append("normalizer CLI selector")
    if not (ROOT / "tools/candidate/tuple_literal_projection.py").is_file():
        missing.append("source-owning tuple projection helper")

    require(not missing, "TupleLiteral projection contract is incomplete: " + ", ".join(missing))

    active_map_path = ROOT / schema.SCHEMA_MAP
    active_map = json.loads(active_map_path.read_bytes())
    require(
        "TupleLiteral" in active_map["enum_domains"]["SyntaxNodeKind"],
        "active V5 successor map omits TupleLiteral",
    )
    raw_digest = hashlib.sha256(active_map_path.read_bytes()).hexdigest()
    canonical_digest = hashlib.sha256(wire.canonical_json(active_map)).hexdigest()
    require(
        getattr(wire, "TUPLE_LITERAL_SUCCESSOR_RAW_SCHEMA_SHA256", None) == raw_digest,
        "TupleLiteral active raw map digest is not bound by the V5 wire gate",
    )
    require(
        getattr(wire, "TUPLE_LITERAL_SUCCESSOR_CANONICAL_SCHEMA_SHA256", None) == canonical_digest,
        "TupleLiteral active canonical map digest is not bound by the V5 wire gate",
    )


def tuple_spans(source: bytes, *expressions: bytes) -> tuple[tuple[int, int], list[tuple[int, int]]]:
    parent_start = source.index(b"{")
    parent_end = source.rindex(b"}") + 1
    spans: list[tuple[int, int]] = []
    cursor = parent_start + 1
    for expression in expressions:
        start = source.index(expression, cursor)
        end = start + len(expression)
        spans.append((start, end))
        cursor = end
    return (parent_start, parent_end), spans


def test_source_owned_layout_and_opaque_origins() -> None:
    def accepted(source: bytes, *expressions: bytes) -> None:
        parent_span, children = tuple_spans(source, *expressions)
        projection.TupleLiteralSourceIndex(source).validate_layout(parent_span, children)

    def rejected(source: bytes, parent_span: tuple[int, int], children: list[tuple[int, int]]) -> None:
        try:
            index = projection.TupleLiteralSourceIndex(source)
            index.validate_layout(parent_span, children)
        except projection.TupleLiteralProjectionError:
            return
        raise AssertionError(f"borrowed or malformed tuple source was accepted: {source!r}")

    accepted(b"{1,2}", b"1", b"2")
    accepted(b"{ {1} }", b"{1}")
    accepted(b'{"plain",2}', b'"plain"', b"2")
    accepted(b"{left // 2,\n mask << shift, }", b"left // 2", b"mask << shift")
    accepted(b"{1,\n2}", b"1", b"2")
    accepted(b"{1,2\n}", b"1", b"2")

    rejected(b"{1\n,2}", (0, 6), [(1, 2), (4, 5)])
    rejected(b"{1,2\n,3}", (0, 8), [(1, 2), (3, 4), (6, 7)])
    rejected(b"{{1}}", (1, 4), [(2, 3)])
    rejected(b"{{1}}", (0, 5), [(1, 4)])
    rejected(b"{{ {1,2}", (3, 8), [(4, 5), (6, 7)])

    for source in (
        b"%q({1,2})",
        b"`{1,2}`",
        b"/{1,2}/",
        b"puts /{1,2}/",
        b"custom /a{1,2}/",
        b"consume /a{1,2}/",
        b"custom /x{1,2}z/",
        b"arbitrary_method / a{1,2} /",
        b"value\n/{1,2}/",
        b"value\n%q({1,2})",
        b"puts %q({1,2})",
        b"<<-TXT\n{1,2}\nTXT\n",
    ):
        start = source.index(b"{1,2}")
        rejected(source, (start, start + 5), [(start + 1, start + 2), (start + 3, start + 4)])


def test_pin_tuple_shape_and_ordered_edges() -> None:
    source = b"{1,2}"
    pin = {
        "kind": "Crystal::TupleLiteral",
        "location": {"byte_offset": 0},
        "end_location": {"byte_offset": 4},
        "fields": {"elements_count": 2},
        "children": [
            {
                "edge": "elements[0]",
                "node": {"kind": "Crystal::Int32Literal", "location": {"byte_offset": 1}, "end_location": {"byte_offset": 1}},
            },
            {
                "edge": "elements[1]",
                "node": {"kind": "Crystal::Int32Literal", "location": {"byte_offset": 3}, "end_location": {"byte_offset": 3}},
            },
        ],
    }
    index = projection.TupleLiteralSourceIndex(source)
    projection.validate_pin_tuple_literal(pin, index)
    swapped = {**pin, "children": [pin["children"][1], pin["children"][0]]}
    try:
        projection.validate_pin_tuple_literal(swapped, index)
    except projection.TupleLiteralProjectionError:
        pass
    else:
        raise AssertionError("Pin TupleLiteral accepted reordered element edges")
    wrong_arity = {**pin, "fields": {"elements_count": 1}}
    try:
        projection.validate_pin_tuple_literal(wrong_arity, index)
    except projection.TupleLiteralProjectionError:
        pass
    else:
        raise AssertionError("Pin TupleLiteral accepted mismatched elements_count")


def wire_node(
    kind: str,
    slot: int,
    start: int,
    end: int,
    *,
    children: list[int] | None = None,
) -> dict[str, Any]:
    return {
        "ref": {"arena_ref": "a0", "slot": slot},
        "kind": kind,
        "span": {"revision_ref": "r0", "start_byte": start, "end_byte": end},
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
        "children": [
            {"arena_ref": "a0", "slot": child}
            for child in (children or [])
        ],
        "block_parameters": [],
    }


def tuple_wire_tree(child_kind: str = "NumberLiteral") -> dict[str, Any]:
    return {
        "revision_ref": "r0",
        "arena_ref": "a0",
        "root": {"arena_ref": "a0", "slot": 2},
        "allocated_node_count": 3,
        "nodes": [
            wire_node(child_kind, 0, 1, 2),
            wire_node("NumberLiteral", 1, 3, 4),
            wire_node("TupleLiteral", 2, 0, 5, children=[0, 1]),
        ],
    }


def test_wire_expression_kinds_and_successor_epoch_gate() -> None:
    source = b"{1,2}"
    schema_path = ROOT / schema.SCHEMA_MAP
    schema_value = json.loads(schema_path.read_bytes())
    raw_digest = hashlib.sha256(schema_path.read_bytes()).hexdigest()

    def validate(tree: dict[str, Any], *, verified: str = raw_digest, capture: str = raw_digest) -> None:
        wire._validate_tree(
            tree,
            source_bytes=source,
            schema=schema_value,
            candidate_schema_id=wire.CANDIDATE_SCHEMA_ID_V5,
            verified_schema_sha256=verified,
            capture_schema_sha256=capture,
        )

    validate(tuple_wire_tree())

    try:
        validate(tuple_wire_tree("ModuleDef"))
    except wire.CandidateWireError as error:
        require(
            str(error).startswith("TupleLiteral transport is invalid:"),
            f"non-expression child was rejected by an unrelated guard: {error}",
        )
    else:
        raise AssertionError("TupleLiteral wire accepted a ModuleDef child as an expression")

    for verified, capture in (("0" * 64, raw_digest), (raw_digest, "0" * 64)):
        try:
            validate(tuple_wire_tree(), verified=verified, capture=capture)
        except wire.CandidateWireError as error:
            require(
                str(error) == wire.TUPLE_LITERAL_GUARD_MESSAGE,
                f"wrong TupleLiteral epoch was rejected by an unrelated guard: {error}",
            )
        else:
            raise AssertionError("TupleLiteral wire accepted a mismatched successor-map digest")


def test_normalizer_expression_child_context() -> None:
    source = b"{1,2}"

    def number(ref: int, start: int, value: int) -> dict[str, Any]:
        spelling = str(value)
        return {
            "ref": ref,
            "kind": "NumberLiteral",
            "span": [start, start + 1],
            "value": spelling,
            "integer_literal": {
                "kind": "Decimal",
                "value": value,
                "raw_spelling": spelling,
            },
            "path_is_absolute": False,
            "is_struct": False,
            "is_abstract": False,
            "children": [],
        }

    def tuple_node(first: dict[str, Any]) -> dict[str, Any]:
        return {
            "ref": 2,
            "kind": "TupleLiteral",
            "span": [0, 5],
            "path_is_absolute": False,
            "is_struct": False,
            "is_abstract": False,
            "children": [first, number(1, 3, 2)],
        }

    def projector() -> Any:
        return normalizer.SourceSpanProjector(
            source,
            def_field_schema="call-block-full-ast-v1",
            ast_field_schema="generic-types-v2",
            tuple_literal_schema=SELECTOR,
        )

    valid = projector().emit(tuple_node(number(0, 1, 1)))
    require(
        valid.node.get("kind") == "Crystal::TupleLiteral"
        and valid.node.get("fields") == {"elements_count": 2}
        and [child.get("edge") for child in valid.node.get("children", [])]
        == ["elements[0]", "elements[1]"],
        "SourceSpanProjector did not emit an ordered TupleLiteral expression control",
    )

    foreign_module = {
        "ref": 0,
        "kind": "ModuleDef",
        "span": [1, 2],
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": [],
    }
    try:
        projector().emit(tuple_node(foreign_module))
    except normalizer.ProjectionError as error:
        require(
            "ModuleDef outside supported nominal slot" in str(error),
            f"foreign tuple child failed for an unrelated reason: {error}",
        )
    else:
        raise AssertionError("SourceSpanProjector admitted ModuleDef in a TupleLiteral expression slot")


def test_nominal_tuple_rhs_keeps_the_existing_allowlist() -> None:
    projector = normalizer.SourceSpanProjector(
        b"{X}",
        def_field_schema="call-block-full-ast-v1",
        ast_field_schema="generic-types-v2",
        property_schema="property-nominal-v1",
        nominal_constant_schema="nominal-constant-v1",
        tuple_literal_schema=SELECTOR,
        profile="nominal-constant-full-ast-v1",
    )
    bad_rhs = {
        "ref": 0,
        "kind": "TupleLiteral",
        "span": [0, 3],
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": [
            {
                "ref": 1,
                "kind": "ModuleDef",
                "span": [1, 2],
                "path_is_absolute": False,
                "is_struct": False,
                "is_abstract": False,
                "children": [],
            }
        ],
    }
    try:
        constant_projection._rhs_layout(projector, bad_rhs)
    except constant_projection.ProjectionError as error:
        require(
            "existing RHS allowlist" in str(error),
            f"nested disallowed tuple RHS failed for an unrelated reason: {error}",
        )
    else:
        raise AssertionError("nominal TupleLiteral RHS admitted a nested ModuleDef")


def test_tuple_module_visibility_is_private_and_source_owned() -> None:
    selectors = {
        "def_field_schema": "call-block-full-ast-v1",
        "ast_field_schema": "generic-types-v2",
        "property_schema": "property-nominal-v1",
        "nominal_constant_schema": "nominal-constant-v1",
        "tuple_literal_schema": SELECTOR,
        "profile": "nominal-constant-full-ast-v1",
    }

    def wrapper(source: bytes, visibility: str, *, include_tuple: bool) -> tuple[Any, dict[str, Any]]:
        module_start = source.index(b"module")
        module_name_start = source.index(b"M", module_start + len(b"module"))
        target_start = source.index(b"X =")
        tuple_start = source.index(b"{1}")
        source_end = len(source)

        declarations: list[dict[str, Any]] = []
        if include_tuple:
            target = {
                "ref": 1,
                "kind": "Path",
                "span": [target_start, target_start + 1],
                "path_is_absolute": False,
                "is_struct": False,
                "is_abstract": False,
                "children": [
                    {
                        "ref": 2,
                        "kind": "PathSegment",
                        "span": [target_start, target_start + 1],
                        "name": "X",
                        "path_is_absolute": False,
                        "is_struct": False,
                        "is_abstract": False,
                        "children": [],
                    }
                ],
            }
            value = {
                "ref": 3,
                "kind": "TupleLiteral",
                "span": [tuple_start, tuple_start + 3],
                "path_is_absolute": False,
                "is_struct": False,
                "is_abstract": False,
                "children": [
                    {
                        "ref": 4,
                        "kind": "NumberLiteral",
                        "span": [tuple_start + 1, tuple_start + 2],
                        "value": "1",
                        "integer_literal": {
                            "kind": "Decimal",
                            "value": 1,
                            "raw_spelling": "1",
                        },
                        "path_is_absolute": False,
                        "is_struct": False,
                        "is_abstract": False,
                        "children": [],
                    }
                ],
            }
            declarations.append(
                {
                    "ref": 5,
                    "kind": "Assign",
                    "span": [target_start, tuple_start + 3],
                    "path_is_absolute": False,
                    "is_struct": False,
                    "is_abstract": False,
                    "children": [target, value],
                }
            )

        module = {
            "ref": 6,
            "kind": "ModuleDef",
            "span": [module_start, source_end],
            "path_is_absolute": False,
            "is_struct": False,
            "is_abstract": False,
            "children": [
                {
                    "ref": 7,
                    "kind": "Path",
                    "span": [module_name_start, module_name_start + 1],
                    "path_is_absolute": False,
                    "is_struct": False,
                    "is_abstract": False,
                    "children": [],
                },
                {
                    "ref": 8,
                    "kind": "NominalBody",
                    "span": [target_start, source_end],
                    "path_is_absolute": False,
                    "is_struct": False,
                    "is_abstract": False,
                    "children": declarations,
                },
            ],
        }
        raw_wrapper = {
            "ref": 9,
            "kind": "VisibilityModifier",
            "span": [0, source_end],
            "visibility": visibility,
            "path_is_absolute": False,
            "is_struct": False,
            "is_abstract": False,
            "children": [module],
        }
        return normalizer.SourceSpanProjector(source, **selectors), raw_wrapper

    valid_source = b"private module M\n  X = {1}\nend"
    projector, no_tuple_wrapper = wrapper(valid_source, "Private", include_tuple=False)
    try:
        constant_projection.project_tuple_constant_module_visibility(
            projector, no_tuple_wrapper, "nominal-root"
        )
    except constant_projection.ProjectionError as error:
        require(
            "direct tuple constant" in str(error),
            f"visibility wrapper without direct tuple failed for an unrelated reason: {error}",
        )
    else:
        raise AssertionError("tuple-selected visibility wrapper admitted a module without a direct tuple constant")

    projector, valid_wrapper = wrapper(valid_source, "Private", include_tuple=True)
    try:
        constant_projection.project_tuple_constant_module_visibility(
            projector, valid_wrapper, "nominal"
        )
    except constant_projection.ProjectionError as error:
        require(
            "exact tuple-selected nominal route" in str(error),
            f"visibility wrapper in a foreign context failed for an unrelated reason: {error}",
        )
    else:
        raise AssertionError("tuple-selected module visibility escaped the nominal-root context")

    protected_source = b"protected module M\n  X = {1}\nend"
    projector, protected_wrapper = wrapper(protected_source, "Protected", include_tuple=True)
    try:
        constant_projection.project_tuple_constant_module_visibility(
            projector, protected_wrapper, "nominal-root"
        )
    except constant_projection.ProjectionError as error:
        require(
            "must be Private" in str(error),
            f"unmeasured Protected wrapper failed for an unrelated reason: {error}",
        )
    else:
        raise AssertionError("tuple-selected module visibility admitted unmeasured Protected")

    projector, forged_source_wrapper = wrapper(protected_source, "Private", include_tuple=True)
    try:
        constant_projection.project_tuple_constant_module_visibility(
            projector, forged_source_wrapper, "nominal-root"
        )
    except constant_projection.ProjectionError as error:
        require(
            "exact source token" in str(error),
            f"forged visibility spelling failed for an unrelated reason: {error}",
        )
    else:
        raise AssertionError("tuple-selected module visibility borrowed a forged source spelling")


def test_explicit_selector_is_narrow() -> None:
    require(
        projection.validate_selector(
            SELECTOR,
            profile="source-span",
            def_field_schema="call-block-full-ast-v1",
            ast_field_schema="generic-types-v2",
        ),
        "exact TupleLiteral selector was not admitted",
    )
    require(
        not projection.validate_selector(
            None,
            profile="source-span",
            def_field_schema="call-block-full-ast-v1",
            ast_field_schema="generic-types-v2",
        ),
        "TupleLiteral became implicitly enabled",
    )
    for route in (
        ("ordinary", "call-block-full-ast-v1", "generic-types-v2"),
        ("source-span", "legacy-v1", "generic-types-v2"),
        ("source-span", "call-block-full-ast-v1", "legacy-v1"),
    ):
        try:
            projection.validate_selector(
                SELECTOR,
                profile=route[0],
                def_field_schema=route[1],
                ast_field_schema=route[2],
            )
        except projection.TupleLiteralProjectionError:
            continue
        raise AssertionError(f"TupleLiteral selector admitted an incompatible route: {route!r}")
    try:
        require(
            projection.validate_selector(
                SELECTOR,
                profile="nominal-constant-full-ast-v1",
                def_field_schema="call-block-full-ast-v1",
                ast_field_schema="generic-types-v2",
                property_schema="property-nominal-v1",
                nominal_constant_schema="nominal-constant-v1",
            ),
            "exact tuple-selected nominal-constant composition was not admitted",
        )
    except projection.TupleLiteralProjectionError as error:
        raise AssertionError(
            "measured KEYWORDS VisibilityModifier composition remains unavailable: " + str(error)
        ) from error

    for selectors in (
        {
            "profile": "source-span",
            "property_schema": "property-nominal-v1",
        },
        {
            "profile": "source-span",
            "nominal_constant_schema": "nominal-constant-v1",
        },
    ):
        try:
            projection.validate_selector(
                SELECTOR,
                def_field_schema="call-block-full-ast-v1",
                ast_field_schema="generic-types-v2",
                **selectors,
            )
        except projection.TupleLiteralProjectionError:
            continue
        raise AssertionError(f"TupleLiteral selector widened an unrelated profile: {selectors!r}")

    exact_nominal = {
        "profile": "nominal-constant-full-ast-v1",
        "def_field_schema": "call-block-full-ast-v1",
        "ast_field_schema": "generic-types-v2",
        "property_schema": "property-nominal-v1",
        "nominal_constant_schema": "nominal-constant-v1",
        "tuple_literal_schema": SELECTOR,
    }
    extras = (
        {"case_schema": "case-when-full-ast-v1"},
        {"floor_division_schema": "floor-division-v1"},
        {"raw_char_literal_schema": "raw-char-literal-v1"},
    )
    for extra in extras:
        try:
            normalizer.SourceSpanProjector(b"1", **exact_nominal, **extra)
        except normalizer.ProjectionError:
            pass
        else:
            raise AssertionError(
                f"SourceSpanProjector composed TupleLiteral with another owner selector: {extra!r}"
            )

    # Exercise compare_files itself with a valid raw nominal fixture and a
    # deliberately absent candidate path. Each recognized extra owner must be
    # rejected before candidate loading; reaching that path is a test failure.
    with tempfile.TemporaryDirectory(prefix="tuple-selector-closure-") as directory:
        root = Path(directory)
        fixture_path = root / "nominal_fixture.json"
        fixture_path.write_text(json.dumps({"schema": 1, "profile": "nominal-constant-full-ast-v1"}))
        absent_candidate_path = root / "candidate-not-read.json"
        for extra in extras:
            try:
                normalizer.compare_files(
                    absent_candidate_path,
                    fixture_path,
                    **exact_nominal,
                    **extra,
                )
            except normalizer.ProjectionError:
                pass
            else:
                raise AssertionError(
                    f"compare_files composed TupleLiteral with another owner selector: {extra!r}"
                )

    without_selector = normalizer.SourceSpanProjector(
        b"{1,2}",
        def_field_schema="call-block-full-ast-v1",
        ast_field_schema="generic-types-v2",
    )
    unselected_tuple = {
        "ref": 2,
        "kind": "TupleLiteral",
        "span": [0, 5],
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": [],
    }
    try:
        without_selector.emit(unselected_tuple)
    except normalizer.ProjectionError as error:
        require(
            "explicit tuple-full-ast-v1 selector" in str(error),
            f"absent TupleLiteral selector was rejected for an unrelated reason: {error}",
        )
    else:
        raise AssertionError("SourceSpanProjector emitted TupleLiteral without its explicit selector")
    try:
        normalizer.SourceSpanProjector(
            b"{1,2}",
            def_field_schema="call-block-full-ast-v1",
            ast_field_schema="generic-types-v2",
            tuple_literal_schema="tuple-full-ast-v2",
        )
    except normalizer.ProjectionError as error:
        require(
            "unknown TupleLiteral projection selector" in str(error),
            f"wrong TupleLiteral selector was rejected for an unrelated reason: {error}",
        )
    else:
        raise AssertionError("SourceSpanProjector admitted a wrong TupleLiteral selector")


def main() -> None:
    test_source_owned_layout_and_opaque_origins()
    test_pin_tuple_shape_and_ordered_edges()
    test_wire_expression_kinds_and_successor_epoch_gate()
    test_normalizer_expression_child_context()
    test_nominal_tuple_rhs_keeps_the_existing_allowlist()
    test_tuple_module_visibility_is_private_and_source_owned()
    test_explicit_selector_is_narrow()
    test_successor_map_and_selector_surface()
    print("TupleLiteral projection controls: PASS")


if __name__ == "__main__":
    main()
