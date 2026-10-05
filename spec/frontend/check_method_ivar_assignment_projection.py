#!/usr/bin/env python3
"""Check the fixed method-ivar candidate wire against durable Crystal pin AST fixtures.

This Python-only checker consumes one caller-supplied candidate JSON wire and
the self-contained fixture files. It never reads ignored capture records or
launches Crystal.
"""

from __future__ import annotations

import argparse
import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import sys
import tempfile
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
FIXTURE_DIR = ROOT / "spec/fixtures/oracle/method_ivar_assignment"
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"
METHOD_IVAR_SCHEMA = "method-ivar-assignment-v1"
PIN_COMMIT = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
PIN_COMPILER_SHA256 = "a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6"

# Fixed source identities for all 19 rows. This keeps the public check
# independent of the ignored corpus/capture directory.
CASE_BINDINGS = [
    ("source_revision_private_initialize", "a40e61258ad7a1a194cd0b4206ad571ee74cf030e42a903b8fbbee94457ef160", 203),
    ("public_nominal_method_assignment", "e8219543ff622beb8b8a1365d8d62e25206b55db45e39913eb725ab5b98ca66c", 48),
    ("private_nominal_method_assignment", "dd642bb559affca6e955d7b13cd4a36bf4ea306b0c4fed67d31c6e3aa699224b", 56),
    ("protected_nominal_method_assignment", "88de46cc6152c97c1b418277413cd7941e7ddbf5797fbe32ae475e66953a33e4", 58),
    ("public_method_local_assignment_preservation", "d069c4b27311cc8abaa704710d98acbfa6dda2a5ce0f99c57c042cfbd67f7904", 57),
    ("public_receiver_call_do_block_assignment", "530f7cefa9efd524024fed3541a3064c212d2deebced1613ecf4932df4191174", 77),
    ("receiver_qualified_method_assignment", "d464cef212d721268d2b72bc3398abf1b9e7b7759127ab67a9b371bc4120f6bf", 67),
    ("top_level_assignment", "3309dd6c40c842a8fda3d8cf45179d0b91b1e4712cff74e3fe43ad6fdb57a0ec", 11),
    ("top_level_function_assignment", "ea79f46a8ea3217618c07f638dabaf786a95d2c3ff21129e8e6ac1db9401418f", 39),
    ("direct_nominal_member_assignment", "3e37ad8af47073869e8f2d93c0c92e100b25c0b318868d270bc40b8c5cb1dbf7", 30),
    ("unbound_rhs_name_then_read", "1aaf301a4c3b7e829d334f93f010f6e89b6fa2e5b0411f03b2bed251d0a6c47c", 62),
    ("previously_bound_rhs_name_then_read", "e58936e41d0ef62adb5dfdaed734438479c6d620cd26a9665727a402daba2ba6", 76),
    ("semicolon_separated_method_statements", "2deeeae0401698788ca83956b9759ee1b165258a55ba6b0a99ab35992102b042", 62),
    ("missing_assignment_rhs", "fb7550341984611b1ab9ceadd2b57f4d6d6b1fe2fc8e1aa3704a34214d036414", 46),
    ("malformed_instance_variable_target", "3962d1ac1ffd5cb10e1ca95592913a2d6113699bd4b465d29b85a40e37c5b9cd", 43),
    ("compound_instance_variable_assignment", "3c4c00621e69697fee6b76b5aa5045d3061113a4cb896e45467757e9a4089904", 49),
    ("public_if_body_assignment", "d6dd11e0695d088e2dfe41cba513654d74fe023a731616591547e7ea6e02afc4", 70),
    ("module_private_method_assignment", "47156665b69187e46a5fff354d2b430987526db2536469e04d02f511fb05a85f", 57),
    ("private_method_class_variable_compound_preservation", "e1dc17b73518cc2371eeb99b98f7fb7acc7d9e45084e7042333684b599e44d7e", 73),
]

EXPECTED_COMPLETE = [
    "source_revision_private_initialize",
    "public_nominal_method_assignment",
    "private_nominal_method_assignment",
    "protected_nominal_method_assignment",
    "public_method_local_assignment_preservation",
    "public_receiver_call_do_block_assignment",
    "receiver_qualified_method_assignment",
    "unbound_rhs_name_then_read",
    "previously_bound_rhs_name_then_read",
    "semicolon_separated_method_statements",
    "module_private_method_assignment",
]

# name -> (fixture file SHA-256, pin AST node count, source byte count, root kind)
FIXTURE_BINDINGS = {
    "source_revision_private_initialize": (
        "61a31639d8e3901403ca7fdac6b8ee7c6046ba19010f37211c3805d24e452e93", 26, 203, "Crystal::ClassDef",
    ),
    "public_nominal_method_assignment": (
        "1d63e6cdef16681996993aff973c6ee639b7635c7a3883d5bd8c4c6c04692354", 6, 48, "Crystal::ClassDef",
    ),
    "private_nominal_method_assignment": (
        "2daeb42ef145357a7d72d124145328b1bbb2634349a83e19b07fb146676a92d1", 7, 56, "Crystal::ClassDef",
    ),
    "protected_nominal_method_assignment": (
        "2941faa290789ebb68d080391c0f7dea52174a27fd96d81cfdd22fde3edec647", 7, 58, "Crystal::ClassDef",
    ),
    "public_method_local_assignment_preservation": (
        "20562c7e83b8b06cbf7cbe57e1a5fc5a2ce6fc992663804f5c5912b0fa47d82b", 8, 57, "Crystal::ClassDef",
    ),
    "public_receiver_call_do_block_assignment": (
        "4a237190a76a8c095904dd7cff115054510856c4f956c9b2e1eb5c3868c8c81c", 9, 77, "Crystal::ClassDef",
    ),
    "receiver_qualified_method_assignment": (
        "bb4e41e1b2bbd29bf05bedfbef43e0621cd33979a8ec9262f48a0777fa872939", 10, 67, "Crystal::ClassDef",
    ),
    "unbound_rhs_name_then_read": (
        "c27867182ae6430d44d63ea700eb8163349512a08fd4b1797bb070dc9ac5de92", 8, 62, "Crystal::ClassDef",
    ),
    "previously_bound_rhs_name_then_read": (
        "81c176723251a174f0ff85bc08f36006197b92f97d619bf19a9d770acb6c5548", 11, 76, "Crystal::ClassDef",
    ),
    "semicolon_separated_method_statements": (
        "f54d47b6a4efe745c759d8985c3e18c6574dfefd3b65946ecfe149cc42be48b8", 11, 62, "Crystal::ClassDef",
    ),
    "module_private_method_assignment": (
        "ca2f7bcc60e9c057eb5b19cc27cf323d4ca3da47ca1f1798b24b0c9c453deac1", 7, 57, "Crystal::ModuleDef",
    ),
}


class CheckError(RuntimeError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckError(message)


def sha256_bytes(value: bytes) -> str:
    return hashlib.sha256(value).hexdigest()


def sha256_file(path: Path) -> str:
    return sha256_bytes(path.read_bytes())


def load_json(path: Path) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        raise CheckError(f"cannot read JSON {path}: {error}") from error


def load_normalizer() -> Any:
    spec = importlib.util.spec_from_file_location("method_ivar_projection_normalizer", NORMALIZER_PATH)
    if spec is None or spec.loader is None:
        raise CheckError("cannot load SourceSpan normalizer")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(spec.name, None)
        raise
    return module


def load_fixtures(normalizer: Any) -> dict[str, dict[str, Any]]:
    require(FIXTURE_DIR.is_dir() and not FIXTURE_DIR.is_symlink(), "durable fixture directory is missing or symlinked")
    paths = sorted(FIXTURE_DIR.glob("*.json"))
    require({path.stem for path in paths} == set(FIXTURE_BINDINGS), "fixture inventory differs from the fixed 11-row set")
    fixtures: dict[str, dict[str, Any]] = {}
    total_nodes = 0
    total_source_bytes = 0
    for name, (expected_file_sha, expected_nodes, expected_source_bytes, expected_root) in FIXTURE_BINDINGS.items():
        path = FIXTURE_DIR / f"{name}.json"
        require(path.is_file() and not path.is_symlink(), f"fixture is missing or symlinked: {name}")
        require(sha256_file(path) == expected_file_sha, f"durable pin fixture bytes changed: {name}")
        fixture = load_json(path)
        source = fixture.get("source")
        require(
            set(fixture) == {"schema", "profile", "source_sha256", "source", "pin"}
            and fixture.get("schema") == 1
            and fixture.get("profile") == "source-span"
            and isinstance(source, str),
            f"fixture envelope changed: {name}",
        )
        encoded = source.encode("ascii")
        source_sha = sha256_bytes(encoded)
        require(len(encoded) == expected_source_bytes, f"fixture source byte count changed: {name}")
        require(fixture.get("source_sha256") == source_sha, f"fixture source digest is invalid: {name}")
        pin = fixture.get("pin")
        require(
            isinstance(pin, dict)
            and set(pin) == {"commit", "compiler_sha256", "parse_mode", "parse_status", "root_kind", "node_count", "ast"}
            and pin.get("commit") == PIN_COMMIT
            and pin.get("compiler_sha256") == PIN_COMPILER_SHA256
            and pin.get("parse_mode") == "Normal"
            and pin.get("parse_status") == "accepted"
            and pin.get("root_kind") == expected_root
            and pin.get("node_count") == expected_nodes,
            f"fixture pin identity/count changed: {name}",
        )
        require(isinstance(pin.get("ast"), dict) and pin["ast"].get("kind") == expected_root,
                f"fixture pin AST root differs from its binding: {name}")
        try:
            normalizer.validate_fixture_profile(
                fixture["profile"],
                def_field_schema=DEF_SCHEMA,
                ast_field_schema=AST_SCHEMA,
                property_schema=None,
                method_ivar_assignment_schema=METHOD_IVAR_SCHEMA,
            )
            normalizer.SourceSpanProjector.validate_pin_def_field_schema(pin["ast"], DEF_SCHEMA)
            normalizer.SourceSpanProjector.validate_pin_ast_field_schema(pin["ast"], AST_SCHEMA)
        except normalizer.ProjectionError as error:
            raise CheckError(f"fixture violates the established {DEF_SCHEMA}/{AST_SCHEMA} selector: {name}: {error}") from error
        fixtures[name] = fixture
        total_nodes += expected_nodes
        total_source_bytes += expected_source_bytes
    require(total_nodes == 110 and total_source_bytes == 823, "authenticated fixture census changed")
    return fixtures


def candidate_rows(path: Path) -> list[dict[str, Any]]:
    document = load_json(path)
    require(isinstance(document, dict) and set(document) == {"schema", "candidate", "cases"},
            "candidate wire envelope changed")
    require(document.get("schema") == 1 and document.get("candidate") == "AdamasV2",
            "candidate wire identity changed")
    rows = document.get("cases")
    require(isinstance(rows, list) and len(rows) == len(CASE_BINDINGS), "candidate row count differs from the 19-row corpus")
    for index, (row, (expected_name, expected_sha, expected_bytes)) in enumerate(zip(rows, CASE_BINDINGS, strict=True)):
        require(isinstance(row, dict) and set(row) == {"name", "source_sha256", "status", "issue", "tree"},
                f"candidate row {index + 1} has an unexpected wire shape")
        require(row.get("name") == expected_name and row.get("source_sha256") == expected_sha,
                f"candidate row {index + 1} identity/order differs from the frozen source roster")
        status = row.get("status")
        require(status in {"Complete", "Unsupported"},
                f"candidate row {expected_name} has status outside the intended Complete/Unsupported contract: {status}")
        if status == "Complete":
            tree = row.get("tree")
            require(row.get("issue") is None and isinstance(tree, dict)
                    and set(tree) == {"source_sha256", "node_count", "root"}
                    and tree.get("source_sha256") == expected_sha
                    and type(tree.get("node_count")) is int
                    and tree["node_count"] > 0
                    and isinstance(tree.get("root"), dict),
                    f"Complete candidate row {expected_name} lacks its exact source tree")
        else:
            issue = row.get("issue")
            span = issue.get("range") if isinstance(issue, dict) else None
            require(row.get("tree") is None and isinstance(issue, dict)
                    and set(issue) == {"code", "message", "range"}
                    and isinstance(issue.get("code"), str)
                    and isinstance(issue.get("message"), str)
                    and isinstance(span, list)
                    and len(span) == 2
                    and all(type(value) is int for value in span)
                    and 0 <= span[0] <= span[1] <= expected_bytes,
                    f"Unsupported candidate row {expected_name} must be tree-free with a source-bounded issue")
    complete = [row["name"] for row in rows if row["status"] == "Complete"]
    require(complete == EXPECTED_COMPLETE, f"candidate Complete set/order changed: {complete}")
    require(sum(row["status"] == "Unsupported" for row in rows) == 8,
            "candidate must retain exactly eight tree-free Unsupported rows")
    return rows


def write_single_row(directory: Path, row: dict[str, Any], *, name: str = "candidate.json") -> Path:
    path = directory / name
    single = copy.deepcopy(row)
    single["name"] = "source-span"
    path.write_text(json.dumps({"schema": 1, "candidate": "AdamasV2", "cases": [single]}, sort_keys=True) + "\n",
                    encoding="utf-8")
    return path


def compare_fixture(normalizer: Any, row: dict[str, Any], fixture: dict[str, Any]) -> dict[str, Any]:
    with tempfile.TemporaryDirectory(prefix="method-ivar-projection-") as temporary:
        candidate_path = write_single_row(Path(temporary), row)
        fixture_path = Path(temporary) / "fixture.json"
        fixture_path.write_text(json.dumps(fixture, sort_keys=True) + "\n", encoding="utf-8")
        return normalizer.compare_files(
            candidate_path,
            fixture_path,
            def_field_schema=DEF_SCHEMA,
            ast_field_schema=AST_SCHEMA,
            method_ivar_assignment_schema=METHOD_IVAR_SCHEMA,
        )


def find_instance_var_assignment_target(node: dict[str, Any]) -> dict[str, Any] | None:
    if node.get("kind") == "Assign":
        children = node.get("children")
        if isinstance(children, list) and len(children) == 2 and children[0].get("kind") == "InstanceVariable":
            return children[0]
    for child in node.get("children", []):
        found = find_instance_var_assignment_target(child)
        if found is not None:
            return found
    return None


def check_target_kind_transplant_rejected(normalizer: Any, row: dict[str, Any], fixture: dict[str, Any]) -> None:
    forged = copy.deepcopy(row)
    target = find_instance_var_assignment_target(forged["tree"]["root"])
    require(target is not None, "positive donor lacks its source-owned InstanceVariable assignment target")
    target["kind"] = "ClassVariable"
    with tempfile.TemporaryDirectory(prefix="method-ivar-target-transplant-") as temporary:
        directory = Path(temporary)
        candidate_path = write_single_row(directory, forged, name="forged.json")
        fixture_path = directory / "fixture.json"
        fixture_path.write_text(json.dumps(fixture, sort_keys=True) + "\n", encoding="utf-8")
        try:
            normalizer.compare_files(
                candidate_path,
                fixture_path,
                def_field_schema=DEF_SCHEMA,
                ast_field_schema=AST_SCHEMA,
            )
        except normalizer.ProjectionError as error:
            require("ClassVariable Assign is only admitted as a direct nominal-body member" in str(error),
                    f"target transplant failed at an unrelated guard: {error}")
            return
    raise CheckError("InstanceVariable-to-ClassVariable target transplant was accepted")


def find_block_ivar_assignment(node: dict[str, Any]) -> dict[str, Any] | None:
    if node.get("kind") == "CallWithBlock":
        children = node.get("children", [])
        if len(children) == 2 and children[1].get("kind") == "Block":
            block_children = children[1].get("children", [])
            if len(block_children) == 1 and block_children[0].get("kind") == "Assign":
                assignment = block_children[0]
                target_value = assignment.get("children", [])
                if len(target_value) == 2 and target_value[0].get("kind") == "InstanceVariable":
                    return assignment
    for child in node.get("children", []):
        found = find_block_ivar_assignment(child)
        if found is not None:
            return found
    return None


def expect_projection_rejection(
    normalizer: Any,
    row: dict[str, Any],
    fixture: dict[str, Any],
    *,
    label: str,
    expected_message: str,
) -> str:
    try:
        compare_fixture(normalizer, row, fixture)
    except normalizer.ProjectionError as error:
        require(expected_message in str(error), f"{label} failed at an unrelated guard: {error}")
        return str(error)
    raise CheckError(f"{label} was accepted")


def check_block_source_mutants(
    normalizer: Any,
    row: dict[str, Any],
    fixture: dict[str, Any],
) -> list[dict[str, str]]:
    donor = find_block_ivar_assignment(row["tree"]["root"])
    require(donor is not None, "direct CallWithBlock donor lacks its singleton IVar assignment")
    mutations: list[tuple[str, Any, str]] = []

    def forged(mutator: Any) -> dict[str, Any]:
        candidate = copy.deepcopy(row)
        assignment = find_block_ivar_assignment(candidate["tree"]["root"])
        require(assignment is not None, "copied donor lost its singleton IVar assignment")
        mutator(assignment)
        return candidate

    mutations.extend([
        ("target-kind-transplant", forged(lambda node: node["children"][0].update(kind="ClassVariable")),
         "exact Assign(InstanceVariable, NumberLiteral) wire shape"),
        ("source-name-forgery", forged(lambda node: node["children"][0].update(name="@other")),
         "exact source instance-variable name"),
        ("assign-span-drift", forged(lambda node: node.update(span=[node["span"][0] + 1, node["span"][1]])),
         "Assign span must run"),
        ("assign-extra-metadata", forged(lambda node: node.update(name="forged")),
         "exact Assign(InstanceVariable, NumberLiteral) wire shape"),
        ("assign-true-flag", forged(lambda node: node.update(path_is_absolute=True)),
         "exact Assign(InstanceVariable, NumberLiteral) wire shape"),
        ("target-span-drift", forged(lambda node: node["children"][0].update(span=[node["children"][0]["span"][0], node["children"][0]["span"][1] - 1])),
         "exact source instance-variable name"),
        ("number-span-drift", forged(lambda node: node["children"][1].update(span=[node["children"][1]["span"][0] - 1, node["children"][1]["span"][1]])),
         "exact source spelling"),
        ("number-payload-forgery", forged(lambda node: node["children"][1]["integer_literal"].update(raw_spelling="2")),
         "exact source spelling"),
    ])

    observed: list[dict[str, str]] = []
    for label, candidate, expected in mutations:
        message = expect_projection_rejection(
            normalizer, candidate, fixture, label=label, expected_message=expected
        )
        observed.append({"label": label, "error": message})

    # Change only the authored target/operator corridor while preserving every
    # later byte offset. The altered source identity is rebound in this temporary
    # fixture so rejection must come from the exact one-'=' owner guard.
    operator_row = copy.deepcopy(row)
    operator_fixture = copy.deepcopy(fixture)
    source = operator_fixture["source"].encode("ascii")
    source_start = operator_fixture["source"].index("@value = 1")
    operator_source = source[:source_start] + b"@value+= 1" + source[source_start + len("@value = 1"):]
    require(len(operator_source) == len(source), "operator mutant unexpectedly shifted fixture offsets")
    source_digest = sha256_bytes(operator_source)
    operator_fixture["source"] = operator_source.decode("ascii")
    operator_fixture["source_sha256"] = source_digest
    operator_row["source_sha256"] = source_digest
    operator_row["tree"]["source_sha256"] = source_digest
    message = expect_projection_rejection(
        normalizer,
        operator_row,
        operator_fixture,
        label="compound-equals-source-mutant",
        expected_message="exactly one equals token and horizontal trivia",
    )
    observed.append({"label": "compound-equals-source-mutant", "error": message})
    return observed


def check_owner_position_guards(
    normalizer: Any,
    row: dict[str, Any],
    fixture: dict[str, Any],
) -> list[dict[str, str]]:
    direct = find_block_ivar_assignment(row["tree"]["root"])
    require(direct is not None, "owner-position donor lacks direct IVar assignment")

    # First verify that the direct nominal MethodBody slot is the valid donor.
    compare_fixture(normalizer, row, fixture)

    # Rebind an exact source and tree as `local = @items.each do ... end`.
    # Only the candidate ownership path changes; the block and assignment stay
    # source-identical after a uniform byte shift.
    source = fixture["source"].encode("ascii")
    insertion = row["tree"]["root"]["span"][0]
    call_with_block = next(
        node for node in _walk(row["tree"]["root"]) if node.get("kind") == "CallWithBlock"
    )
    insertion = call_with_block["span"][0]
    prefix = b"x = "
    rhs_source = source[:insertion] + prefix + source[insertion:]
    rhs_digest = sha256_bytes(rhs_source)
    rhs_fixture = copy.deepcopy(fixture)
    rhs_fixture["source"] = rhs_source.decode("ascii")
    rhs_fixture["source_sha256"] = rhs_digest
    rhs_row = copy.deepcopy(row)
    rhs_row["source_sha256"] = rhs_digest
    rhs_row["tree"]["source_sha256"] = rhs_digest

    def shift_span(node: dict[str, Any], field: str) -> None:
        span = node.get(field)
        if not isinstance(span, list) or len(span) != 2:
            return
        start, end = span
        if start >= insertion:
            node[field] = [start + len(prefix), end + len(prefix)]
        elif end > insertion:
            node[field] = [start, end + len(prefix)]

    def shift_tree(node: dict[str, Any]) -> None:
        if node.get("kind") == "MethodBody":
            span = node.get("span")
            node["span"] = [span[0], span[1] + len(prefix)]
        else:
            shift_span(node, "span")
        shift_span(node, "name_span")
        shift_span(node, "end_span")
        for child in node.get("children", []):
            shift_tree(child)

    root = rhs_row["tree"]["root"]
    shift_tree(root)
    method_body = next(node for node in _walk(root) if node.get("kind") == "MethodBody")
    call = next(node for node in _walk(root) if node.get("kind") == "CallWithBlock")
    node_count = rhs_row["tree"]["node_count"]
    local_var = {
        "ref": node_count,
        "kind": "Var",
        "span": [insertion, insertion + 1],
        "name": "x",
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": [],
    }
    local_assign = {
        "ref": node_count + 1,
        "kind": "Assign",
        "span": [insertion, call["span"][1]],
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": [local_var, call],
    }
    method_body["children"] = [local_assign]
    rhs_row["tree"]["node_count"] = node_count + 2
    message = expect_projection_rejection(
        normalizer,
        rhs_row,
        rhs_fixture,
        label="local-assignment-rhs-graft",
        expected_message="direct nominal MethodBody owner slot",
    )

    # Direct MethodDef projection under a visibility owner receives no new
    # permission; only the actual nominal-body dispatcher sets that scope.
    method = next(node for node in _walk(row["tree"]["root"]) if node.get("kind") == "MethodDef")
    projector = normalizer.SourceSpanProjector(
        fixture["source"].encode("ascii"),
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
        method_ivar_assignment_schema=METHOD_IVAR_SCHEMA,
    )
    try:
        projector.emit(copy.deepcopy(method), context="visibility-method")
    except normalizer.ProjectionError as error:
        require("direct nominal MethodBody owner slot" in str(error),
                f"visibility owner was rejected at an unrelated guard: {error}")
        visibility_error = str(error)
    else:
        raise CheckError("visibility-method context received the direct nominal block permission")
    return [
        {"label": "local-assignment-rhs-graft", "error": message},
        {"label": "visibility-method-owner", "error": visibility_error},
    ]


def _walk(node: dict[str, Any]):
    yield node
    for child in node.get("children", []):
        yield from _walk(child)


def check_selector_denials(normalizer: Any, row: dict[str, Any], fixture: dict[str, Any]) -> list[str]:
    errors: list[str] = []
    try:
        with tempfile.TemporaryDirectory(prefix="method-ivar-default-denial-") as temporary:
            candidate_path = write_single_row(Path(temporary), row)
            fixture_path = Path(temporary) / "fixture.json"
            fixture_path.write_text(json.dumps(fixture, sort_keys=True) + "\n", encoding="utf-8")
            normalizer.compare_files(
                candidate_path,
                fixture_path,
                def_field_schema=DEF_SCHEMA,
                ast_field_schema=AST_SCHEMA,
            )
    except normalizer.ProjectionError as error:
        require("CallWithBlock requires the explicit call-block-full-ast-v1 Def and AST schemas" in str(error),
                f"selector omission was rejected at an unrelated guard: {error}")
        errors.append(str(error))
    else:
        raise CheckError("method IVar block projected without its explicit selector")

    for kwargs in (
        {"property_schema": "property-nominal-v1"},
        {"union_type_schema": "union-type-v1", "def_field_schema": "shared-types-v1"},
        {"nominal_constant_schema": "nominal-constant-v1", "property_schema": "property-nominal-v1"},
    ):
        arguments = {
            "def_field_schema": DEF_SCHEMA,
            "ast_field_schema": AST_SCHEMA,
            "method_ivar_assignment_schema": METHOD_IVAR_SCHEMA,
            **kwargs,
        }
        try:
            normalizer.SourceSpanProjector(b"", **arguments)
        except normalizer.ProjectionError as error:
            require("method-ivar-assignment-v1 requires call-block-full-ast-v1 Def and generic-types-v2 AST" in str(error),
                    f"incompatible selector pair was rejected at an unrelated guard: {error}")
            errors.append(str(error))
        else:
            raise CheckError(f"method-ivar selector combined with incompatible schemas: {kwargs}")
    return errors


def check(path: Path) -> tuple[int, int, list[dict[str, str]], list[dict[str, str]], list[str]]:
    normalizer = load_normalizer()
    fixtures = load_fixtures(normalizer)
    rows = candidate_rows(path)
    row_by_name = {row["name"]: row for row in rows}
    projected = 0
    for name in EXPECTED_COMPLETE:
        row = row_by_name[name]
        fixture = fixtures[name]
        require(row["source_sha256"] == fixture["source_sha256"], f"candidate and pin source differ: {name}")
        try:
            compare_fixture(normalizer, row, fixture)
        except normalizer.ProjectionError as error:
            raise CheckError(f"candidate projection differs from the exact pin AST for {name}: {error}") from error
        projected += fixture["pin"]["node_count"]
    donor = row_by_name["public_nominal_method_assignment"]
    check_target_kind_transplant_rejected(normalizer, donor, fixtures["public_nominal_method_assignment"])
    block_name = "public_receiver_call_do_block_assignment"
    block_row = row_by_name[block_name]
    block_fixture = fixtures[block_name]
    block_mutants = check_block_source_mutants(normalizer, block_row, block_fixture)
    owner_guards = check_owner_position_guards(normalizer, block_row, block_fixture)
    selector_denials = check_selector_denials(normalizer, block_row, block_fixture)
    return projected, sum(len(fixtures[name]["source"].encode("ascii")) for name in EXPECTED_COMPLETE), block_mutants, owner_guards, selector_denials


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("candidate_json", type=Path, help="one captured 19-row candidate full-AST wire")
    args = parser.parse_args()
    try:
        nodes, source_bytes, block_mutants, owner_guards, selector_denials = check(args.candidate_json)
    except CheckError as error:
        print(f"method-ivar projection check failed: {error}", file=sys.stderr)
        return 1
    except Exception as error:
        print(f"method-ivar projection check failed: {type(error).__name__}: {error}", file=sys.stderr)
        return 1
    print(
        "method-ivar projection passed: 11 exact pin fixtures, "
        f"{nodes} nodes/{source_bytes} source bytes; candidate wire 11 Complete/8 Unsupported; "
        "InstanceVariable-to-ClassVariable transplant rejected; "
        f"{len(block_mutants)} block source mutants, {len(owner_guards)} owner-position guards, "
        f"{len(selector_denials)} selector denials rejected"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
