#!/usr/bin/env python3
"""Check the isolated indexed-write projection selector contract."""

from __future__ import annotations

import importlib.util
import copy
import json
from pathlib import Path
import sys
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
PROJECTION_PATH = ROOT / "tools/candidate/source_span_index_write_projection.py"


class CheckError(ValueError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckError(message)


def load_normalizer() -> Any:
    name = "_index_write_projection_normalizer"
    spec = importlib.util.spec_from_file_location(name, NORMALIZER_PATH)
    if spec is None or spec.loader is None:
        raise CheckError("cannot load the source-span normalizer")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


def load_projection() -> Any:
    name = "_index_write_projection_helper"
    spec = importlib.util.spec_from_file_location(name, PROJECTION_PATH)
    if spec is None or spec.loader is None:
        raise CheckError("cannot load the indexed-write projection helper")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


def raw_node(
    ref: int,
    kind: str,
    start: int,
    end: int,
    children: list[dict[str, Any]] | None = None,
    **extra: Any,
) -> dict[str, Any]:
    return {
        "ref": ref,
        "kind": kind,
        "span": [start, end],
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": list(children or []),
        **extra,
    }


def make_direct_tree(
    statement: bytes = b"items[index] = value",
) -> tuple[bytes, dict[str, Any], dict[str, Any]]:
    source = (
        b"module M\n"
        b"  class C\n"
        b"    def write\n"
        b"      " + statement + b"\n"
        b"    end\n"
        b"  end\n"
        b"end\n"
    )
    receiver_start = source.index(b"items")
    receiver_end = receiver_start + len(b"items")
    index_start = source.index(b"index", receiver_end)
    index_end = index_start + len(b"index")
    rhs_start = source.index(b"value", index_end)
    rhs_end = rhs_start + len(b"value")
    write_ref = 7
    receiver = raw_node(8, "Var", receiver_start, receiver_end, name="items")
    index = raw_node(9, "Var", index_start, index_end, name="index")
    rhs = raw_node(10, "Var", rhs_start, rhs_end, name="value")
    write = raw_node(
        write_ref,
        "Call",
        receiver_start,
        rhs_end,
        [receiver, index, rhs],
        name="[]=",
        call_form="IndexWrite",
        name_span=[receiver_end, receiver_end],
    )
    method_start = source.index(b"def write")
    method_end_start = source.index(b"end", rhs_end)
    method_end = method_end_start + 3
    signature_start = source.index(b"write", method_start) + len(b"write")
    signature = raw_node(5, "MethodSignature", signature_start, signature_start)
    body = raw_node(6, "MethodBody", receiver_start, rhs_end, [write])
    method = raw_node(
        4, "MethodDef", method_start, method_end, [signature, body],
        name="write", name_span=[source.index(b"write", method_start), signature_start],
        end_span=[method_end_start, method_end],
    )
    inner_path_start = source.index(b"C\n")
    inner_path = raw_node(3, "Path", inner_path_start, inner_path_start + 1)
    inner_nominal_start = source.index(b"class C")
    inner_nominal_end = source.index(b"end", method_end) + 3
    inner_body = raw_node(2, "NominalBody", method_start, method_end, [method])
    inner_class = raw_node(1, "ClassDef", inner_nominal_start, inner_nominal_end, [inner_path, inner_body])
    root_path_start = source.index(b"M\n")
    root_path = raw_node(11, "Path", root_path_start, root_path_start + 1)
    root_nominal_end = len(source.rstrip())
    root_body = raw_node(12, "NominalBody", inner_nominal_start, inner_nominal_end, [inner_class])
    root = raw_node(
        0, "ModuleDef", 0, root_nominal_end,
        [root_path, root_body], end_span=[root_nominal_end - 3, root_nominal_end],
    )
    return source, root, write


def make_block_tree(parameter_name: str | None = "index") -> tuple[bytes, dict[str, Any], dict[str, Any]]:
    parameter_header = b"" if parameter_name is None else b" |" + parameter_name.encode("ascii") + b"|"
    index_source = b"0" if parameter_name is None else parameter_name.encode("ascii")
    source = (
        b"class C\n"
        b"  def write\n"
        b"    items.each do" + parameter_header + b"\n"
        b"      items[" + index_source + b"] = value\n"
        b"    end\n"
        b"  end\n"
        b"end\n"
    )
    owner_receiver_start = source.index(b"items")
    owner_receiver_end = owner_receiver_start + len(b"items")
    do_start = source.index(b"do", owner_receiver_end)
    if parameter_name is None:
        header_start = header_end = None
        body_search_start = do_start + 2
        block_parameters: list[dict[str, Any]] = []
    else:
        header_start = source.index(b"|", do_start)
        header_end = source.index(b"|", header_start + 1) + 1
        body_search_start = header_end
        parameter_start = header_start + 1
        block_parameters = [{
            "name": parameter_name,
            "name_span": [parameter_start, parameter_start + len(parameter_name)],
        }]
    receiver_start = source.index(b"items", body_search_start)
    receiver_end = receiver_start + len(b"items")
    index_start = source.index(index_source, receiver_end)
    index_end = index_start + len(index_source)
    rhs_start = source.index(b"value", index_end)
    rhs_end = rhs_start + len(b"value")
    index_kind = "NumberLiteral" if parameter_name is None else "Var"
    write = raw_node(
        8, "Call", receiver_start, rhs_end,
        [
            raw_node(9, "Var", receiver_start, receiver_end, name="items"),
            raw_node(10, index_kind, index_start, index_end, **({} if parameter_name is None else {"name": parameter_name})),
            raw_node(11, "Var", rhs_start, rhs_end, name="value"),
        ],
        name="[]=", call_form="IndexWrite", name_span=[receiver_end, receiver_end],
    )
    end_start = source.index(b"end", rhs_end)
    block_end = end_start + 3
    receiver_call = raw_node(
        5, "Call", owner_receiver_start, source.index(b"each", owner_receiver_end) + len(b"each"),
        [raw_node(6, "Var", owner_receiver_start, owner_receiver_end, name="items")],
        name="each", call_form="Receiver",
        name_span=[source.index(b"each", owner_receiver_end), source.index(b"each", owner_receiver_end) + 4],
    )
    block = raw_node(
        7, "Block", do_start, block_end, [write],
        end_span=[end_start, block_end],
        block_parameters=block_parameters,
        header_span=None if header_start is None else [header_start, header_end],
    )
    wrapper = raw_node(4, "CallWithBlock", owner_receiver_start, block_end, [receiver_call, block])
    method_start = source.index(b"def write")
    method_end_start = source.index(b"end", block_end)
    method_end = method_end_start + 3
    signature_start = source.index(b"write", method_start) + len(b"write")
    method = raw_node(
        3, "MethodDef", method_start, method_end,
        [raw_node(2, "MethodSignature", signature_start, signature_start),
         raw_node(12, "MethodBody", owner_receiver_start, block_end, [wrapper])],
        name="write", name_span=[source.index(b"write", method_start), signature_start],
        end_span=[method_end_start, method_end],
    )
    class_start = source.index(b"class C")
    class_end = source.rindex(b"end", 0, len(source.rstrip())) + 3
    path_start = source.index(b"C\n")
    root = raw_node(
        0, "ClassDef", class_start, class_end,
        [raw_node(1, "Path", path_start, path_start + 1),
         raw_node(13, "NominalBody", method_start, method_end, [method])],
        end_span=[class_end - 3, class_end],
    )
    return source, root, write


def make_projector(normalizer: Any, source: bytes) -> Any:
    return normalizer.SourceSpanProjector(
        source,
        def_field_schema="call-block-full-ast-v1",
        ast_field_schema="generic-types-v2",
        block_parameter_schema="call-block-params-v1",
        index_write_schema="index-write-v1",
    )


def expect_projection_rejected(
    projection: Any,
    normalizer: Any,
    source: bytes,
    root: dict[str, Any],
    reason: str,
) -> None:
    try:
        projection.build_projection_plan(source, root, make_projector(normalizer, source))
    except (projection.IndexWriteProjectionError, normalizer.ProjectionError):
        return
    raise CheckError(f"malformed indexed-write tree was accepted: {reason}")


def check_owner_proofs(projection: Any, normalizer: Any) -> None:
    for make_tree, expected_context in (
        (make_direct_tree, "method-statement"),
        (make_block_tree, "method-block-statement"),
    ):
        source, root, write = make_tree()
        projector = make_projector(normalizer, source)
        plan = projection.build_projection_plan(source, root, projector)
        require(plan.authenticates(projector, write, expected_context), f"valid {expected_context} owner was not proved")
        wrong_context = "method-block-statement" if expected_context == "method-statement" else "method-statement"
        require(not plan.authenticates(projector, write, wrong_context), "owner proof leaked into a different statement context")
        require(not plan.authenticates(projector, copy.deepcopy(write), expected_context), "owner proof was borrowable by a cloned raw node")
        projector._index_write_projection_plan = plan
        projected = projection.project_index_write(projector, write, expected_context).node
        require(projected["kind"] == "Crystal::Call", "IndexWrite did not project to Crystal::Call")
        require(projected["fields"]["name"] == "[]=", "IndexWrite output name changed")
        require(projected["fields"]["name_size"] == 0 and projected["fields"]["args_in_brackets"] is True,
                "IndexWrite output call metadata changed")
        require(projected["name_location"]["byte_offset"] == write["name_span"][0], "zero-width name point was not retained")
        require(
            [child["edge"] for child in projected["children"]] == ["obj", "args[0]", "args[1]"],
            "IndexWrite output child order/edges changed",
        )
        plan.validate_complete(plan.candidate_refs)
        try:
            plan.validate_complete(plan.candidate_refs - {min(plan.candidate_refs)})
        except projection.IndexWriteProjectionError:
            pass
        else:
            raise CheckError("candidate projection accounting accepted an omitted raw node")
        try:
            projection.build_projection_plan(source + b" ", root, make_projector(normalizer, source))
        except (projection.IndexWriteProjectionError, normalizer.ProjectionError):
            pass
        else:
            raise CheckError("owner proof accepted a source revision different from projector.source")

    source, root, write = make_direct_tree()
    broken = copy.deepcopy(root)
    write_copy = next(node for node in _walk(broken) if node.get("ref") == write["ref"])
    write_copy["call_form"] = "IndexRead"
    expect_projection_rejected(projection, normalizer, source, broken, "CallForm/name mismatch")

    source, root, write = make_direct_tree()
    broken = copy.deepcopy(root)
    write_copy = next(node for node in _walk(broken) if node.get("ref") == write["ref"])
    write_copy["children"].pop()
    expect_projection_rejected(projection, normalizer, source, broken, "wrong child count")

    source, root, write = make_direct_tree()
    broken = copy.deepcopy(root)
    write_copy = next(node for node in _walk(broken) if node.get("ref") == write["ref"])
    write_copy["children"][1]["ref"] = write_copy["children"][0]["ref"]
    expect_projection_rejected(projection, normalizer, source, broken, "duplicated child ref")

    source, root, write = make_direct_tree()
    broken = copy.deepcopy(root)
    write_copy = next(node for node in _walk(broken) if node.get("ref") == write["ref"])
    write_copy["span"][1] -= 1
    expect_projection_rejected(projection, normalizer, source, broken, "forged statement span")

    source, root, write = make_direct_tree()
    method_body = next(node for node in _walk(root) if node.get("kind") == "MethodBody")
    wrapped = raw_node(30, "Assign", write["span"][0], write["span"][1], [
        raw_node(31, "Var", write["span"][0], write["span"][0] + 5, name="items"), write,
    ])
    method_body["children"] = [wrapped]
    expect_projection_rejected(projection, normalizer, source, root, "local-assignment RHS owner")

    source, root, write = make_direct_tree()
    method_body = next(node for node in _walk(root) if node.get("kind") == "MethodBody")
    control = raw_node(32, "If", write["span"][0], write["span"][1], [write])
    method_body["children"] = [control]
    expect_projection_rejected(projection, normalizer, source, root, "control-body owner")

    source, root, write = make_block_tree()
    block = next(node for node in _walk(root) if node.get("kind") == "Block")
    nested = raw_node(40, "CallWithBlock", write["span"][0], write["span"][1], [write])
    block["children"] = [nested]
    expect_projection_rejected(projection, normalizer, source, root, "deeper nested CallWithBlock owner")

    source, root, _write = make_block_tree()
    block = next(node for node in _walk(root) if node.get("kind") == "Block")
    statement = block["children"][0]
    block["children"] = [raw_node(40, "Expressions", statement["span"][0], statement["span"][1], [statement])]
    expect_projection_rejected(projection, normalizer, source, root, "Expressions wrapper under direct Block children")

    for statement_text, reason in (
        (b"items[index]\n= value", "line break between closing bracket and '='"),
        (b"items[index] =\nvalue", "line break between '=' and RHS"),
    ):
        source, root, _write = make_direct_tree(statement_text)
        expect_projection_rejected(projection, normalizer, source, root, reason)

    source, root, write = make_block_tree("slot")
    plan = projection.build_projection_plan(source, root, make_projector(normalizer, source))
    require(plan.authenticates(make_projector(normalizer, source), write, "method-block-statement") is False,
            "owner proof escaped its source-bound projector instance")
    projector = make_projector(normalizer, source)
    plan = projection.build_projection_plan(source, root, projector)
    require(plan.authenticates(projector, write, "method-block-statement"),
            "arbitrary authored simple block parameter was not admitted")
    plan.mark_projected(write)
    plan.validate_complete(plan.candidate_refs)

    source, root, write = make_block_tree(None)
    projector = make_projector(normalizer, source)
    plan = projection.build_projection_plan(source, root, projector)
    require(plan.authenticates(projector, write, "method-block-statement"),
            "parameterless authored block was not admitted")
    plan.mark_projected(write)
    plan.validate_complete(plan.candidate_refs)

    source, root, write = make_direct_tree()
    root["ref"] = 30
    projector = make_projector(normalizer, source)
    plan = projection.build_projection_plan(source, root, projector)
    plan.mark_projected(write)
    try:
        plan.validate_complete(plan.candidate_refs)
    except projection.IndexWriteProjectionError:
        pass
    else:
        raise CheckError("candidate projection accounting accepted non-dense refs")


def _walk(root: dict[str, Any]):
    pending = [root]
    while pending:
        node = pending.pop()
        yield node
        pending.extend(node.get("children", []))


def base_profile() -> dict[str, Any]:
    return {
        "def_field_schema": "call-block-full-ast-v1",
        "ast_field_schema": "generic-types-v2",
        "property_schema": None,
        "block_parameter_schema": "call-block-params-v1",
        "index_write_schema": "index-write-v1",
    }


def check_selector_contract(normalizer: Any) -> None:
    normalizer.validate_fixture_profile("source-span", **base_profile())
    projector = normalizer.SourceSpanProjector(
        b"",
        def_field_schema="call-block-full-ast-v1",
        ast_field_schema="generic-types-v2",
        block_parameter_schema="call-block-params-v1",
        index_write_schema="index-write-v1",
    )
    require(projector.index_write_schema == "index-write-v1", "explicit indexed-write selector was not retained")
    require(projector.index_read_schema is None, "indexed-write profile acquired index-read authority")

    # The old AST alias remains accepted on non-indexed-write profiles, but it
    # cannot stand in for the explicit normalized schema tuple here.
    normalizer.validate_fixture_profile(
        "source-span",
        def_field_schema="call-block-full-ast-v1",
        ast_field_schema="call-block-params-v1",
        property_schema=None,
    )
    legacy_alias_projector = normalizer.SourceSpanProjector(
        b"",
        def_field_schema="call-block-full-ast-v1",
        ast_field_schema="call-block-params-v1",
    )
    require(
        legacy_alias_projector.ast_field_schema == "generic-types-v2"
        and legacy_alias_projector.block_parameter_schema,
        "legacy Block schema alias behavior changed",
    )

    invalid_profiles = (
        ({**base_profile(), "block_parameter_schema": None}, "index-write requires authored-block schema"),
        (
            {**base_profile(), "ast_field_schema": "call-block-params-v1", "block_parameter_schema": None},
            "indexed-write accepted the implicit wire-schema alias",
        ),
        (
            {**base_profile(), "ast_field_schema": "call-block-params-v1"},
            "indexed-write accepted an alias instead of an explicit normalized AST schema",
        ),
        ({**base_profile(), "def_field_schema": "shared-types-v1"}, "wrong Def schema was accepted"),
        ({**base_profile(), "ast_field_schema": "call-block-full-ast-v1"}, "wrong AST schema was accepted"),
        ({**base_profile(), "index_read_schema": "index-read-v1"}, "indexed-write combined with index-read"),
        ({**base_profile(), "property_schema": "property-nominal-v1"}, "indexed-write combined with property selector"),
        ({**base_profile(), "index_write_schema": "unmeasured"}, "unknown indexed-write selector was accepted"),
    )
    for options, message in invalid_profiles:
        try:
            normalizer.validate_fixture_profile("source-span", **options)
        except normalizer.ProjectionError:
            continue
        except TypeError as error:
            raise CheckError(f"selector API is incomplete: {error}") from error
        raise CheckError(message)

    invalid_projectors = (
        {
            "ast_field_schema": "call-block-params-v1",
            "block_parameter_schema": None,
        },
        {"ast_field_schema": "call-block-params-v1"},
        {"index_read_schema": "index-read-v1"},
        {"property_schema": "property-nominal-v1"},
        {"case_schema": "case-when-full-ast-v1"},
        {"shorthand_block_schema": "receiver-shorthand-block-projection-v1"},
    )
    for extra in invalid_projectors:
        try:
            options = {
                "def_field_schema": "call-block-full-ast-v1",
                "ast_field_schema": "generic-types-v2",
                "block_parameter_schema": "call-block-params-v1",
                "index_write_schema": "index-write-v1",
            }
            options.update(extra)
            normalizer.SourceSpanProjector(b"", **options)
        except normalizer.ProjectionError:
            continue
        except TypeError as error:
            raise CheckError(f"projector selector API is incomplete: {error}") from error
        raise CheckError(f"indexed-write selector combined with forbidden selector {extra!r}")


def check_candidate_wire(
    normalizer: Any,
    candidate_path: Path,
    fixture_path: Path,
    expected_nodes: int,
    expected_source_sha: str | None = None,
) -> int:
    document = json.loads(candidate_path.read_text(encoding="utf-8"))
    require(
        document.get("schema") == 1
        and document.get("candidate") == "AdamasV2"
        and document.get("ast_field_schema") == "call-block-params-v1",
        f"{candidate_path.name}: candidate raw-wire envelope/schema changed",
    )
    cases = document.get("cases")
    require(isinstance(cases, list) and len(cases) == 1, f"{candidate_path.name}: expected one complete raw tree")
    row = cases[0]
    require(
        isinstance(row, dict)
        and row.get("name") == "source-span"
        and row.get("status") == "Complete"
        and isinstance(row.get("tree"), dict),
        f"{candidate_path.name}: candidate did not emit one Complete full tree",
    )
    tree = row["tree"]
    require(
        tree.get("source_sha256") is not None
        and (expected_source_sha is None or tree.get("source_sha256") == expected_source_sha),
        f"{candidate_path.name}: source identity is missing or mismatched",
    )
    candidate_node_count = tree.get("node_count")
    require(type(candidate_node_count) is int and candidate_node_count > 0,
            f"{candidate_path.name}: raw candidate node count is missing")
    result = normalizer.compare_files(
        candidate_path,
        fixture_path,
        def_field_schema="call-block-full-ast-v1",
        ast_field_schema="generic-types-v2",
        block_parameter_schema="call-block-params-v1",
        index_write_schema="index-write-v1",
    )
    require(
        result.get("projected_node_count") == expected_nodes
        and result.get("candidate_refs_seen") == candidate_node_count,
        f"{candidate_path.name}: candidate projection was not complete-tree parity",
    )
    return expected_nodes


def main() -> int:
    import argparse

    parser = argparse.ArgumentParser()
    parser.add_argument("--candidate-direct", type=Path)
    parser.add_argument("--candidate-block", type=Path)
    parser.add_argument("--candidate-raw-range", type=Path)
    parser.add_argument("--raw-range-fixture", type=Path)
    args = parser.parse_args()
    if (args.candidate_direct is None) != (args.candidate_block is None):
        parser.error("provide both --candidate-direct and --candidate-block")
    if (args.candidate_raw_range is None) != (args.raw_range_fixture is None):
        parser.error("provide both --candidate-raw-range and --raw-range-fixture")
    normalizer = load_normalizer()
    projection = load_projection()
    check_selector_contract(normalizer)
    check_owner_proofs(projection, normalizer)
    parity_nodes = 0
    if args.candidate_direct is not None and args.candidate_block is not None:
        fixture_dir = ROOT / "spec/frontend/fixtures/parser_index_write"
        parity_nodes += check_candidate_wire(
            normalizer,
            args.candidate_direct,
            fixture_dir / "direct_method_body_write.json",
            14,
        )
        parity_nodes += check_candidate_wire(
            normalizer,
            args.candidate_block,
            fixture_dir / "authored_block_body_write.json",
            20,
        )
    if args.candidate_raw_range is not None and args.raw_range_fixture is not None:
        raw_fixture = json.loads(args.raw_range_fixture.read_text(encoding="utf-8"))
        pin = raw_fixture.get("pin") if isinstance(raw_fixture, dict) else None
        require(
            isinstance(pin, dict)
            and raw_fixture.get("profile") == "source-span"
            and raw_fixture.get("source_sha256") is not None
            and pin.get("parse_mode") == "Normal"
            and pin.get("source_coverage") == "full-source"
            and pin.get("parse_status") == "accepted"
            and pin.get("root_kind") == "Crystal::ModuleDef"
            and isinstance(pin.get("node_count"), int)
            and isinstance(pin.get("ast"), dict),
            "full RawByteRange fixture is not a complete accepted Pin AST",
        )
        parity_nodes += check_candidate_wire(
            normalizer,
            args.candidate_raw_range,
            args.raw_range_fixture,
            pin["node_count"],
            raw_fixture["source_sha256"],
        )
    print(
        "indexed-write selector and synthetic owner/mutation checks passed"
        + (f"; full Pin AST parity passed for {parity_nodes} nodes" if parity_nodes else "; candidate wires not supplied")
    )
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except CheckError as error:
        print(f"FAIL: {error}", file=sys.stderr)
        raise SystemExit(1)
