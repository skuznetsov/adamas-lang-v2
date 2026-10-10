#!/usr/bin/env python3
"""Compare the selected full-AST elsif projection and validate strict v4 wire.

Five checked-in source/capture pairs are byte-for-byte copies of authenticated
Pin 1.21.1 full-AST observations. Candidate-only guard controls below are
explicitly not Pin parity evidence. Public artifact controls use a synthetic
caller-bound envelope to exercise validate_artifact_bytes; they do not claim
verifier-produced source-closure provenance.
"""

from __future__ import annotations

import argparse
import copy
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import sys
from typing import Any, Callable


REPOSITORY = Path(__file__).resolve().parents[2]
FIXTURE_ROOT = REPOSITORY / "spec/frontend/fixtures/parser_source_span_elsif_chain"
PIN_ROOT = REPOSITORY / ".cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source"
CRYSTAL = PIN_ROOT / ".build/crystal"
PIN_COMMIT = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
PIN_TREE = "730a7bb495489de56f9d9681e2f6fbcf86d64794"
PIN_COMPILER_SHA256 = "a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6"
FIXTURES: dict[str, dict[str, str]] = {
    "single_else": {
        "source_sha256": "1db8efad6337abf43fd57a66ef52b778bfc92be87b6eecca7ae6f55826401557",
        "capture_sha256": "91b17c19bb4e9721ee88d4317781f086108863ccae0e80a915e0fc5f823b23f2",
        "source_path": "/private/tmp/adamas-v2-elsif-pin-20261010-01/sources/single_else.cr",
        "capture_path": "/private/tmp/adamas-v2-elsif-pin-20261010-01/runs/84a9664c1b494ced4bf8ab9aff25478b758d8b95/single_else.cr.stdout.raw",
    },
    "multiple_else": {
        "source_sha256": "9fc7e93f34b8530aab6e0e41def0f20fda899129e559130130f8359d238cb116",
        "capture_sha256": "099a1626e77a82a89adfba8c6d1fef1ab5e804258eda04e9d9e4d5959a10bf26",
        "source_path": "/private/tmp/adamas-v2-elsif-pin-20261010-01/sources/multiple_else.cr",
        "capture_path": "/private/tmp/adamas-v2-elsif-pin-20261010-01/runs/84a9664c1b494ced4bf8ab9aff25478b758d8b95/multiple_else.cr.stdout.raw",
    },
    "single_no_final_else": {
        "source_sha256": "845ba8c464bbc14f21565afcb94542f7553a4ac54b67d4e952c493e3b7334412",
        "capture_sha256": "d3ffecba7f612192d1155185e2ac6449738a54c97d5b8f5540461358e01b6248",
        "source_path": "/private/tmp/adamas-v2-elsif-pin-20261010-01/sources/single_no_final_else.cr",
        "capture_path": "/private/tmp/adamas-v2-elsif-pin-20261010-01/runs/84a9664c1b494ced4bf8ab9aff25478b758d8b95/single_no_final_else.cr.stdout.raw",
    },
    "lexical_lookalike": {
        "source_sha256": "f6ebc3d12719db18ff5adae5b727b2c96f07ed596b78d786763eced618d2f631",
        "capture_sha256": "cb5634e37b944ccc4e43aaa1800729cb470cac7e51bd054aed3d061ff15651c9",
        "source_path": "/private/tmp/adamas-v2-elsif-pin-20261010-01/sources/lexical_lookalike.cr",
        "capture_path": "/private/tmp/adamas-v2-elsif-pin-20261010-01/runs/84a9664c1b494ced4bf8ab9aff25478b758d8b95/lexical_lookalike.cr.stdout.raw",
    },
    "callback_chain": {
        "source_sha256": "1999cc42c389d22754ca0b4ead207b31e720a3df01b8dcf80d3385cb406d3f86",
        "capture_sha256": "b99b23fd24eb553c8b99217ad27af7d3166cc9f97db095c54b75f9face7d0d35",
        "source_path": "/private/tmp/adamas-v2-elsif-hex-callback-review-20261010-01/sources/callback_chain.cr",
        "capture_path": "/private/tmp/adamas-v2-elsif-hex-callback-review-20261010-01/runs/84a9664c1b494ced4bf8ab9aff25478b758d8b95/callback_chain.cr.stdout.raw",
    },
}

DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"
ELSIF_SCHEMA = "if-elsif-chain-v1"
CALLBACK_SELECTORS = {
    "block_parameter_schema": "call-block-params-v1",
    "block_ast_schema": "source-span-full-ast-block-v1",
    "unary_not_schema": "unary-not-v1",
}
MAX_CHILD_SECONDS = 120


class CheckError(RuntimeError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckError(message)


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def write_once(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(descriptor, "wb") as stream:
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
    except BaseException:
        try:
            path.unlink()
        except OSError:
            pass
        raise


def write_json_once(path: Path, value: Any) -> None:
    write_once(path, (json.dumps(value, sort_keys=True, indent=2) + "\n").encode("utf-8"))


def load_module(path: Path, name: str) -> Any:
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise CheckError(f"cannot load Python module at {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(name, None)
        raise
    return module


def input_paths() -> list[Path]:
    paths = [REPOSITORY / "src/adamas_v2.cr"]
    paths.extend(sorted((REPOSITORY / "src/adamas_v2").rglob("*.cr")))
    paths.extend(sorted(FIXTURE_ROOT.glob("*.cr")))
    paths.extend(sorted(FIXTURE_ROOT.glob("*.json")))
    paths.extend([
        REPOSITORY / "tools/candidate/source_span_candidate_wire.cr",
        REPOSITORY / "tools/candidate/source_span_pin_normalizer.py",
        REPOSITORY / "tools/candidate/source_span_elsif_projection.py",
        REPOSITORY / "tools/candidate/compare_native_slice.py",
        REPOSITORY / "tools/candidate/source_closure_candidate_tree/wire.py",
        REPOSITORY / "tools/candidate/source_closure_candidate_tree/elsif_chain_validation.py",
        REPOSITORY / "tools/candidate/source_closure_candidate_schema_v4.json",
        REPOSITORY / "tools/oracle/source_span_full_ast.cr",
        REPOSITORY / "tools/candidate/capture_source_span_fixture.py",
        Path(__file__).resolve(),
        CRYSTAL,
    ])
    for row in FIXTURES.values():
        paths.extend([Path(row["source_path"]), Path(row["capture_path"])])
    return sorted(set(paths), key=lambda path: str(path))


def input_snapshot() -> dict[str, dict[str, Any]]:
    result: dict[str, dict[str, Any]] = {}
    for path in input_paths():
        require(path.is_file() and not path.is_symlink(), f"input is not a regular non-symlink file: {path}")
        data = path.read_bytes()
        key = str(path.relative_to(REPOSITORY)) if path.is_relative_to(REPOSITORY) else str(path)
        result[key] = {"bytes": len(data), "sha256": sha256(data)}
    crystal_key = str(CRYSTAL.relative_to(REPOSITORY))
    require(result[crystal_key]["sha256"] == PIN_COMPILER_SHA256, "pinned Crystal compiler digest changed")
    for name, row in FIXTURES.items():
        source = FIXTURE_ROOT / f"{name}.cr"
        capture = FIXTURE_ROOT / f"{name}.json"
        require(result[str(source.relative_to(REPOSITORY))]["sha256"] == row["source_sha256"], f"{name} checked-in source digest changed")
        require(result[str(capture.relative_to(REPOSITORY))]["sha256"] == row["capture_sha256"], f"{name} checked-in capture digest changed")
        require(result[row["source_path"]]["sha256"] == row["source_sha256"], f"{name} retained source digest changed")
        require(result[row["capture_path"]]["sha256"] == row["capture_sha256"], f"{name} retained Pin output digest changed")
    return result


def crystal_env(run_root: Path) -> dict[str, str]:
    require(CRYSTAL.is_file() and os.access(CRYSTAL, os.X_OK), "pinned Crystal executable is unavailable")
    pinned_lib = PIN_ROOT / "lib"
    pinned_src = PIN_ROOT / "src"
    require(pinned_lib.is_dir() and pinned_src.is_dir(), "pinned Crystal libraries are unavailable")
    dirs = [run_root / "crystal-cache", run_root / "tmp", run_root / "xdg-cache"]
    for directory in dirs:
        directory.mkdir(mode=0o700)
    return {
        "PATH": "/opt/homebrew/bin:/opt/homebrew/opt/llvm/bin:/usr/bin:/bin",
        "LANG": "C",
        "LC_ALL": "C",
        "SDKROOT": "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk",
        "DEVELOPER_DIR": "/Library/Developer/CommandLineTools",
        "LIBRARY_PATH": "/opt/homebrew/lib",
        "CRYSTAL_LIBRARY_PATH": "/opt/homebrew/lib",
        "CRYSTAL_PATH": os.pathsep.join((str(REPOSITORY / "src"), str(pinned_lib), str(pinned_src))),
        "CRYSTAL_CACHE_DIR": str(dirs[0]),
        "TMPDIR": str(dirs[1]),
        "XDG_CACHE_HOME": str(dirs[2]),
    }


def read_fixture(name: str) -> tuple[bytes, dict[str, Any]]:
    require(name in FIXTURES, f"unknown fixture {name}")
    source_path = FIXTURE_ROOT / f"{name}.cr"
    capture_path = FIXTURE_ROOT / f"{name}.json"
    source = source_path.read_bytes()
    capture_bytes = capture_path.read_bytes()
    require(sha256(source) == FIXTURES[name]["source_sha256"], f"{name} source hash differs")
    require(sha256(capture_bytes) == FIXTURES[name]["capture_sha256"], f"{name} Pin capture hash differs")
    capture = json.loads(capture_bytes)
    require(capture.get("schema") == 1, f"{name} has an unsupported capture schema")
    require(capture.get("profile") == "source-span-full-file-pin-ast-v1", f"{name} is not a full-file Pin observation")
    require(capture.get("root_kind") == "Crystal::ClassDef", f"{name} has an unexpected Pin root")
    require(capture.get("source_sha256") == sha256(source) and capture.get("source_bytes") == len(source), f"{name} capture source identity differs")
    pin = capture.get("pin")
    require(
        isinstance(pin, dict)
        and pin.get("version") == "1.21.1"
        and pin.get("commit") == PIN_COMMIT
        and pin.get("tree") == PIN_TREE
        and pin.get("parse_mode") == "Normal"
        and pin.get("eof_checked") is True,
        f"{name} Pin capture lineage is incomplete",
    )
    retained = json.loads(Path(FIXTURES[name]["capture_path"]).read_bytes())
    require(retained == capture, f"{name} checked-in capture differs from its retained raw Pin output")
    return source, capture


def pin_adapter(source: bytes, capture: dict[str, Any]) -> dict[str, Any]:
    pin = capture["pin"]
    return {
        "schema": 1,
        "profile": "source-span",
        "source": source.decode("utf-8"),
        "source_sha256": sha256(source),
        "pin": {
            "commit": pin["commit"],
            "parse_mode": pin["parse_mode"],
            "ast": capture["ast"],
            "node_count": capture["node_count"],
        },
    }


def candidate_input(source: bytes) -> dict[str, Any]:
    return {"source": source.decode("utf-8"), "source_sha256": sha256(source)}


def wire_range(value: list[int] | None) -> dict[str, Any] | None:
    if value is None:
        return None
    return {"revision_ref": "r0", "start_byte": value[0], "end_byte": value[1]}


def wire_literal(value: Any) -> dict[str, Any] | None:
    if value is None:
        return None
    kind = value["kind"]
    numeric_type = "UInt64" if kind == "DecimalUInt64" else "Int64"
    return {
        "kind": kind,
        "raw_spelling": value["raw_spelling"],
        "value": {"type": numeric_type, "decimal": str(value["value"])},
    }


def wire_tree(candidate_root: dict[str, Any]) -> dict[str, Any]:
    nodes_by_ref: dict[int, dict[str, Any]] = {}
    pending = [candidate_root]
    while pending:
        node = pending.pop()
        ref = node.get("ref")
        require(type(ref) is int and ref not in nodes_by_ref, "candidate refs are duplicate or malformed")
        nodes_by_ref[ref] = node
        children = node.get("children")
        require(type(children) is list, f"candidate node {ref} has no ordered child list")
        pending.extend(reversed(children))
    require(set(nodes_by_ref) == set(range(len(nodes_by_ref))), "candidate refs are not dense")

    rows: list[dict[str, Any]] = []
    for ref in range(len(nodes_by_ref)):
        raw = nodes_by_ref[ref]
        span = raw.get("span")
        require(type(span) is list and len(span) == 2, f"candidate node {ref} has no exact span")
        children = raw["children"]
        rows.append({
            "ref": {"arena_ref": "a0", "slot": ref},
            "kind": raw["kind"],
            "span": wire_range(span),
            "name": raw.get("name"),
            "value": raw.get("value"),
            "call_form": raw.get("call_form"),
            "name_span": wire_range(raw.get("name_span")),
            "path_is_absolute": raw.get("path_is_absolute", False),
            "is_struct": raw.get("is_struct", False),
            "is_abstract": raw.get("is_abstract", False),
            "visibility": raw.get("visibility"),
            "end_span": wire_range(raw.get("end_span")),
            "integer_literal": wire_literal(raw.get("integer_literal")),
            "header_span": wire_range(raw.get("header_span")),
            "children": [{"arena_ref": "a0", "slot": child["ref"]} for child in children],
            "block_parameters": [
                {
                    "name": parameter["name"],
                    "name_span": wire_range(parameter["name_span"]),
                }
                for parameter in raw.get("block_parameters", [])
            ],
        })
    root_ref = candidate_root["ref"]
    return {
        "revision_ref": "r0",
        "arena_ref": "a0",
        "root": {"arena_ref": "a0", "slot": root_ref},
        "allocated_node_count": len(rows),
        "nodes": rows,
    }


def candidate_tree_from_file(path: Path) -> tuple[dict[str, Any], dict[str, Any]]:
    candidate = json.loads(path.read_text(encoding="utf-8"))
    require(candidate.get("schema") == 1 and candidate.get("candidate") == "AdamasV2", "candidate wire identity changed")
    cases = candidate.get("cases")
    require(type(cases) is list and len(cases) == 1, "candidate CLI must emit exactly one case")
    row = cases[0]
    require(row.get("status") == "Complete", f"candidate parse is not Complete: {row.get('status')}")
    wrapper = row.get("tree")
    require(type(wrapper) is dict, "candidate omitted its tree")
    root = wrapper.get("root")
    require(type(root) is dict, "candidate tree omitted its root node")
    return wrapper, wire_tree(root)


def run_candidate(
    source: bytes,
    label: str,
    case_dir: Path,
    candidate_wire_path: Path,
    runner: Any,
    *,
    ast_schema: str = AST_SCHEMA,
) -> tuple[dict[str, Any], dict[str, Any], dict[str, Any]]:
    case_dir.mkdir(mode=0o700)
    input_path = case_dir / "candidate-input.json"
    output_path = case_dir / "candidate-wire.json"
    write_json_once(input_path, candidate_input(source))
    env = crystal_env(case_dir)
    command = [str(CRYSTAL), str(candidate_wire_path), str(input_path), str(output_path), ast_schema]
    child = runner.run_bounded(command, cwd=REPOSITORY, env=env, timeout=MAX_CHILD_SECONDS, label=f"{label} candidate parse")
    write_once(case_dir / "candidate.stdout", child.stdout.encode("utf-8"))
    write_once(case_dir / "candidate.stderr", child.stderr.encode("utf-8"))
    require(child.returncode == 0, f"{label} candidate CLI exited {child.returncode}: {child.stderr[-1000:]}")
    wrapper, tree = candidate_tree_from_file(output_path)
    require(wrapper.get("source_sha256") == sha256(source), f"{label} candidate source hash differs")
    require(wrapper.get("node_count") == len(tree["nodes"]), f"{label} candidate node count differs")
    return wrapper, tree, {"stdout_sha256": sha256(child.stdout.encode("utf-8")), "stderr_bytes": len(child.stderr.encode("utf-8"))}


def public_document(tree: dict[str, Any], source: bytes, name: str, schema: dict[str, Any], schema_sha: str) -> tuple[dict[str, Any], dict[str, Any], dict[str, Any]]:
    manifest_sha = "a" * 64
    closure_sha = "b" * 64
    capture = {
        "manifest_sha256": manifest_sha,
        "closure_sha256": closure_sha,
        "head": "c" * 40,
        "pin": {"version": "1.21.1", "commit": PIN_COMMIT, "tree": PIN_TREE},
        "schema_sha256": schema_sha,
    }
    member = {
        "order": 0,
        "path": f"spec/frontend/fixtures/parser_source_span_elsif_chain/{name}.cr",
        "bytes": len(source),
        "sha256": sha256(source),
    }
    document = {
        "schema": "adamas-v2-candidate-syntax-graph/v4",
        "candidate": "AdamasV2",
        "capture": capture,
        "member": member,
        "source_unit": {
            "workspace_id": "adamas-v2-source-closure",
            "uri": f"source-closure://{manifest_sha}/{member['path']}",
            "resolution_root_id": f"closure:{closure_sha}",
        },
        "parse": {"status": "Complete", "issue": None},
        "projection": {"status": "Complete", "issue": None},
        "tree": tree,
    }
    return document, capture, member


def public_validate(wire: Any, document: dict[str, Any], capture: dict[str, Any], member: dict[str, Any], schema: dict[str, Any], source: bytes) -> tuple[dict[str, Any], bytes]:
    raw = wire.canonical_json(document)
    checked = wire.validate_artifact_bytes(
        raw,
        expected_sha256=sha256(raw),
        expected_member=member,
        capture=capture,
        schema=schema,
        source_bytes=source,
        cap=wire.MAX_ARTIFACT_BYTES_EACH,
    )
    return checked, raw


def expect_public_rejection(
    wire: Any,
    base_document: dict[str, Any],
    capture: dict[str, Any],
    member: dict[str, Any],
    schema: dict[str, Any],
    source: bytes,
    label: str,
    mutate: Callable[[dict[str, Any]], None],
    expected_fragment: str,
    output_dir: Path,
) -> dict[str, Any]:
    document = copy.deepcopy(base_document)
    mutate(document)
    raw = wire.canonical_json(document)
    write_once(output_dir / f"artifact-mutant-{label}.json", raw)
    try:
        wire.validate_artifact_bytes(
            raw,
            expected_sha256=sha256(raw),
            expected_member=member,
            capture=capture,
            schema=schema,
            source_bytes=source,
            cap=wire.MAX_ARTIFACT_BYTES_EACH,
        )
    except wire.CandidateWireError as error:
        message = str(error)
        require(expected_fragment in message, f"{label} reached the wrong refusal: {message}")
        return {"label": label, "result": "rejected", "sha256": sha256(raw), "error": message}
    raise CheckError(f"public artifact mutant {label} was accepted")


def _tree_parents(tree: dict[str, Any]) -> tuple[list[int], list[int]]:
    parents = [-1] * len(tree["nodes"])
    parent_slots = [-1] * len(tree["nodes"])
    for parent, node in enumerate(tree["nodes"]):
        for slot, ref in enumerate(node["children"]):
            child = ref["slot"]
            require(parents[child] == -1, "test fixture tree unexpectedly has shared child")
            parents[child] = parent
            parent_slots[child] = slot
    return parents, parent_slots


def chain_members(wire: Any, tree: dict[str, Any], source: bytes) -> list[int]:
    nodes = tree["nodes"]
    children = [[edge["slot"] for edge in node["children"]] for node in nodes]
    spans = [(node["span"]["start_byte"], node["span"]["end_byte"]) for node in nodes]
    helper_path = REPOSITORY / "tools/candidate/source_closure_candidate_tree/elsif_chain_validation.py"
    helper = load_module(helper_path, "_elsif_checker_validation")
    try:
        plan = helper.validate_elsif_chain_wire(nodes, children, spans, source)
    except ValueError as error:
        raise CheckError(f"fixture chain plan failed before the mutation suite: {error}") from error
    return sorted(plan.members, key=lambda index: plan.members[index].start_byte)


def mutation_suite(
    wire: Any,
    schema: dict[str, Any],
    schema_sha: str,
    name: str,
    source: bytes,
    tree: dict[str, Any],
    output_dir: Path,
) -> dict[str, Any]:
    document, capture, member = public_document(tree, source, name, schema, schema_sha)
    valid, valid_raw = public_validate(wire, document, capture, member, schema, source)
    require(valid["tree"] == tree, f"{name} public artifact changed the candidate tree")
    write_once(output_dir / "artifact-mutation-baseline.json", valid_raw)
    controls: list[dict[str, Any]] = [{"label": "actual-candidate-tree", "result": "accepted", "sha256": sha256(valid_raw)}]
    members = chain_members(wire, tree, source)
    require(bool(members) == (name != "lexical_lookalike"), f"{name} fixture chain membership differs from its observed source")
    if not members:
        return {"fixture": name, "binding_scope": "synthetic caller-bound envelope; strict v4 reader only", "controls": controls}

    nodes = tree["nodes"]
    first = members[0]
    later = members[1] if len(members) > 1 else first

    controls.append(expect_public_rejection(
        wire, document, capture, member, schema, source, "elsif-marker-owner-retyped",
        lambda doc: doc["tree"]["nodes"][later].__setitem__("kind", "Unless"),
        "source-authored If/elsif keyword has no unique candidate If node", output_dir,
    ))
    controls.append(expect_public_rejection(
        wire, document, capture, member, schema, source, "elsif-marker-owner-erased",
        lambda doc: doc["tree"]["nodes"][later].__setitem__("kind", "Call"),
        "source-authored If/elsif keyword has no unique candidate If node", output_dir,
    ))

    # This deliberately borrows an already-owned condition node. The generic
    # v4 one-parent guard must reject it before source-chain interpretation.
    controls.append(expect_public_rejection(
        wire, document, capture, member, schema, source, "child-two-borrows-condition-node",
        lambda doc: doc["tree"]["nodes"][first]["children"].__setitem__(2, copy.deepcopy(doc["tree"]["nodes"][first]["children"][0])),
        "tree node has more than one incoming child edge", output_dir,
    ))

    # Mutate every chain member coherently to the next real lexical `end` and
    # expand every ancestor span so generic containment cannot be the reason
    # for refusal. The source index must still retain the original matching end.
    end_matches = list(re.finditer(rb"(?<![A-Za-z0-9_?!])end(?![A-Za-z0-9_?!])", source))
    current_end = nodes[first]["end_span"]["end_byte"]
    later_ends = [match for match in end_matches if match.start() >= current_end]
    require(bool(later_ends), f"{name} has no later real source end for coherent mutation")
    later_end = later_ends[0]
    new_range = {"revision_ref": "r0", "start_byte": later_end.start(), "end_byte": later_end.end()}

    def coherent_later_end(doc: dict[str, Any]) -> None:
        changed = doc["tree"]["nodes"]
        parents, _ = _tree_parents(doc["tree"])
        ancestors: set[int] = set()
        for chain_index in members:
            cursor = chain_index
            while cursor >= 0:
                ancestors.add(cursor)
                cursor = parents[cursor]
        for index in ancestors:
            span = changed[index]["span"]
            span["end_byte"] = max(span["end_byte"], later_end.end())
        for index in members:
            changed[index]["end_span"] = copy.deepcopy(new_range)

    controls.append(expect_public_rejection(
        wire, document, capture, member, schema, source, "coherent-later-shared-end",
        coherent_later_end,
        "chain If candidate span differs from its independently matched source envelope", output_dir,
    ))

    metadata_mutants: dict[str, Callable[[dict[str, Any]], None]] = {
        "name": lambda node: node.__setitem__("name", "forged"),
        "call-form": lambda node: node.__setitem__("call_form", "Implicit"),
        "name-span": lambda node: node.__setitem__("name_span", {"revision_ref": "r0", "start_byte": 0, "end_byte": 1}),
        "path-absolute": lambda node: node.__setitem__("path_is_absolute", True),
        "struct-flag": lambda node: node.__setitem__("is_struct", True),
        "abstract-flag": lambda node: node.__setitem__("is_abstract", True),
        "visibility": lambda node: node.__setitem__("visibility", "Private"),
        "integer-literal": lambda node: node.__setitem__("integer_literal", {
            "kind": "Decimal", "raw_spelling": "1", "value": {"type": "Int64", "decimal": "1"},
        }),
        "header-span": lambda node: node.__setitem__("header_span", {"revision_ref": "r0", "start_byte": 0, "end_byte": 1}),
        "block-parameters": lambda node: node.__setitem__("block_parameters", [{
            "name": "forged", "name_span": {"revision_ref": "r0", "start_byte": 0, "end_byte": 1},
        }]),
    }
    for field, change in metadata_mutants.items():
        def mutate(doc: dict[str, Any], field_change=change) -> None:
            field_change(doc["tree"]["nodes"][first])
        controls.append(expect_public_rejection(
            wire, document, capture, member, schema, source, f"nonneutral-{field}", mutate,
            "chain If has unrelated candidate metadata", output_dir,
        ))

    controls.append(expect_public_rejection(
        wire, document, capture, member, schema, source, "end-span-is-not-source-end",
        lambda doc: doc["tree"]["nodes"][first].__setitem__("end_span", copy.deepcopy(new_range)),
        "if/elsif chain end span must match the source-authenticated final end", output_dir,
    ))
    return {
        "fixture": name,
        "binding_scope": "synthetic caller-bound envelope; strict v4 reader, not verifier-produced closure provenance",
        "chain_member_slots": members,
        "controls": controls,
    }


def assert_projection_selector_contract(normalizer: Any, helper: Any, source: bytes, pin_adapter_path: Path,
                                        candidate_path: Path, candidate_root: dict[str, Any],
                                        output_dir: Path) -> dict[str, Any]:
    errors: dict[str, str] = {}
    try:
        normalizer.compare_files(
            candidate_path,
            pin_adapter_path,
            profile="source-span",
            def_field_schema=DEF_SCHEMA,
            ast_field_schema=AST_SCHEMA,
        )
    except normalizer.ProjectionError as error:
        errors["default-selector"] = str(error)
        require("explicit if-elsif-chain-v1 selector" in str(error), f"default selector rejected at wrong seam: {error}")
    else:
        raise CheckError("If/elsif projection was enabled without its explicit selector")

    try:
        normalizer.SourceSpanProjector(
            source,
            profile="source-span",
            def_field_schema="legacy-v1",
            ast_field_schema="generic-types-v2",
            elsif_chain_schema=ELSIF_SCHEMA,
        )
    except normalizer.ProjectionError as error:
        errors["legacy-tuple"] = str(error)
        require("requires source-span / call-block-full-ast-v1 / generic-types-v2" in str(error), f"legacy tuple refused at wrong seam: {error}")
    else:
        raise CheckError("If/elsif selector accepted a legacy Def schema")

    try:
        normalizer.SourceSpanProjector(
            source,
            profile="source-span",
            def_field_schema=DEF_SCHEMA,
            ast_field_schema=AST_SCHEMA,
            elsif_chain_schema="unknown-selector",
        )
    except normalizer.ProjectionError as error:
        errors["unknown-selector"] = str(error)
        require("unknown If-chain projection schema" in str(error), f"unknown selector refused at wrong seam: {error}")
    else:
        raise CheckError("unknown If-chain selector was accepted")

    try:
        normalizer.validate_fixture_profile(
            "empty-typed-hash-full-ast-v1",
            def_field_schema=DEF_SCHEMA,
            ast_field_schema=AST_SCHEMA,
            property_schema=None,
        )
    except normalizer.ProjectionError as error:
        errors["empty-hash-missing-selector"] = str(error)
        expected = "empty typed hash requires its exact comparison profile and selector"
        require(expected in str(error), f"empty-hash profile refused at the wrong tuple boundary: {error}")
    else:
        raise CheckError("empty typed-hash profile was accepted without its required selector")

    try:
        normalizer.SourceSpanProjector(
            source,
            profile="source-span",
            def_field_schema=DEF_SCHEMA,
            ast_field_schema=AST_SCHEMA,
            elsif_chain_schema=ELSIF_SCHEMA,
            floor_division_schema="floor-division-v1",
        )
    except normalizer.ProjectionError as error:
        errors["incompatible-selector"] = str(error)
        require("refuses unrelated projection selectors" in str(error), f"incompatible selector tuple refused at wrong seam: {error}")
    else:
        raise CheckError("If/elsif selector coexisted with an unrelated floor selector")

    chain_roots = [
        node for node in flatten_candidate(candidate_root)
        if node.get("kind") == "If"
        and type(node.get("span")) is list
        and len(node["span"]) == 2
        and source[node["span"][0]:node["span"][0] + 3] == b"if "
    ]
    require(len(chain_roots) == 1, f"single-else fixture should have one literal-if root, found {len(chain_roots)}")
    try:
        helper.build_elsif_chain_projection_plan(source, chain_roots[0])
    except helper.IfChainProjectionError as error:
        errors["direct-root-without-pin-comparison-selector"] = str(error)
        require("source-authenticated chain root does not reach" in str(error), f"direct root refusal did not reach owner validation: {error}")
    else:
        raise CheckError("isolated If-root received a projection grant without an enclosing method owner")
    return errors


def candidate_only_guard_controls(
    output_root: Path,
    candidate_wire_path: Path,
    runner: Any,
    wire: Any,
    schema: dict[str, Any],
    schema_sha: str,
    helper: Any,
) -> list[dict[str, Any]]:
    """Candidate parser/wire guards only; these controls have no Pin capture."""
    cases = {
        "ordinary-nested-if-after-else": b"""class OrdinaryElseControl
  def run(first : Bool, second : Bool)
    if first
      1
    else
      if second
        2
      end
    end
  end
end
""",
        "nested-chain-in-elsif-arm": b"""class NestedChainControl
  def run(first : Bool, second : Bool, third : Bool, fourth : Bool)
    if first
      1
    elsif second
      if third
        2
      elsif fourth
        3
      end
    end
  end
end
""",
        "empty-arm-terminal-nop": b"""class EmptyArmControl
  def run(first : Bool, second : Bool)
    if first
    elsif second
    end
  end
end
""",
    }
    results: list[dict[str, Any]] = []
    for label, source in cases.items():
        case_dir = output_root / f"candidate-only-{label}"
        _, tree, child_info = run_candidate(source, label, case_dir, candidate_wire_path, runner)
        wire._validate_tree(tree, source_bytes=source, schema=schema)
        nodes = tree["nodes"]
        children = [[edge["slot"] for edge in node["children"]] for node in nodes]
        spans = [(node["span"]["start_byte"], node["span"]["end_byte"]) for node in nodes]
        plan = helper.validate_elsif_chain_wire(nodes, children, spans, source)
        if label == "ordinary-nested-if-after-else":
            ifs = [node for node in nodes if node["kind"] == "If"]
            require(len(ifs) == 2, "ordinary else control should retain two If nodes")
            require(ifs[0].get("end_span") != ifs[1].get("end_span"), "ordinary nested If borrowed the parent end")
            require(not plan.members, "ordinary nested If was incorrectly classified as an elsif chain")
            details = {"if_count": len(ifs), "end_spans_distinct": True, "chain_members": 0}
        elif label == "nested-chain-in-elsif-arm":
            require(len(plan.members) == 4, f"nested chain control expected two independent two-arm chains, saw {len(plan.members)} members")
            details = {"chain_members": len(plan.members), "scope": "candidate parse and source-authenticated wire only; no Pin capture"}
        else:
            require(len(plan.members) == 2, "empty-arm control expected a two-member chain")
            terminal_slots = [
                index for index, fact in plan.members.items()
                if fact.linked_node_index is None
            ]
            require(len(terminal_slots) == 1, "no-final-else control must have exactly one terminal chain member")
            terminal_index = terminal_slots[0]
            terminal = plan.members[terminal_index]
            require(terminal.else_location is None, "no-final-else control acquired an else marker")
            terminal_ref = nodes[terminal_index]["children"][2]["slot"]
            terminal_nop = nodes[terminal_ref]
            require(terminal_nop["kind"] == "Nop", "no-final-else chain did not retain its terminal Nop")
            details = {"chain_members": len(plan.members), "terminal_nop_slot": terminal_ref, "empty_arm": True}

            # A malformed terminal anchor is rejected by the source-specific
            # guard while retaining the otherwise valid candidate topology.
            mutated = copy.deepcopy(tree)
            mutated_nop = mutated["nodes"][terminal_ref]
            mutated_nop["span"]["start_byte"] += 1
            mutated_nop["span"]["end_byte"] += 1
            mutated_nodes = mutated["nodes"]
            mutated_children = [[edge["slot"] for edge in node["children"]] for node in mutated_nodes]
            mutated_spans = [(node["span"]["start_byte"], node["span"]["end_byte"]) for node in mutated_nodes]
            try:
                wire._validate_tree(mutated, source_bytes=source, schema=schema)
            except wire.CandidateWireError as error:
                require("terminal no-else chain member lacks its exact source-end Nop anchor" in str(error),
                        f"terminal Nop mutation refused at wrong source guard: {error}")
                details["terminal_nop_mutation"] = str(error)
            else:
                raise CheckError("mutated terminal Nop anchor was accepted")
        results.append({
            "label": label,
            "scope": "candidate-only guard control; no Pin parity claim",
            "source_sha256": sha256(source),
            "node_count": len(nodes),
            "strict_wire": "PASS",
            "details": details,
            **child_info,
        })
    return results


def run_case(
    name: str,
    output_root: Path,
    candidate_wire_path: Path,
    runner: Any,
    normalizer: Any,
    helper: Any,
    wire: Any,
    schema: dict[str, Any],
    schema_bytes: bytes,
) -> dict[str, Any]:
    case_dir = output_root / name
    source, capture = read_fixture(name)
    ast_cli_schema = (
        "call-block-params-v1"
        if name in {"single_else", "multiple_else", "single_no_final_else", "callback_chain"}
        else AST_SCHEMA
    )
    candidate_meta, tree, child = run_candidate(source, name, case_dir, candidate_wire_path, runner, ast_schema=ast_cli_schema)
    wire._validate_tree(tree, source_bytes=source, schema=schema)
    adapter = pin_adapter(source, capture)
    adapter_path = case_dir / "pin-adapter.json"
    write_json_once(adapter_path, adapter)
    candidate_path = case_dir / "candidate-wire.json"

    selectors: dict[str, Any] = {}
    if name == "lexical_lookalike":
        selectors = {"nominal_if_else_schema": "nominal-if-else-v1"}
    else:
        selectors = {"elsif_chain_schema": ELSIF_SCHEMA, **CALLBACK_SELECTORS}
    compare = normalizer.compare_files(
        candidate_path,
        adapter_path,
        profile="source-span",
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
        **selectors,
    )
    require(compare.get("candidate_refs_seen") == candidate_meta["node_count"], f"{name} projected a different number of candidate refs")
    require(compare.get("projected_node_count") == capture["node_count"], f"{name} projected a different number of Pin nodes")
    lexical_chain_fact_count: int | None = None
    if name == "lexical_lookalike":
        require("elsif" in source.decode("utf-8"), "lookalike fixture lost its quoted/comment marker text")
        lexical_chain_fact_count = len(chain_members(wire, tree, source))
        require(lexical_chain_fact_count == 0, "lexical lookalike control unexpectedly acquired source-authenticated elsif facts")
        try:
            normalizer.compare_files(
                candidate_path,
                adapter_path,
                profile="source-span",
                def_field_schema=DEF_SCHEMA,
                ast_field_schema=AST_SCHEMA,
                empty_typed_hash_schema="empty-typed-hash-v1",
            )
        except normalizer.ProjectionError as error:
            message = str(error)
            expected = "an explicit projection profile is required for empty typed-hash comparison"
            require(expected in message, f"source-span hash selector refused at the wrong seam: {message}")
            row_hash_selector_refusal = {
                "requested_profile": "source-span",
                "empty_typed_hash_schema": "empty-typed-hash-v1",
                "result": "rejected",
                "error": message,
            }
        else:
            raise CheckError("raw lexical-lookalike fixture accepted a hash selector under the source-span profile")

    document, capture_binding, member = public_document(tree, source, name, schema, sha256(schema_bytes))
    valid, raw = public_validate(wire, document, capture_binding, member, schema, source)
    require(valid["tree"] == tree, f"{name} public validation changed its tree")
    write_once(case_dir / "artifact-valid.json", raw)
    row: dict[str, Any] = {
        "name": name,
        "evidence_scope": (
            "captured Pin full-AST nominal-if/else control, zero source-authenticated elsif facts, candidate parse, and strict v4 validation"
            if name == "lexical_lookalike"
            else "captured Pin full-AST comparison plus candidate parse and strict v4 validation"
        ),
        "projection_selectors": selectors,
        "candidate_cli_ast_schema": ast_cli_schema,
        "source_bytes": len(source),
        "source_sha256": sha256(source),
        "pin_capture_sha256": sha256_file(FIXTURE_ROOT / f"{name}.json"),
        "retained_raw_pin_sha256": FIXTURES[name]["capture_sha256"],
        "pin_node_count": capture["node_count"],
        "candidate_node_count": candidate_meta["node_count"],
        "strict_tree": "PASS",
        "public_artifact": {"result": "accepted", "sha256": sha256(raw), "scope": "synthetic caller-bound envelope only"},
        "candidate_stdout_sha256": child["stdout_sha256"],
        "candidate_stderr_bytes": child["stderr_bytes"],
    }
    if lexical_chain_fact_count is not None:
        row["source_authenticated_elsif_fact_count"] = lexical_chain_fact_count
        row["empty_typed_hash_selector_refusal"] = row_hash_selector_refusal
        profile_refusals: list[dict[str, str]] = []
        for label, requested_profile in (
            ("unknown-profile", "unrecognized-profile"),
            ("recognized-but-mismatched-profile", "visibility-receiver-method-full-ast-v1"),
        ):
            try:
                normalizer.compare_files(
                    candidate_path,
                    adapter_path,
                    profile=requested_profile,
                    def_field_schema=DEF_SCHEMA,
                    ast_field_schema=AST_SCHEMA,
                    nominal_if_else_schema="nominal-if-else-v1",
                )
            except normalizer.ProjectionError as error:
                message = str(error)
                expected = "explicit projection profile does not match the raw fixture profile"
                require(expected in message, f"{label} refused at the wrong seam: {message}")
                profile_refusals.append({
                    "label": label,
                    "requested_profile": requested_profile,
                    "result": "rejected",
                    "error": message,
                })
            else:
                raise CheckError(f"raw lexical-lookalike fixture accepted {label}: {requested_profile}")
        row["raw_fixture_profile_refusals"] = profile_refusals
    if name in {"single_else", "multiple_else"}:
        row["source_authenticated_mutations"] = mutation_suite(
            wire, schema, sha256(schema_bytes), name, source, tree, case_dir,
        )
        if name == "multiple_else":
            members = sorted(
                chain_members(wire, tree, source),
                key=lambda index: tree["nodes"][index]["span"]["start_byte"],
            )
            require(len(members) == 3, f"multiple-else fixture should have three chain If nodes, found {len(members)}")
            children = [[edge["slot"] for edge in node["children"]] for node in tree["nodes"]]
            spans = [(node["span"]["start_byte"], node["span"]["end_byte"]) for node in tree["nodes"]]
            first, second, third = members
            borrowed = copy.deepcopy(children)
            borrowed[first][2] = third
            borrowed[third][2] = second
            borrowed[second][2] = children[third][2]
            validation = load_module(
                REPOSITORY / "tools/candidate/source_closure_candidate_tree/elsif_chain_validation.py",
                "_elsif_checker_direct_family_mutation",
            )
            try:
                validation.validate_elsif_chain_wire(tree["nodes"], borrowed, spans, source)
            except ValueError as error:
                message = str(error)
                expected = "source elsif marker is not represented by the direct candidate If child-two edge"
                require(expected in message, f"borrowed child-two edge reached the wrong source-family guard: {message}")
                row["source_family_borrowed_child_two_control"] = {
                    "result": "rejected",
                    "error": message,
                    "scope": "direct source-family validator; bypasses generic public tree topology checks",
                }
            else:
                raise CheckError("source-family validator accepted a borrowed/reordered elsif child-two edge")
    if name == "callback_chain":
        callback_root = candidate_meta["root"]
        calls = [node for node in flatten_candidate(callback_root) if node.get("kind") == "CallWithBlock"]
        require(len(calls) == 1, "callback capture should contain one CallWithBlock owner")
        try:
            helper.build_elsif_chain_projection_plan(source, calls[0])
        except helper.IfChainProjectionError as error:
            row["detached_callback_owner_refusal"] = str(error)
            require("source-authenticated chain root does not reach" in str(error),
                    f"detached callback subtree did not reach final owner check: {error}")
        else:
            raise CheckError("detached callback subtree received an elsif projection grant")
    return row


def flatten_candidate(root: dict[str, Any]) -> list[dict[str, Any]]:
    found: list[dict[str, Any]] = []
    pending = [root]
    seen: set[int] = set()
    while pending:
        node = pending.pop()
        require(type(node) is dict and id(node) not in seen, "candidate root is not an unshared object tree")
        seen.add(id(node))
        found.append(node)
        children = node.get("children")
        require(type(children) is list, "candidate node children are malformed")
        pending.extend(reversed(children))
    return found


def selector_controls(normalizer: Any, helper: Any, source: bytes, candidate_path: Path, adapter_path: Path,
                      candidate_root: dict[str, Any]) -> dict[str, Any]:
    return assert_projection_selector_contract(
        normalizer, helper, source, adapter_path, candidate_path, candidate_root, candidate_path.parent,
    )


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--output-root", required=True, type=Path)
    args = parser.parse_args()
    output_root = args.output_root.expanduser().absolute()
    require(not output_root.exists(), f"output root already exists: {output_root}")
    output_root.mkdir(parents=True, mode=0o700)
    before = input_snapshot()
    record: dict[str, Any] = {
        "schema": "adamas-elsif-chain-full-ast-check/v1",
        "pin_commit": PIN_COMMIT,
        "pin_tree": PIN_TREE,
        "pin_compiler_sha256": PIN_COMPILER_SHA256,
        "selectors": {
            "shared": {
                "profile": "source-span",
                "def_field_schema": DEF_SCHEMA,
                "ast_field_schema": AST_SCHEMA,
            },
            "chain_fixtures": {
                "candidate_cli_ast_schema": "call-block-params-v1",
                "elsif_chain_schema": ELSIF_SCHEMA,
                **CALLBACK_SELECTORS,
            },
            "lexical_lookalike_control": {"nominal_if_else_schema": "nominal-if-else-v1", "source_authenticated_elsif_facts": 0},
        },
        "input_before": before,
        "fixtures": [],
        "candidate_only_controls": [],
    }
    try:
        normalizer = load_module(REPOSITORY / "tools/candidate/source_span_pin_normalizer.py", "_elsif_checker_normalizer")
        runner = load_module(REPOSITORY / "tools/candidate/compare_native_slice.py", "_elsif_checker_runner")
        wire = load_module(REPOSITORY / "tools/candidate/source_closure_candidate_tree/wire.py", "_elsif_checker_wire")
        helper = load_module(REPOSITORY / "tools/candidate/source_span_elsif_projection.py", "_elsif_checker_projection")
        schema_path = REPOSITORY / "tools/candidate/source_closure_candidate_schema_v4.json"
        schema_bytes = schema_path.read_bytes()
        schema = json.loads(schema_bytes.decode("utf-8"))
        candidate_wire_path = REPOSITORY / "tools/candidate/source_span_candidate_wire.cr"

        for name in FIXTURES:
            record["fixtures"].append(run_case(
                name, output_root, candidate_wire_path, runner, normalizer, helper,
                wire, schema, schema_bytes,
            ))

        single_source, _ = read_fixture("single_else")
        single_case_dir = output_root / "single_else"
        single_candidate_path = single_case_dir / "candidate-wire.json"
        single_wire = json.loads(single_candidate_path.read_text(encoding="utf-8"))
        single_root = single_wire["cases"][0]["tree"]["root"]
        adapter_path = single_case_dir / "pin-adapter.json"
        record["selector_refusals"] = selector_controls(
            normalizer, helper, single_source, single_candidate_path, adapter_path, single_root,
        )
        record["candidate_only_controls"] = candidate_only_guard_controls(
            output_root, candidate_wire_path, runner, wire, schema, sha256(schema_bytes),
            load_module(REPOSITORY / "tools/candidate/source_closure_candidate_tree/elsif_chain_validation.py", "_elsif_checker_validation_for_controls"),
        )
        record["counts"] = {
            "pin_compared_fixtures": len(record["fixtures"]),
            "complete_candidate_parses": len(record["fixtures"]) + len(record["candidate_only_controls"]),
            "strict_v4_valid_trees": len(record["fixtures"]) + len(record["candidate_only_controls"]),
            "source_authentic_public_artifact_mutations": sum(
                len(row.get("source_authenticated_mutations", {}).get("controls", []))
                for row in record["fixtures"]
            ),
        }
    except Exception as error:
        record["failure"] = f"{type(error).__name__}: {error}"
        record["input_after"] = input_snapshot()
        record["inputs_stable"] = record["input_before"] == record["input_after"]
        write_json_once(output_root / "result.json", record)
        raise

    after = input_snapshot()
    record["input_after"] = after
    record["inputs_stable"] = before == after
    require(record["inputs_stable"], "source, fixtures, tools, schema, or compiler changed during the check")
    record["verdict"] = "PASS"
    write_json_once(output_root / "result.json", record)
    print(json.dumps({"verdict": "PASS", "pin_compared_fixtures": len(record["fixtures"]), "result": str(output_root / "result.json")}, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
