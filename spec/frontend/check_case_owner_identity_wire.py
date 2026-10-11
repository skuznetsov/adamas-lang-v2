#!/usr/bin/env python3
"""Persistent focused controls for source-owned Case nominal identity."""
from __future__ import annotations

import copy
import importlib.util
import sys
from pathlib import Path
from typing import Any


CHECKER_PATH = Path(__file__).resolve().with_name("check_case_when_visibility_wire.py")


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def load_checker() -> Any:
    spec = importlib.util.spec_from_file_location("_case_owner_identity_wire_checker", CHECKER_PATH)
    if spec is None or spec.loader is None:
        raise RuntimeError("sibling Case visibility wire checker cannot be loaded")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(spec.name, None)
        raise
    return module


def held_owner_parts(checker: Any, nodes: list[dict[str, Any]], children: list[list[int]]) -> tuple[int, int, int]:
    owners = [slot for slot, row in enumerate(nodes) if row.get("kind") == "ClassDef"]
    require(len(owners) == 1, f"held fixture ClassDef count is {len(owners)}")
    owner = owners[0]
    paths = [child for child in children[owner] if nodes[child].get("kind") == "Path"]
    require(len(paths) == 1, f"held ClassDef Path count is {len(paths)}")
    path = paths[0]
    segments = children[path]
    require(len(segments) == 1 and nodes[segments[0]].get("kind") == "PathSegment", "held owner is not one PathSegment")
    return owner, path, segments[0]


def synthetic_control(
    checker: Any,
    helper: Any,
    wire: Any,
    schema: dict[str, Any],
    document: dict[str, Any],
    source: bytes,
    nodes: list[dict[str, Any]],
    children: list[list[int]],
    root: int,
    label: str,
    *,
    accepted: bool,
) -> str:
    wire_status, wire_reason = checker.validate_synthetic_wire(
        wire, schema, document, source, nodes, root, "case-owner-identity-" + label,
    )
    expected_wire = "wire-accepted" if accepted else "wire-refused"
    require(wire_status == expected_wire, f"{label} full-wire status {wire_status}: {wire_reason}")
    try:
        helper.validate_case_visibility_wire(nodes, children, checker.span_arrays(nodes), source)
    except helper.CaseVisibilityWireError as error:
        helper_status = "helper-refused"
        helper_reason = str(error)
    else:
        helper_status = "helper-accepted"
        helper_reason = None
    expected_helper = "helper-accepted" if accepted else "helper-refused"
    require(helper_status == expected_helper, f"{label} Case-helper status {helper_status}: {helper_reason}")
    return f"{wire_status}/{helper_status}"


def add_prefix_to_segment(
    checker: Any,
    source: bytes,
    nodes: list[dict[str, Any]],
    children: list[list[int]],
    root: int,
    prefix: str,
) -> tuple[bytes, list[dict[str, Any]], list[list[int]], int]:
    _owner, path, segment = held_owner_parts(checker, nodes, children)
    position = nodes[segment]["span"]["start_byte"]
    include = checker.ancestor_slots(children, path) | {path, segment}
    encoded = prefix.encode("utf-8", "strict")
    changed_source, changed_nodes, changed_children, _spans, changed_root = checker.source_insert(
        source, nodes, children, root, position, encoded,
        include_start_slots=set(include), include_end_slots=set(include),
    )
    changed_nodes[segment]["name"] = prefix + nodes[segment]["name"]
    checker.assert_postorder_tree(
        changed_nodes, changed_children, checker.span_arrays(changed_nodes), changed_root, len(changed_source),
    )
    return changed_source, changed_nodes, changed_children, changed_root


def qualified_owner(
    checker: Any,
    source: bytes,
    nodes: list[dict[str, Any]],
    children: list[list[int]],
    root: int,
) -> tuple[bytes, list[dict[str, Any]], list[list[int]], int]:
    _owner, path, segment = held_owner_parts(checker, nodes, children)
    position = nodes[segment]["span"]["start_byte"]
    include = checker.ancestor_slots(children, path) | {path}
    changed_source, changed_nodes, changed_children, _spans, changed_root = checker.source_insert(
        source, nodes, children, root, position, b"Namespace::",
        include_start_slots=set(include), include_end_slots=set(include),
    )
    arena = changed_nodes[changed_root]["ref"]["arena_ref"]
    added = len(changed_nodes)
    row = copy.deepcopy(changed_nodes[segment])
    row["ref"] = {"arena_ref": arena, "slot": added}
    row["span"] = {"revision_ref": "r0", "start_byte": position, "end_byte": position + len(b"Namespace")}
    row["name"] = "Namespace"
    row["children"] = []
    changed_nodes.append(row)
    changed_children.append([])
    adjacency = {slot: list(items) for slot, items in enumerate(changed_children)}
    adjacency[path] = [added, *adjacency[path]]
    rebuilt = checker.rebuild_tree(changed_nodes, changed_children, changed_root, adjacency=adjacency)
    return changed_source, rebuilt[0], rebuilt[1], rebuilt[3]


def absolute_owner(
    checker: Any,
    source: bytes,
    nodes: list[dict[str, Any]],
    children: list[list[int]],
    root: int,
) -> tuple[bytes, list[dict[str, Any]], list[list[int]], int]:
    _owner, path, _segment = held_owner_parts(checker, nodes, children)
    position = nodes[path]["span"]["start_byte"]
    include = checker.ancestor_slots(children, path) | {path}
    changed_source, changed_nodes, changed_children, _spans, changed_root = checker.source_insert(
        source, nodes, children, root, position, b"::",
        include_start_slots=set(include), include_end_slots=set(include),
    )
    changed_nodes[path]["path_is_absolute"] = True
    checker.assert_postorder_tree(
        changed_nodes, changed_children, checker.span_arrays(changed_nodes), changed_root, len(changed_source),
    )
    return changed_source, changed_nodes, changed_children, changed_root


def abstract_owner(
    checker: Any,
    source: bytes,
    nodes: list[dict[str, Any]],
    children: list[list[int]],
    root: int,
) -> tuple[bytes, list[dict[str, Any]], list[list[int]], int]:
    owner, _path, _segment = held_owner_parts(checker, nodes, children)
    position = nodes[owner]["span"]["start_byte"]
    include = checker.ancestor_slots(children, owner) | {owner}
    changed_source, changed_nodes, changed_children, _spans, changed_root = checker.source_insert(
        source, nodes, children, root, position, b"abstract # owner identity control\n",
        include_start_slots=set(include), include_end_slots=set(include),
    )
    changed_nodes[owner]["is_abstract"] = True
    checker.assert_postorder_tree(
        changed_nodes, changed_children, checker.span_arrays(changed_nodes), changed_root, len(changed_source),
    )
    return changed_source, changed_nodes, changed_children, changed_root


def three_owner_ancestry_control(helper: Any) -> dict[str, Any]:
    """Low-level helper join control only; it is not a complete candidate wire."""
    source = (
        b"class Outer\n"
        b"  class Decoy\n"
        b"    class Inner\n"
        b"      private def probe\n"
        b"        case true\n"
        b"        when true\n"
        b"          1\n"
        b"        end\n"
        b"      end\n"
        b"    end\n"
        b"  end\n"
        b"end\n"
    )
    index = helper._load_source_index()
    tokens = index._scan_tokens(source, force_index=True)
    _controls, _def_ends, frames = index._build_source_controls(tokens)
    classes = [frame for frame in frames if frame.kind == b"class"]
    require(len(classes) == 3, f"nested control source ClassDef count is {len(classes)}")
    class_name = {
        tokens[frame.opener_index + 1].text: frame
        for frame in classes
    }
    outer_frame = class_name[b"Outer"]
    decoy_frame = class_name[b"Decoy"]
    inner_frame = class_name[b"Inner"]
    outer_name = next(token for token in tokens if token.text == b"Outer")
    decoy_name = next(token for token in tokens if token.text == b"Decoy")
    inner_name = next(token for token in tokens if token.text == b"Inner")
    outer_close = tokens[outer_frame.end_index]
    decoy_close = tokens[decoy_frame.end_index]
    inner_close = tokens[inner_frame.end_index]

    def span(start: int, end: int) -> dict[str, Any]:
        return {"revision_ref": "r0", "start_byte": start, "end_byte": end}

    def owner_row(start: int, end: int, close: Any) -> dict[str, Any]:
        return {"kind": "ClassDef", "span": span(start, end), "end_span": span(close.start, close.end),
                "is_struct": False, "is_abstract": False}

    def path_rows(name: bytes, start: int) -> tuple[dict[str, Any], dict[str, Any]]:
        end = start + len(name)
        return ({"kind": "Path", "span": span(start, end), "path_is_absolute": False},
                {"kind": "PathSegment", "span": span(start, end), "name": name.decode("utf-8")})

    def owner_parts(frame: Any, name_token: Any, close: Any) -> tuple[dict[str, Any], ...]:
        path, segment = path_rows(name_token.text, name_token.start)
        opener = tokens[frame.opener_index]
        return (
            path, segment,
            {"kind": "Header", "span": span(opener.start, name_token.end)},
            {"kind": "NominalBody", "span": span(name_token.end, close.end)},
        )

    # The first owner is a Decoy-shaped candidate claiming the Inner closing
    # token. The remaining two candidates retain the real Decoy and Outer.
    forged_inner = owner_row(tokens[decoy_frame.opener_index].start, inner_close.end, inner_close)
    decoy_path, decoy_segment, decoy_header, decoy_body = owner_parts(decoy_frame, decoy_name, decoy_close)
    outer_path, outer_segment, outer_header, outer_body = owner_parts(outer_frame, outer_name, outer_close)
    forged_path, forged_segment, forged_header, forged_body = owner_parts(decoy_frame, decoy_name, inner_close)
    nodes = [
        forged_inner, forged_path, forged_segment, forged_header, forged_body,
        owner_row(tokens[decoy_frame.opener_index].start, decoy_close.end, decoy_close),
        decoy_path, decoy_segment, decoy_header, decoy_body,
        owner_row(tokens[outer_frame.opener_index].start, outer_close.end, outer_close),
        outer_path, outer_segment, outer_header, outer_body,
    ]
    children = [
        [1, 3, 4], [2], [], [], [],
        [6, 8, 9], [7], [], [], [0],
        [11, 13, 14], [12], [], [], [5],
    ]
    parents, _slots = index._parent_tables(children)
    def_frame = next(frame for frame in frames if frame.kind == b"def")
    forged_join = helper._candidate_nominal_ancestry_matches_source(
        0, def_frame.opener_index, nodes, children, parents,
        source, len(source), tokens, frames, index,
    )

    exact_nodes = copy.deepcopy(nodes)
    inner_path, inner_segment, inner_header, inner_body = owner_parts(inner_frame, inner_name, inner_close)
    exact_nodes[0] = owner_row(tokens[inner_frame.opener_index].start, inner_close.end, inner_close)
    exact_nodes[1:5] = [inner_path, inner_segment, inner_header, inner_body]
    exact_join = helper._candidate_nominal_ancestry_matches_source(
        0, def_frame.opener_index, exact_nodes, children, parents,
        source, len(source), tokens, frames, index,
    )
    require(not forged_join, "Case helper accepted Decoy as the source Inner owner in a three-owner join")
    require(exact_join, "Case helper refused exact Inner/Decoy/Outer source owners")
    return {
        "forged_decoy_as_inner_refused": not bool(forged_join),
        "exact_inner_decoy_outer_accepted": bool(exact_join),
        "provenance": "synthetic low-level Case-helper three-owner ancestry join only; not full wire, Parser output, or Pin parity",
    }


def main() -> int:
    try:
        checker = load_checker()
        helper = checker.import_case_helper()
        source, nodes, children, _spans, root, document, artifact_sha, map_sha, schema, wire = checker.load_positive(helper)
        results: dict[str, str] = {}

        # Re-encode the unchanged held Parser donor as a synthetic wire as
        # well: this is an ASCII full-wire and Case-helper positive.
        results["ascii"] = synthetic_control(
            checker, helper, wire, schema, document, source, nodes, children, root,
            "ascii", accepted=True,
        )
        for label, transform in (
            ("qualified-relative", qualified_owner),
            ("absolute", absolute_owner),
            ("abstract-comment-lf", abstract_owner),
        ):
            changed_source, changed_nodes, changed_children, changed_root = transform(
                checker, source, nodes, children, root,
            )
            results[label] = synthetic_control(
                checker, helper, wire, schema, document, changed_source,
                changed_nodes, changed_children, changed_root, label, accepted=True,
            )
        for label, prefix in (
            ("latin-lu-a-ring", "Å"),
            ("titlecase-u-01c5", "ǅ"),
            ("unicode-17-lu-u-1c89", chr(0x1C89)),
        ):
            changed_source, changed_nodes, changed_children, changed_root = add_prefix_to_segment(
                checker, source, nodes, children, root, prefix,
            )
            results[label] = synthetic_control(
                checker, helper, wire, schema, document, changed_source,
                changed_nodes, changed_children, changed_root, label, accepted=True,
            )

        roman_source, roman_nodes, roman_children, roman_root = add_prefix_to_segment(
            checker, source, nodes, children, root, "Ⅰ",
        )
        results["roman-u-2160"] = synthetic_control(
            checker, helper, wire, schema, document, roman_source,
            roman_nodes, roman_children, roman_root, "roman-u-2160", accepted=False,
        )
        ancestry = three_owner_ancestry_control(helper)
        print(
            "PASS: Case owner identity controls "
            f"(held Parser artifact={artifact_sha}; historical map={map_sha}; "
            f"synthetic full-wire/Case-helper={','.join(sorted(results))}; "
            "synthetic helper-only ancestry=Decoy-as-Inner refused/exact three-owner chain accepted)"
        )
        return 0
    except (OSError, ValueError, KeyError, TypeError, AssertionError, RuntimeError) as error:
        print(f"FAIL: {type(error).__name__}: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
