#!/usr/bin/env python3
"""Offline full-AST and source-owner checks for the measured empty Array slice.

The checker reads only portable candidate wires and the immutable Pin capture
plus its derived envelope. It does not start Crystal or read local capture
caches. Mutations run on private copies so the checked-in fixtures stay fixed.
"""

from __future__ import annotations

import copy
import hashlib
import json
from pathlib import Path
import sys
import tempfile
from typing import Any, Callable


ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from tools.candidate.empty_typed_array_projection import (  # noqa: E402
    EmptyTypedArrayProjectionError,
    load_derived_fixture,
)
from tools.candidate.source_span_pin_normalizer import (  # noqa: E402
    ProjectionError,
    SourceSpanProjector,
    compare_files,
)
from tools.candidate.source_span_index_read_projection import (  # noqa: E402
    ProjectionError as IndexReadProjectionError,
    project_index_read,
)
from tools.candidate.source_span_nominal_unless_projection import (  # noqa: E402
    NominalUnlessProjectionError,
    validate_explicit_else as validate_unless_explicit_else,
)


FIXTURE_DIR = ROOT / "spec/frontend/fixtures/parser_source_span_full_file"
PROFILE = "empty-typed-array-full-ast-v1"
CONSUMER_PROFILE = "empty-typed-array-consumer-full-ast-v1"
ARRAY_SCHEMA = "empty-typed-array-v1"
HASH_SCHEMA = "empty-typed-hash-v1"
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"

INVENTORY_SELECTORS = {
    "visibility_multiline_signature_schema": "visibility-multiline-signature-v1",
    "method_ivar_generic_parameter_schema": "method-ivar-generic-parameter-v1",
    "union_type_schema": "union-type-v1",
    "method_ivar_assignment_schema": "method-ivar-assignment-v1",
}
CONSUMER_SELECTORS = {
    "index_read_schema": "index-read-v1",
    "nominal_if_else_schema": "nominal-if-else-v1",
    "nominal_unless_else_schema": "nominal-unless-else-v1",
}
CONSUMER_ARRAY_SPANS = (
    # Candidate wire spans are half-open. The paired Pin spans end one byte
    # earlier in its inclusive location convention; these values are taken
    # from the authenticated candidate wire, not copied from Pin locations.
    (151, 162),  # Arg.default_value
    (237, 248),  # Call.args[0]
    (297, 308),  # Return.exp
    (358, 369),  # Assign.value
    (429, 440),  # Expressions.expressions[0]
    (485, 495),  # If.cond
    (598, 608),  # Unless.cond
)
SELECTOR_NAMES = (
    "visibility_multiline_signature_schema",
    "method_ivar_generic_parameter_schema",
    "union_type_schema",
    "method_ivar_assignment_schema",
    "case_schema",
    "case_control_schema",
    "property_schema",
    "nominal_constant_schema",
    "index_read_schema",
    "visibility_receiver_method_schema",
    "visibility_receiver_class_variable_schema",
    "block_parameter_schema",
    "block_ast_schema",
    "index_write_schema",
    "source_root_require_prefix_schema",
    "nominal_if_else_schema",
    "nominal_unless_else_schema",
    "unary_not_schema",
)

# Pin counts are capture facts. Candidate ref counts are checked from each
# complete wire and are intentionally not predicted here.
CASES = (
    ("empty_typed_array_minimal_owner_type_declarations", "minimal", 7, 1),
    ("empty_typed_array_inventory_owner_type_declarations", "inventory", 70, 3),
    ("empty_typed_array_consumer_simple_path", "consumer", 61, 7),
)


class CheckFailure(AssertionError):
    pass


def _require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckFailure(message)


def _read(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def _write(path: Path, value: Any) -> None:
    path.write_text(json.dumps(value, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")


def _walk(node: Any):
    if not isinstance(node, dict):
        return
    yield node
    children = node.get("children", [])
    if isinstance(children, list):
        for child in children:
            yield from _walk(child)


def _find_all(root: dict[str, Any], predicate: Callable[[dict[str, Any]], bool]) -> list[dict[str, Any]]:
    return [node for node in _walk(root) if predicate(node)]


def _find(root: dict[str, Any], predicate: Callable[[dict[str, Any]], bool], label: str) -> dict[str, Any]:
    matches = _find_all(root, predicate)
    _require(len(matches) == 1, f"expected one {label}; found {len(matches)}")
    return matches[0]


def _base_selectors() -> dict[str, Any]:
    return {name: None for name in SELECTOR_NAMES}


def _profile_kwargs(route: str) -> dict[str, Any]:
    selectors = _base_selectors()
    if route == "inventory":
        selectors.update(INVENTORY_SELECTORS)
    elif route == "consumer":
        selectors.update(CONSUMER_SELECTORS)
    return {
        "profile": CONSUMER_PROFILE if route == "consumer" else PROFILE,
        "empty_typed_array_schema": ARRAY_SCHEMA,
        "empty_typed_hash_schema": HASH_SCHEMA if route == "inventory" else None,
        "def_field_schema": DEF_SCHEMA,
        "ast_field_schema": AST_SCHEMA,
        **selectors,
    }


def _private_fixture(root: Path, stem: str) -> tuple[Path, Path, Path]:
    names = (
        f"{stem}.json",
        f"{stem}_array_projection.json",
        f"{stem}_wire.json",
    )
    paths = []
    for name in names:
        destination = root / name
        destination.write_bytes((FIXTURE_DIR / name).read_bytes())
        paths.append(destination)
    return paths[0], paths[1], paths[2]


def _expect_refusal(
    label: str,
    stem: str,
    *,
    route: str = "minimal",
    alter_kwargs: Callable[[dict[str, Any]], None] | None = None,
    alter_derived: Callable[[dict[str, Any]], None] | None = None,
    alter_parent: Callable[[dict[str, Any]], None] | None = None,
    alter_wire: Callable[[dict[str, Any]], None] | None = None,
    alter_wire_envelope: Callable[[dict[str, Any]], None] | None = None,
) -> None:
    with tempfile.TemporaryDirectory(prefix="empty-array-check-") as temp:
        raw_path, derived_path, wire_path = _private_fixture(Path(temp), stem)
        kwargs = _profile_kwargs(route)
        if alter_kwargs is not None:
            alter_kwargs(kwargs)
        if alter_parent is not None:
            parent = _read(raw_path)
            alter_parent(parent)
            _write(raw_path, parent)
        if alter_derived is not None:
            derived = _read(derived_path)
            alter_derived(derived)
            _write(derived_path, derived)
        if alter_wire is not None or alter_wire_envelope is not None:
            wire = _read(wire_path)
            if alter_wire is not None:
                alter_wire(wire["cases"][0]["tree"]["root"])
            if alter_wire_envelope is not None:
                alter_wire_envelope(wire)
            _write(wire_path, wire)
        try:
            compare_files(wire_path, derived_path, **kwargs)
        except (ProjectionError, EmptyTypedArrayProjectionError):
            return
        raise CheckFailure(f"{label}: corrupted input was accepted")


def _mutate_array_kind(root: dict[str, Any]) -> None:
    node = _find(root, lambda n: n.get("kind") == "ArrayLiteral", "ArrayLiteral")
    node["kind"] = "HashLiteral"


def _mutate_array_span(root: dict[str, Any]) -> None:
    node = _find(root, lambda n: n.get("kind") == "ArrayLiteral", "ArrayLiteral")
    node["span"] = [node["span"][0] + 1, node["span"][1]]


def _mutate_array_type_edge(root: dict[str, Any]) -> None:
    node = _find(root, lambda n: n.get("kind") == "ArrayLiteral", "ArrayLiteral")
    _require(len(node["children"]) == 1, "ArrayLiteral wire child count changed")
    # Candidate nodes carry ordered child nodes directly; the Pin-side
    # projection owns the `of` edge label. Duplicate the type child to forge a
    # second value edge without relying on a wire-only edge label.
    node["children"].append(copy.deepcopy(node["children"][0]))


def _mutate_array_type_name(root: dict[str, Any]) -> None:
    node = _find(root, lambda n: n.get("kind") == "ArrayLiteral", "ArrayLiteral")
    path = node["children"][0]
    path_segment = _find(path, lambda n: n.get("kind") == "PathSegment", "Array element PathSegment")
    original = path_segment.get("name")
    path_segment["name"] = "Other" if original != "Other" else "Item"
    _require(path_segment["name"] != original, "Array element type mutation was ineffective")


def _mutate_array_flags(root: dict[str, Any]) -> None:
    node = _find(root, lambda n: n.get("kind") == "ArrayLiteral", "ArrayLiteral")
    node["has_of"] = not node.get("has_of", False)


def _array_and_parent(root: dict[str, Any], span: tuple[int, int]) -> tuple[dict[str, Any], dict[str, Any], int]:
    matches = _find_all(root, lambda n: n.get("kind") == "ArrayLiteral" and n.get("span") == list(span))
    _require(len(matches) == 1, f"expected one measured ArrayLiteral at {span}; found {len(matches)}")
    target = matches[0]
    owners: list[tuple[dict[str, Any], int]] = []
    for parent in _walk(root):
        children = parent.get("children", [])
        if not isinstance(children, list):
            continue
        for index, child in enumerate(children):
            if child is target:
                owners.append((parent, index))
    _require(len(owners) == 1, f"measured ArrayLiteral at {span} has {len(owners)} direct candidate owners")
    parent, child_index = owners[0]
    return target, parent, child_index


def _mutate_consumer_parent_edge(root: dict[str, Any], span: tuple[int, int]) -> None:
    """Swap two real Array nodes so all refs stay reachable but owners change."""
    baseline_span = CONSUMER_ARRAY_SPANS[0]
    _require(span != baseline_span, "consumer edge mutation needs a non-baseline owner")
    first, first_parent, first_index = _array_and_parent(root, baseline_span)
    second, second_parent, second_index = _array_and_parent(root, span)
    _require(first_parent is not second_parent or first_index != second_index,
             "consumer Array owner slots unexpectedly alias")
    first_parent["children"][first_index], second_parent["children"][second_index] = second, first
    _require(_array_and_parent(root, baseline_span)[1] is second_parent,
             "consumer parent-edge swap was ineffective at the baseline slot")
    _require(_array_and_parent(root, span)[1] is first_parent,
             "consumer parent-edge swap was ineffective at the target slot")


def _mutate_inventory_assignment_edge(root: dict[str, Any]) -> None:
    arrays = _find_all(root, lambda n: n.get("kind") == "ArrayLiteral")
    _require(len(arrays) == 3, "inventory no longer has exactly three arrays")
    # Break the first measured Assign.value edge while keeping a serializable
    # tree. The full-root owner plan must reject the foreign target/value edge.
    assignments = _find_all(root, lambda n: n.get("kind") == "Assign" and any(
        isinstance(child, dict) and child.get("kind") == "ArrayLiteral" for child in n.get("children", [])
    ))
    _require(len(assignments) == 3, "inventory no longer has exactly three Array Assign nodes")
    assignment = assignments[0]
    children = assignment.get("children")
    _require(isinstance(children, list) and len(children) == 2, "Array Assign arity changed")
    children[1] = copy.deepcopy(children[0])


def _mutate_inventory_statement_order(root: dict[str, Any]) -> None:
    assignments = _find_all(root, lambda n: n.get("kind") == "Assign" and any(
        isinstance(child, dict) and child.get("kind") == "ArrayLiteral" for child in n.get("children", [])
    ))
    _require(len(assignments) == 3, "inventory no longer has three Array assignments")
    statement_lists = _find_all(root, lambda n: n.get("kind") in {"Expressions", "MethodBody"})
    owners = []
    for statement_list in statement_lists:
        children = statement_list.get("children", [])
        if not isinstance(children, list):
            continue
        array_assignment_positions = [
            index for index, child in enumerate(children)
            if isinstance(child, dict) and child.get("kind") == "Assign" and any(
                isinstance(value, dict) and value.get("kind") == "ArrayLiteral"
                for value in child.get("children", [])
            )
        ]
        if len(array_assignment_positions) == 3:
            owners.append((children, array_assignment_positions))
    _require(len(owners) == 1, "inventory Array assignments do not share one ordered body/expression list")
    children, positions = owners[0]
    first, second = positions[:2]
    children[first], children[second] = children[second], children[first]


def _mutate_retained_hash(root: dict[str, Any]) -> None:
    node = _find(root, lambda n: n.get("kind") == "HashLiteral", "retained HashLiteral")
    node["span"] = [node["span"][0], node["span"][1] - 1]


def _mutate_constructor_argument(root: dict[str, Any]) -> None:
    signature = _find(root, lambda n: n.get("kind") == "MethodSignature" and len(n.get("children", [])) == 7,
                      "seven-argument constructor signature")
    argument = signature["children"][6]
    _require(argument.get("kind") == "InstanceVariableParameter", "last constructor argument changed shape")
    original = argument.get("name")
    argument["name"] = "other" if original != "other" else "max_tree_depth"


def _mutate_visibility_wrapper(root: dict[str, Any]) -> None:
    wrapper = _find(root, lambda n: n.get("kind") == "VisibilityModifier"
                    and len(n.get("children", [])) == 1
                    and n["children"][0].get("kind") == "MethodDef", "method visibility wrapper")
    _require(wrapper.get("visibility") == "Private", "inventory method is no longer private")
    wrapper["visibility"] = "Public"


def _mutate_duplicate_ref(root: dict[str, Any]) -> None:
    literal = _find(root, lambda n: n.get("kind") == "ArrayLiteral", "ArrayLiteral")
    path = literal["children"][0]
    _require(literal.get("ref") != path.get("ref"), "candidate refs already duplicated")
    literal["ref"] = path["ref"]


def _alter_kwargs(name: str, value: Any) -> Callable[[dict[str, Any]], None]:
    def alter(kwargs: dict[str, Any]) -> None:
        kwargs[name] = value
    return alter


def _verify_positive(stem: str, route: str, pin_nodes: int, array_count: int) -> str:
    with tempfile.TemporaryDirectory(prefix="empty-array-positive-") as temp:
        raw_path, derived_path, wire_path = _private_fixture(Path(temp), stem)
        derived, raw = load_derived_fixture(derived_path)
        wire = _read(wire_path)
        row = wire["cases"][0]
        _require(row.get("status") == "Complete", f"{stem}: candidate wire row is not Complete")
        _require(raw.get("schema") == 1 and raw.get("profile") == "source-span", f"{stem}: raw capture envelope changed")
        expected_profile = CONSUMER_PROFILE if route == "consumer" else PROFILE
        _require(derived.get("projection_profile") == expected_profile, f"{stem}: derived profile changed")
        _require(raw["pin"].get("root_kind") == "Crystal::ModuleDef", f"{stem}: Pin root changed")
        _require(raw["pin"].get("node_count") == pin_nodes, f"{stem}: Pin node count changed")
        pin_arrays = [node for node in _walk_pin(raw["pin"]["ast"])
                      if node.get("kind") == "Crystal::ArrayLiteral"]
        _require(len(pin_arrays) == array_count,
                 f"{stem}: Pin ArrayLiteral count changed (expected {array_count}, got {len(pin_arrays)})")
        for array in pin_arrays:
            _require(array.get("fields") == {
                "elements_count": 0,
                "has_name": False,
                "has_of": True,
            }, f"{stem}: ArrayLiteral fields changed")
            children = array.get("children")
            _require(
                isinstance(children, list)
                and len(children) == 1
                and children[0].get("edge") == "of"
                and isinstance(children[0].get("node"), dict)
                and children[0]["node"].get("kind") == "Crystal::Path",
                f"{stem}: ArrayLiteral ordered type edge changed",
            )
        if route == "consumer":
            arrays, parent_edges = _pin_array_parent_edges(raw["pin"]["ast"])
            _require(len(arrays) == array_count,
                     f"{stem}: consumer Pin tree no longer has {array_count} ArrayLiteral nodes")
            _require(parent_edges == [
                ("Crystal::Arg", "default_value"),
                ("Crystal::Call", "args[0]"),
                ("Crystal::Return", "exp"),
                ("Crystal::Assign", "value"),
                ("Crystal::Expressions", "expressions[0]"),
                ("Crystal::If", "cond"),
                ("Crystal::Unless", "cond"),
            ], f"{stem}: measured seven consumer parent/edge slots changed")
            index_reads = [node for node in _walk_pin(raw["pin"]["ast"])
                           if node.get("kind") == "Crystal::Call"
                           and node.get("fields", {}).get("name") == "[]"
                           and node.get("fields", {}).get("args_in_brackets") is True]
            _require(len(index_reads) == 1, f"{stem}: ordinary bracket index-read control changed")
        tree = row["tree"]
        candidate_arrays = _find_all(tree["root"], lambda node: node.get("kind") == "ArrayLiteral")
        _require(len(candidate_arrays) == array_count,
                 f"{stem}: candidate root no longer contains {array_count} ArrayLiteral nodes")
        refs = tree.get("node_count")
        _require(type(refs) is int and refs > 0, f"{stem}: candidate node_count is missing")
        result = compare_files(wire_path, derived_path, **_profile_kwargs(route))
        _require(result["ast"] == raw["pin"]["ast"], f"{stem}: projected AST differs from the complete raw Pin AST")
        _require(result["projected_node_count"] == pin_nodes, f"{stem}: projected node count mismatch")
        _require(result["candidate_refs_seen"] == refs, f"{stem}: candidate ref accounting mismatch")
        _require(result["candidate_ref_ids"] == list(range(refs)), f"{stem}: candidate refs are not dense and complete")
        source = raw.get("source")
        _require(isinstance(source, str), f"{stem}: raw source is missing")
        source_bytes = source.encode("utf-8")
        _require(hashlib.sha256(source_bytes).hexdigest() == raw.get("source_sha256"), f"{stem}: source digest mismatch")
        return f"{route}: {pin_nodes} exact Pin nodes, {refs} dense candidate refs"


def _walk_pin(node: Any):
    if not isinstance(node, dict):
        return
    yield node
    children = node.get("children", [])
    if not isinstance(children, list):
        return
    for child in children:
        if isinstance(child, dict) and isinstance(child.get("node"), dict):
            yield from _walk_pin(child["node"])


def _pin_array_parent_edges(node: Any) -> tuple[list[dict[str, Any]], list[tuple[str, str]]]:
    arrays: list[dict[str, Any]] = []
    parent_edges: list[tuple[str, str]] = []

    def visit(parent: dict[str, Any]) -> None:
        for child in parent.get("children", []):
            if not isinstance(child, dict) or not isinstance(child.get("node"), dict):
                continue
            child_node = child["node"]
            if child_node.get("kind") == "Crystal::ArrayLiteral":
                arrays.append(child_node)
                parent_edges.append((parent.get("kind", ""), child.get("edge", "")))
            visit(child_node)

    if isinstance(node, dict):
        visit(node)
    return arrays, parent_edges


class _PositionProbe:
    @staticmethod
    def at(offset: int) -> dict[str, Any]:
        return {"filename": "<source>", "line": 1, "column": offset + 1, "byte_offset": offset}


class _GeometryProbe:
    def __init__(self, source: bytes) -> None:
        self.source = source
        self.positions = _PositionProbe()

    def _skip_syntax_trivia(self, start: int, finish: int) -> int:
        cursor = start
        while cursor < finish and self.source[cursor] in (0x20, 0x09, 0x0A, 0x0D):
            if self.source[cursor] == 0x0D:
                if cursor + 1 >= finish or self.source[cursor + 1] != 0x0A:
                    return cursor
                cursor += 2
            else:
                cursor += 1
        return cursor


def _unless_geometry(
    source: bytes,
    start: int,
    *,
    empty_then: bool = False,
) -> tuple[_GeometryProbe, dict[str, Any]]:
    control = source.index(b"unless", start)
    condition = source.index(b"true", control + len(b"unless"))
    if empty_then:
        marker = source.index(b"else", condition + len(b"true"))
        then_start = marker
        then_end = marker
    else:
        then_start = source.index(b"false", condition + len(b"true"))
        then_end = then_start + len(b"false")
        marker = source.index(b"else", then_end)
    else_start = source.index(b"true", marker + len(b"else"))
    ending = source.rindex(b"end")

    def leaf(kind: str, left: int, width: int) -> dict[str, Any]:
        return {
            "ref": left,
            "kind": kind,
            "span": [left, left + width],
            "path_is_absolute": False,
            "is_struct": False,
            "is_abstract": False,
            "children": [],
        }

    raw = {
        "ref": control,
        "kind": "Unless",
        "span": [control, ending + len(b"end")],
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": [
            leaf("BoolLiteral", condition, len(b"true")),
            (
                {
                    "ref": then_start,
                    "kind": "Nop",
                    "span": [then_start, then_end],
                    "path_is_absolute": False,
                    "is_struct": False,
                    "is_abstract": False,
                    "children": [],
                }
                if empty_then
                else leaf("BoolLiteral", then_start, len(b"false"))
            ),
            leaf("BoolLiteral", else_start, len(b"true")),
        ],
        "end_span": [ending, ending + len(b"end")],
    }
    return _GeometryProbe(source), raw


def _check_unless_keyword_source_origin() -> None:
    valid_sources = (
        b"unless true\n  false\nelse\n  true\nend",
        b'# preceding comment\nunless true\n  false\nelse\n  true\nend',
        b'"plain string"\nunless true\n  false\nelse\n  true\nend',
        b"unless true\r\n  false\r\nelse\r\n  true\r\nend",
        b"unless true; false; else; true; end",
        b"unless true # condition comment\nfalse # then comment\nelse # marker comment\ntrue # body comment\nend",
    )
    for source in valid_sources:
        start = source.index(b"unless")
        projector, raw = _unless_geometry(source, start)
        fields, marker = validate_unless_explicit_else(projector, raw)
        _require(set(fields) == {"else_location"}, "Unless helper emitted fields beyond else_location")
        _require(fields["else_location"]["byte_offset"] == marker,
                 "valid authored Unless marker location changed")

    empty_then_source = b"unless true\nelse\ntrue\nend"
    projector, raw = _unless_geometry(empty_then_source, 0, empty_then=True)
    fields, marker = validate_unless_explicit_else(projector, raw)
    _require(set(fields) == {"else_location"}, "empty-then Unless emitted fields beyond else_location")
    _require(raw["children"][1]["kind"] == "Nop" and raw["children"][1]["span"] == [marker, marker],
             "empty-then Nop is not anchored at the source else marker")

    missing_separators = (
        b"unless true false\nelse\ntrue\nend",
        b"unless true\nfalse else\ntrue\nend",
        b"unless true\nfalse\nelse true\nend",
        b"unless true\nfalse\nelse\ntrue end",
    )
    for source in missing_separators:
        projector, raw = _unless_geometry(source, 0)
        try:
            validate_unless_explicit_else(projector, raw)
        except NominalUnlessProjectionError:
            continue
        raise CheckFailure("Unless helper admitted a missing required control separator")

    borrowed_markers = (
        b"unless true\nfalse\n# else\ntrue\nend",
        b"unless true\nfalse\nelse\ntrue\n# end\n",
    )
    for source in borrowed_markers:
        projector, raw = _unless_geometry(source, 0)
        try:
            validate_unless_explicit_else(projector, raw)
        except NominalUnlessProjectionError:
            continue
        raise CheckFailure("Unless helper accepted an else/end marker borrowed from a comment")

    malformed_spans = []
    projector, raw = _unless_geometry(valid_sources[0], 0)
    bad_control_start = copy.deepcopy(raw)
    bad_control_start["span"][0] = True
    malformed_spans.append((projector, bad_control_start))
    bad_end_span = copy.deepcopy(raw)
    bad_end_span["end_span"][1] = True
    malformed_spans.append((projector, bad_end_span))
    for projector, raw in malformed_spans:
        try:
            validate_unless_explicit_else(projector, raw)
        except NominalUnlessProjectionError:
            continue
        raise CheckFailure("Unless helper accepted a non-integer-exact source span")

    for mutation in ("metadata", "flag"):
        projector, raw = _unless_geometry(valid_sources[0], 0)
        if mutation == "metadata":
            raw["else_location"] = _PositionProbe.at(0)
        else:
            raw["is_abstract"] = True
        try:
            validate_unless_explicit_else(projector, raw)
        except NominalUnlessProjectionError:
            continue
        raise CheckFailure(f"Unless helper accepted unexpected {mutation}")

    borrowed_sources = (
        b"#unless true\nfalse\nelse\ntrue\nend",
        b'"unless true; false; else; true; end"',
    )
    for source in borrowed_sources:
        start = source.index(b"unless")
        projector, raw = _unless_geometry(source, start)
        try:
            validate_unless_explicit_else(projector, raw)
        except NominalUnlessProjectionError:
            continue
        raise CheckFailure("Unless helper accepted a keyword borrowed from comment/string text")


def _expect_legacy_profile_extra_array_refusal() -> None:
    try:
        SourceSpanProjector(
            b"",
            profile="visibility-multiline-signature-full-ast-v1",
            def_field_schema=DEF_SCHEMA,
            ast_field_schema=AST_SCHEMA,
            visibility_multiline_signature_schema=INVENTORY_SELECTORS["visibility_multiline_signature_schema"],
            method_ivar_generic_parameter_schema=INVENTORY_SELECTORS["method_ivar_generic_parameter_schema"],
            union_type_schema=INVENTORY_SELECTORS["union_type_schema"],
            method_ivar_assignment_schema=INVENTORY_SELECTORS["method_ivar_assignment_schema"],
            empty_typed_array_schema=ARRAY_SCHEMA,
        )
    except ProjectionError:
        return
    raise CheckFailure("legacy visibility profile accepted the empty typed-Array selector")


def _expect_constructor_refusal(route: str, selector: str, value: Any) -> None:
    kwargs = _profile_kwargs(route)
    kwargs[selector] = value
    try:
        SourceSpanProjector(b"", **kwargs)
    except ProjectionError:
        return
    raise CheckFailure(f"Array profile accepted unrelated constructor selector {selector}")


def _projector_for(wire_path: Path, derived_path: Path, route: str) -> tuple[SourceSpanProjector, dict[str, Any]]:
    derived, raw = load_derived_fixture(derived_path)
    source = raw["source"].encode("utf-8")
    kwargs = _profile_kwargs(route)
    projector = SourceSpanProjector(source, **kwargs)
    wire = _read(wire_path)
    return projector, wire["cases"][0]["tree"]["root"]


def _probe_consumer_index_read(
    mutation: tuple[str, Any] | None = None,
    *,
    context: str = "method-statement",
    raw_variant: str | None = None,
) -> tuple[dict[str, Any], str | None]:
    """Call the real IndexRead adapter while its complete-root plan is live."""
    stem = CASES[2][0]
    with tempfile.TemporaryDirectory(prefix="empty-array-index-bridge-") as temp:
        _raw_path, derived_path, wire_path = _private_fixture(Path(temp), stem)
        base, root = _projector_for(wire_path, derived_path, "consumer")
        index_read = _find(
            root,
            lambda node: node.get("kind") == "Call"
            and node.get("call_form") == "IndexRead"
            and node.get("name") == "[]",
            "consumer ordinary IndexRead",
        )

        class ProbeProjector(SourceSpanProjector):
            def _project_complete_root(self, active_root: dict[str, Any]) -> dict[str, Any]:
                _require(active_root is root, "IndexRead probe lost its active complete root")
                if mutation is not None:
                    name, value = mutation
                    if name == "__foreign_plan__":
                        helper = sys.modules.get("_adamas_empty_typed_array_projection")
                        _require(helper is not None, "Array helper was not loaded before the foreign-plan probe")
                        foreign = SourceSpanProjector(self.source, **_profile_kwargs("consumer"))
                        foreign._active_projection_root = active_root
                        setattr(
                            self,
                            "_empty_typed_array_projection_plan",
                            helper.build_empty_typed_array_projection_plan(foreign, active_root),
                        )
                    elif name == "__wrong_live_owner_edge__":
                        helper = sys.modules.get("_adamas_empty_typed_array_projection")
                        plan = getattr(self, "_empty_typed_array_projection_plan", None)
                        _require(helper is not None and plan is not None, "live consumer plan is missing")
                        index_body = plan.owner.index_body
                        _require(index_body.get("children") == [index_read], "IndexRead owner body changed before attack")
                        index_body["children"].clear()
                        other_body = next(
                            node for node in _walk(active_root)
                            if node.get("kind") == "MethodBody" and node is not index_body
                        )
                        other_body.setdefault("children", []).append(index_read)
                    else:
                        setattr(self, name, value)
                try:
                    raw = copy.deepcopy(index_read) if raw_variant == "copy" else index_read
                    projected = project_index_read(self, raw, context)
                except IndexReadProjectionError as error:
                    return {"adapter_error": str(error)}
                return {"projected": projected.node}

        probe = ProbeProjector(base.source, **_profile_kwargs("consumer"))
        result = probe.project(root)
        return result, probe.source.decode("utf-8")


def _check_consumer_index_read_bridge() -> None:
    positive, _source = _probe_consumer_index_read()
    projected = positive.get("projected")
    _require(isinstance(projected, dict) and projected.get("kind") == "Crystal::Call",
             "consumer IndexRead adapter did not project the authenticated ordinary read")
    _require(projected.get("fields", {}).get("name") == "[]",
             "consumer IndexRead adapter changed the ordinary [] call shape")
    _require([child.get("edge") for child in projected.get("children", [])] == ["obj", "args[0]"],
             "consumer IndexRead adapter changed receiver/index child order")

    drift_cases = (
        ("Def schema drift", "def_field_schema", "shared-types-v1"),
        ("profile drift", "profile", "source-span"),
        ("Array selector drift", "empty_typed_array_schema", None),
        ("missing active plan", "_empty_typed_array_projection_plan", None),
        (
            "duck-typed plan spoof",
            "_empty_typed_array_projection_plan",
            type("SpoofPlan", (), {
                "route": "consumer",
                "authenticates_index_read": lambda self, *_args: True,
            })(),
        ),
        ("foreign live plan", "__foreign_plan__", None),
        ("stale active root", "_active_projection_root", None),
        ("wrong live owner edge", "__wrong_live_owner_edge__", None),
    )
    for label, attribute, value in drift_cases:
        result, _source = _probe_consumer_index_read((attribute, value))
        message = result.get("adapter_error")
        _require(isinstance(message, str), f"consumer IndexRead accepted {label}")
        _require(
            "consumer" in message.lower() or "owner plan" in message.lower(),
            f"consumer IndexRead {label} failed outside the exact consumer boundary: {message}",
        )

    copied, _source = _probe_consumer_index_read(raw_variant="copy")
    _require(isinstance(copied.get("adapter_error"), str),
             "consumer IndexRead accepted a copied raw Call outside its active owner identity")

    wrong_context, _source = _probe_consumer_index_read(context="expression")
    _require(isinstance(wrong_context.get("adapter_error"), str),
             "consumer IndexRead accepted an unmeasured expression context")


def _check_plan_lifecycle(stem: str, route: str) -> None:
    with tempfile.TemporaryDirectory(prefix="empty-array-lifecycle-") as temp:
        _raw, derived_path, wire_path = _private_fixture(Path(temp), stem)
        _projector, root = _projector_for(wire_path, derived_path, route)
        arrays = _find_all(root, lambda n: n.get("kind") == "ArrayLiteral")
        expected_arrays = {"minimal": 1, "inventory": 3, "consumer": 7}[route]
        _require(len(arrays) == expected_arrays, "complete-root Array roster changed before lifecycle check")
        array_context = {
            "minimal": "empty-typed-array-method-body",
            "inventory": "empty-typed-array-assignment-value",
            "consumer": "empty-typed-array-consumer-slot",
        }[route]
        for array in arrays:
            # A failed emit claims its candidate ref before authorization. Use
            # an isolated projector for each refusal so repeated-ref failures
            # cannot masquerade as the missing owner-plan guard.
            direct_projector, _ = _projector_for(wire_path, derived_path, route)
            try:
                direct_projector.emit(array, context=array_context)
            except ProjectionError as error:
                _require(
                    "active complete-root owner plan" in str(error)
                    or "authenticated" in str(error),
                    "direct emit was refused for an unrelated reason",
                )
            else:
                raise CheckFailure("direct Array emit without a complete-root plan was accepted")

        # Exercise successful project cleanup on a real complete tree.
        projector, _ = _projector_for(wire_path, derived_path, route)
        projector.project(root)
        _require(getattr(projector, "_empty_typed_array_projection_plan", None) is None,
                 "successful projection retained its owner plan")
        _require(getattr(projector, "_active_projection_root", None) is None,
                 "successful projection retained its active root")

        class FailingProjector(SourceSpanProjector):
            failure_hook_called = False

            def _project_complete_root(self, active_root: dict[str, Any]) -> dict[str, Any]:
                _require(getattr(self, "_empty_typed_array_projection_plan", None) is not None,
                         "failure hook ran before owner-plan installation")
                _require(getattr(self, "_active_projection_root", None) is active_root,
                         "failure hook did not run under its active root")
                self.failure_hook_called = True
                raise ProjectionError("intentional offline cleanup probe")

        failing = FailingProjector(
            projector.source,
            **_profile_kwargs(route),
        )
        try:
            failing.project(root)
        except ProjectionError as error:
            _require(str(error) == "intentional offline cleanup probe", "cleanup failure hook changed")
        else:
            raise CheckFailure("intentional projection failure did not propagate")
        _require(failing.failure_hook_called, "cleanup failure hook was never invoked")
        _require(getattr(failing, "_empty_typed_array_projection_plan", None) is None,
                 "failed projection retained its owner plan")
        _require(getattr(failing, "_active_projection_root", None) is None,
                 "failed projection retained its active root")
        for array in arrays:
            try:
                failing.emit(array, context=array_context)
            except ProjectionError:
                pass
            else:
                raise CheckFailure("Array plan survived failed projection")


def run_checks() -> list[str]:
    passed = []
    _check_unless_keyword_source_origin()
    passed.append("Unless source provenance, separators, empty-then ownership, and metadata guards passed")
    for stem, route, pin_nodes, array_count in CASES:
        passed.append(_verify_positive(stem, route, pin_nodes, array_count))

    minimal = CASES[0][0]
    inventory = CASES[1][0]
    consumer = CASES[2][0]
    _expect_refusal("missing profile", minimal, alter_kwargs=_alter_kwargs("profile", None))
    _expect_refusal("wrong profile", minimal, alter_kwargs=_alter_kwargs("profile", "source-span"))
    _expect_refusal("missing Array selector", minimal,
                    alter_kwargs=_alter_kwargs("empty_typed_array_schema", None))
    _expect_refusal("wrong Array selector", minimal,
                    alter_kwargs=_alter_kwargs("empty_typed_array_schema", "empty-typed-array-v0"))
    _expect_refusal("wrong Hash selector", inventory, route="inventory",
                    alter_kwargs=_alter_kwargs("empty_typed_hash_schema", None))
    _expect_refusal("wrong Def selector", minimal,
                    alter_kwargs=_alter_kwargs("def_field_schema", "shared-types-v1"))
    _expect_refusal("wrong AST selector", minimal,
                    alter_kwargs=_alter_kwargs("ast_field_schema", "legacy-v1"))
    for selector in INVENTORY_SELECTORS:
        _expect_refusal(f"missing inventory selector {selector}", inventory, route="inventory",
                        alter_kwargs=_alter_kwargs(selector, None))
    _expect_refusal("partial owner tuple", inventory, route="inventory",
                    alter_kwargs=_alter_kwargs("union_type_schema", None))
    _expect_refusal("unrelated selector", minimal,
                    alter_kwargs=_alter_kwargs("case_schema", "case-full-ast-v1"))
    _expect_constructor_refusal("minimal", "shorthand_block_schema", "receiver-shorthand-block-projection-v1")
    _expect_refusal("partial Hash-plus-Array tuple", minimal,
                    alter_kwargs=_alter_kwargs("empty_typed_hash_schema", HASH_SCHEMA))
    passed.append("exact minimal/inventory profile tuples and selector boundaries refused")

    _expect_refusal("missing consumer profile", consumer, route="consumer",
                    alter_kwargs=_alter_kwargs("profile", None))
    _expect_refusal("wrong consumer profile", consumer, route="consumer",
                    alter_kwargs=_alter_kwargs("profile", PROFILE))
    _expect_refusal("missing consumer Array selector", consumer, route="consumer",
                    alter_kwargs=_alter_kwargs("empty_typed_array_schema", None))
    for selector, value in CONSUMER_SELECTORS.items():
        _expect_refusal(f"missing consumer selector {selector}", consumer, route="consumer",
                        alter_kwargs=_alter_kwargs(selector, None))
        _expect_refusal(f"wrong consumer selector {selector}", consumer, route="consumer",
                        alter_kwargs=_alter_kwargs(selector, "unsupported-selector-v0"))
    _expect_refusal("Hash capability leaked into consumer tuple", consumer, route="consumer",
                    alter_kwargs=_alter_kwargs("empty_typed_hash_schema", HASH_SCHEMA))
    _expect_refusal("visibility capability leaked into consumer tuple", consumer, route="consumer",
                    alter_kwargs=_alter_kwargs(
                        "visibility_multiline_signature_schema",
                        INVENTORY_SELECTORS["visibility_multiline_signature_schema"],
                    ))
    _expect_constructor_refusal("consumer", "shorthand_block_schema", "receiver-shorthand-block-projection-v1")
    passed.append("consumer profile and exact Array/IndexRead/If/Unless selector tuple refused mutations")
    _expect_legacy_profile_extra_array_refusal()
    passed.append("legacy visibility and unrelated constructor selectors rejected the Array capability")

    _expect_refusal("bad derived parent digest", minimal,
                    alter_derived=lambda item: item.__setitem__("parent_raw_sha256", "0" * 64))
    _expect_refusal("changed derived source", minimal,
                    alter_derived=lambda item: item.__setitem__("source", item["source"].replace("[] of Item", "[] of Other", 1)))
    _expect_refusal("changed derived Pin AST", minimal,
                    alter_derived=lambda item: item["pin"]["ast"].__setitem__("kind", "Crystal::ClassDef"))
    _expect_refusal(
        "changed consumer source",
        consumer,
        route="consumer",
        alter_derived=lambda item: item.__setitem__(
            "source", item["source"].replace("[] of Int32", "[] of Int64", 1)
        ),
    )
    _expect_refusal(
        "consumer projection-profile swap",
        consumer,
        route="consumer",
        alter_derived=lambda item: item.__setitem__("projection_profile", PROFILE),
    )
    passed.append("raw-parent digest, source, and Pin identity refusals passed")

    for label, mutator, stem, route in (
        ("ArrayLiteral kind", _mutate_array_kind, minimal, "minimal"),
        ("ArrayLiteral span", _mutate_array_span, minimal, "minimal"),
        ("ArrayLiteral of edge", _mutate_array_type_edge, minimal, "minimal"),
        ("ArrayLiteral type Path", _mutate_array_type_name, minimal, "minimal"),
        ("ArrayLiteral source flags", _mutate_array_flags, minimal, "minimal"),
        ("inventory Array Assign edge", _mutate_inventory_assignment_edge, inventory, "inventory"),
        ("inventory Array statement order", _mutate_inventory_statement_order, inventory, "inventory"),
        ("retained HashLiteral", _mutate_retained_hash, inventory, "inventory"),
        ("constructor argument owner metadata", _mutate_constructor_argument, inventory, "inventory"),
        ("method visibility owner", _mutate_visibility_wrapper, inventory, "inventory"),
        ("candidate reference accounting", _mutate_duplicate_ref, minimal, "minimal"),
    ):
        _expect_refusal(label, stem, route=route, alter_wire=mutator)

    def alter_node_count(wire: dict[str, Any]) -> None:
        tree = wire["cases"][0]["tree"]
        original = tree.get("node_count")
        _require(type(original) is int, "candidate tree has no integer node_count")
        tree["node_count"] = original + 1

    _expect_refusal("candidate node count", minimal, alter_wire_envelope=alter_node_count)
    for span in CONSUMER_ARRAY_SPANS[1:]:
        _expect_refusal(
            f"consumer Array owner edge at {span}",
            consumer,
            route="consumer",
            alter_wire=lambda root, span=span: _mutate_consumer_parent_edge(root, span),
        )
    passed.append("Array/Hash source owners, ordered edges, and candidate accounting refusals passed")

    _check_plan_lifecycle(minimal, "minimal")
    _check_plan_lifecycle(inventory, "inventory")
    _check_plan_lifecycle(consumer, "consumer")
    passed.append("direct emit denied and complete-root plan cleared after success and failure")
    _check_consumer_index_read_bridge()
    passed.append("consumer IndexRead requires its exact live plan and rejects Def/profile/Array tuple drift")
    return passed


def main() -> int:
    try:
        passed = run_checks()
    except (CheckFailure, ProjectionError, EmptyTypedArrayProjectionError, OSError, ValueError, KeyError, TypeError) as error:
        print(f"empty typed-Array full-AST check failed: {error}", file=sys.stderr)
        return 1
    for item in passed:
        print(f"PASS {item}")
    print(f"PASS empty typed-Array full-AST checks: {len(passed)} groups")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
