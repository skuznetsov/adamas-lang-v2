#!/usr/bin/env python3
"""Exercise exact receiver-free Self result ownership in the SourceSpan projector."""
from __future__ import annotations

import copy
import importlib.util
from pathlib import Path
import sys


ROOT = Path(__file__).resolve().parents[2]
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
spec = importlib.util.spec_from_file_location("source_span_pin_normalizer", NORMALIZER_PATH)
if spec is None or spec.loader is None:
    raise SystemExit("cannot load SourceSpan pin normalizer")
normalizer = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = normalizer
spec.loader.exec_module(normalizer)


def find_nodes(node: dict, kind: str) -> list[dict]:
    found = [node] if node.get("kind") == kind else []
    for child in node.get("children", []):
        found.extend(find_nodes(child["node"], kind))
    return found


def find_raw_nodes(node: dict, kind: str) -> list[dict]:
    found = [node] if node.get("kind") == kind else []
    for child in node.get("children", []):
        found.extend(find_raw_nodes(child, kind))
    return found


def must_reject(source: bytes, root: dict, expected: str) -> None:
    try:
        normalizer.SourceSpanProjector(source).project(root)
    except normalizer.ProjectionError as error:
        if str(error) != expected:
            raise AssertionError(f"wrong projection rejection: {error}") from error
    else:
        raise AssertionError(f"project accepted mutant; expected {expected}")


def candidate(
    source: bytes,
    *,
    self_parameter: bool,
    result_span_start: int | None = None,
) -> dict:
    refs = iter(range(16))

    def node(kind: str, start: int, end: int, **fields: object) -> dict:
        return {
            "ref": next(refs),
            "kind": kind,
            "span": [start, end],
            "path_is_absolute": False,
            "is_struct": False,
            "is_abstract": False,
            "children": [],
            **fields,
        }

    box_start = source.index(b"Box")
    path_segment = node("PathSegment", box_start, box_start + 3, name="Box")
    path = node("Path", box_start, box_start + 3, children=[path_segment])

    method_start = source.index(b"def")
    name_start = source.index(b"f", method_start + 3)
    method_end_start = source.index(b"end", method_start)
    method_end = method_end_start + 3
    result_start = source.rindex(b"self")
    result = node(
        "SelfType",
        result_start if result_span_start is None else result_span_start,
        result_start + 4,
        value="self",
    )

    if self_parameter:
        parameter_start = source.index(b"other")
        parameter_self_start = source.index(b"self")
        parameter_type = node(
            "SelfType", parameter_self_start, parameter_self_start + 4, value="self"
        )
        parameter = node(
            "MethodParameter",
            parameter_start,
            parameter_self_start + 4,
            name="other",
            name_span=[parameter_start, parameter_start + len(b"other")],
            children=[parameter_type],
        )
        signature_start = source.index(b"(", name_start)
        signature = node(
            "MethodSignature", signature_start, result_start + 4,
            children=[parameter, result],
        )
    else:
        signature_start = source.index(b":", name_start)
        signature = node(
            "MethodSignature", signature_start, result_start + 4, children=[result]
        )

    body = node("MethodBody", method_end_start, method_end_start)
    method = {
        "ref": next(refs),
        "kind": "MethodDef",
        "span": [method_start, method_end],
        "name": "f",
        "name_span": [name_start, name_start + 1],
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": [signature, body],
    }
    class_end_start = source.rindex(b"end")
    nominal_body = node(
        "NominalBody", box_start + 3, class_end_start + 3, children=[method]
    )
    return {
        "ref": next(refs),
        "kind": "ClassDef",
        "span": [0, len(source)],
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": [path, nominal_body],
    }


def check_result(source: bytes, *, self_parameter: bool) -> None:
    root = candidate(source, self_parameter=self_parameter)
    projected = normalizer.SourceSpanProjector(source).project(root)
    methods = find_nodes(projected["ast"], "Crystal::Def")
    if len(methods) != 1:
        raise AssertionError("expected one projected nominal method")
    return_types = [
        edge["node"] for edge in methods[0]["children"] if edge["edge"] == "return_type"
    ]
    if len(return_types) != 1:
        raise AssertionError("receiver-free MethodDef must retain one result edge")
    result = return_types[0]
    if result.get("kind") != "Crystal::Self" or result.get("fields") != {} or result.get("children"):
        raise AssertionError("receiver-free result must project as childless Crystal::Self, never Var(self)")
    if result.get("end_location") is not None:
        raise AssertionError("Crystal::Self result must retain the pinned point-location shape")
    if result.get("location", {}).get("byte_offset") != source.rindex(b"self"):
        raise AssertionError("Crystal::Self result location does not identify the exact result token")
    if self_parameter:
        arguments = [edge["node"] for edge in methods[0]["children"] if edge["edge"].startswith("args[")]
        if len(arguments) != 1 or not find_nodes(arguments[0], "Crystal::Self"):
            raise AssertionError("existing Self parameter projection was not preserved beside the Self result")


def main() -> None:
    check_result(
        b"class Box\n  def f : self\n  end\nend\n",
        self_parameter=False,
    )
    check_result(
        b"class Box\n  def f(other : self) : self\n  end\nend\n",
        self_parameter=True,
    )

    source = b"class Box\n  def f : self\n  end\nend\n"
    root = candidate(source, self_parameter=False)

    forged_var = copy.deepcopy(root)
    result = find_raw_nodes(forged_var, "SelfType")[-1]
    result["kind"] = "Var"
    result["name"] = "self"
    result.pop("value")
    must_reject(source, forged_var, "unsupported method signature child Var")

    clipped = copy.deepcopy(root)
    result = find_raw_nodes(clipped, "SelfType")[-1]
    result["span"][0] += 1
    must_reject(source, clipped, "colon-form method result must own its exact colon and type span")

    wrong_owner = copy.deepcopy(root)
    wrong_owner["children"][1]["kind"] = "MethodBody"
    must_reject(source, wrong_owner, "ClassDef outside supported nominal slot or with unsupported layout")

    wrong_wire = copy.deepcopy(root)
    orphan_result = copy.deepcopy(find_raw_nodes(wrong_wire, "SelfType")[-1])
    orphan_result["ref"] = 100
    wrong_wire["children"][1]["children"].insert(0, orphan_result)
    must_reject(
        source,
        wrong_wire,
        "SelfType is only admitted as an exact method result or direct parameter restriction leaf",
    )

    comment_source = b"class Box\n  def f : # result comment\n    self\n  end\nend\n"
    comment_root = candidate(
        comment_source,
        self_parameter=False,
        result_span_start=comment_source.index(b":", comment_source.index(b"def")) + 1,
    )
    must_reject(
        comment_source,
        comment_root,
        "SelfType is only admitted as an exact method result or direct parameter restriction leaf",
    )

    wrong_source = source.replace(b"self", b"Self", 1)
    must_reject(
        wrong_source,
        copy.deepcopy(root),
        "SelfType is only admitted as an exact method result or direct parameter restriction leaf",
    )

    source = b"self"
    raw = {
        "ref": 0,
        "kind": "SelfType",
        "span": [0, 4],
        "value": "self",
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": [],
    }
    try:
        normalizer.SourceSpanProjector(source).emit(copy.deepcopy(raw), context="type")
    except normalizer.ProjectionError as error:
        if str(error) != "SelfType is only admitted as an exact method result or direct parameter restriction leaf":
            raise AssertionError(f"wrong non-result SelfType rejection: {error}") from error
    else:
        raise AssertionError("SelfType was admitted in an ordinary type context")

    wrong_source = normalizer.SourceSpanProjector(b"Self")
    try:
        wrong_source.emit(copy.deepcopy(raw), context="method-result")
    except normalizer.ProjectionError as error:
        if str(error) != "SelfType is only admitted as an exact method result or direct parameter restriction leaf":
            raise AssertionError(f"wrong source-byte SelfType rejection: {error}") from error
    else:
        raise AssertionError("method-result SelfType was admitted over non-exact source bytes")

    print("receiver-free Self result ownership/projection checks passed")


if __name__ == "__main__":
    main()
