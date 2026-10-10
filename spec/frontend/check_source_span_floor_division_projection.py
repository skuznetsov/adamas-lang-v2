#!/usr/bin/env python3
"""Check the opt-in Pin projection and strict wire shape for binary ``//``."""

from __future__ import annotations

import argparse
import copy
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import sys
from typing import Any


REPOSITORY = Path(__file__).resolve().parents[2]
FIXTURE_ROOT = REPOSITORY / "spec/frontend/fixtures/parser_source_span_floor_division"
PIN_ROOT = REPOSITORY / ".cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source"
CRYSTAL = PIN_ROOT.parent / "source/.build/crystal"
PIN_COMMIT = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
PIN_TREE = "730a7bb495489de56f9d9681e2f6fbcf86d64794"
PIN_COMPILER_SHA256 = "a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6"
FIXTURES = {
    "01_star_then_floor": "9d10e913af756f3cf0b3cae405ba627eef4c5f0fa68810bce21eafa6a93217d7",
    "02_sum_then_floor": "70296fa49abc0c00bae233a5d73710c20881575deac448eb817ee9bbaa9d6542",
    "03_mixed_left_associative": "339ed94c90ab24c2224e6addb0ec4e341243decf71768724d40c98b4fe23f4ff",
    "04_grouped_difference_then_floor": "56290fcd0e888be1d15298835a7e6bb3259c8bdc3c95f455b96d5ffc9a30bc44",
}
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"
FLOOR_SCHEMA = "floor-division-v1"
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


def tracked_inputs() -> list[Path]:
    source_files = [REPOSITORY / "src/adamas_v2.cr"]
    source_files.extend(sorted((REPOSITORY / "src/adamas_v2").rglob("*.cr")))
    fixture_files = [FIXTURE_ROOT / f"{name}.{suffix}" for name in FIXTURES for suffix in ("cr", "json")]
    tool_files = [
        REPOSITORY / "tools/candidate/source_span_candidate_wire.cr",
        REPOSITORY / "tools/candidate/source_span_pin_normalizer.py",
        REPOSITORY / "tools/candidate/source_span_floor_division_projection.py",
        REPOSITORY / "tools/candidate/compare_native_slice.py",
        REPOSITORY / "tools/candidate/source_closure_candidate_tree/wire.py",
        REPOSITORY / "tools/candidate/source_closure_candidate_tree/floor_division_validation.py",
        REPOSITORY / "tools/candidate/source_closure_candidate_schema_v4.json",
        Path(__file__).resolve(),
        CRYSTAL,
    ]
    tool_files.extend(sorted((REPOSITORY / "tools/candidate").glob("source_span_*.py")))
    return sorted(set(source_files + fixture_files + tool_files), key=lambda path: str(path))


def input_snapshot() -> dict[str, dict[str, Any]]:
    snapshot: dict[str, dict[str, Any]] = {}
    for path in tracked_inputs():
        require(path.is_file() and not path.is_symlink(), f"input is not a regular non-symlink file: {path}")
        content = path.read_bytes()
        key = str(path.relative_to(REPOSITORY)) if path.is_relative_to(REPOSITORY) else str(path)
        snapshot[key] = {
            "bytes": len(content),
            "sha256": sha256(content),
        }
    crystal_key = str(CRYSTAL.relative_to(REPOSITORY)) if CRYSTAL.is_relative_to(REPOSITORY) else str(CRYSTAL)
    require(snapshot[crystal_key]["sha256"] == PIN_COMPILER_SHA256, "pinned Crystal compiler digest changed")
    return snapshot


def crystal_env(run_root: Path) -> dict[str, str]:
    require(CRYSTAL.is_file() and os.access(CRYSTAL, os.X_OK), "pinned Crystal executable is unavailable")
    pinned_lib = PIN_ROOT / "lib"
    pinned_src = PIN_ROOT / "src"
    require(pinned_lib.is_dir() and pinned_src.is_dir(), "pinned Crystal source libraries are unavailable")
    cache = run_root / "crystal-cache"
    temp = run_root / "tmp"
    xdg = run_root / "xdg-cache"
    for directory in (cache, temp, xdg):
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
        "CRYSTAL_CACHE_DIR": str(cache),
        "TMPDIR": str(temp),
        "XDG_CACHE_HOME": str(xdg),
    }


def read_pin_fixture(name: str) -> tuple[bytes, dict[str, Any]]:
    fixture_path = FIXTURE_ROOT / f"{name}.json"
    raw = fixture_path.read_bytes()
    require(sha256(raw) == FIXTURES[name], f"{name} captured Pin JSON hash changed")
    capture = json.loads(raw)
    require(capture.get("schema") == 1, f"{name} has unsupported capture schema")
    require(capture.get("profile") == "source-span-full-file-pin-ast-v1", f"{name} is not a full-file Pin capture")
    require(capture.get("root_kind") == "Crystal::ClassDef", f"{name} has an unexpected Pin root")
    source = (FIXTURE_ROOT / f"{name}.cr").read_bytes()
    require(capture.get("source_bytes") == len(source), f"{name} source byte count changed")
    require(capture.get("source_sha256") == sha256(source), f"{name} captured source digest differs")
    pin = capture.get("pin")
    require(
        isinstance(pin, dict)
        and pin.get("commit") == PIN_COMMIT
        and pin.get("tree") == PIN_TREE
        and pin.get("parse_mode") == "Normal"
        and pin.get("eof_checked") is True,
        f"{name} Pin lineage is incomplete",
    )
    return source, capture


def candidate_input(source: bytes) -> dict[str, Any]:
    return {"source": source.decode("utf-8"), "source_sha256": sha256(source)}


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
        require(type(ref) is int and ref not in nodes_by_ref, "candidate node refs are duplicate or malformed")
        nodes_by_ref[ref] = node
        children = node.get("children")
        require(isinstance(children, list), "candidate node children are malformed")
        pending.extend(reversed(children))
    require(set(nodes_by_ref) == set(range(len(nodes_by_ref))), "candidate node refs are not dense")

    rows: list[dict[str, Any]] = []
    spans: list[list[int]] = []
    for ref in range(len(nodes_by_ref)):
        raw = nodes_by_ref[ref]
        span = raw.get("span")
        require(isinstance(span, list) and len(span) == 2, f"candidate node {ref} has no exact span")
        spans.append(span)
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
            "block_parameters": raw.get("block_parameters", []),
        })
    return {
        "revision_ref": "r0",
        "arena_ref": "a0",
        "root": {"arena_ref": "a0", "slot": candidate_root["ref"]},
        "allocated_node_count": len(rows),
        "nodes": rows,
    }


def rejected_tree(
    wire: Any,
    tree: dict[str, Any],
    source: bytes,
    schema: dict[str, Any],
    label: str,
    mutate,
    expected_fragment: str,
) -> dict[str, str]:
    mutant = copy.deepcopy(tree)
    floor_slots = [index for index, node in enumerate(mutant["nodes"]) if node["name"] == "//"]
    require(len(floor_slots) == 1, f"{label}: expected one source Call(//)")
    mutate(mutant["nodes"][floor_slots[0]])
    try:
        wire._validate_tree(mutant, source_bytes=source, schema=schema)
    except wire.CandidateWireError as error:
        message = str(error)
        require(expected_fragment in message, f"{label}: wrong refusal: {message}")
        return {"label": label, "result": "rejected", "error": message}
    raise CheckError(f"{label}: mutated strict wire tree was accepted")


def public_artifact_controls(
    wire: Any,
    tree: dict[str, Any],
    source: bytes,
    schema: dict[str, Any],
    schema_bytes: bytes,
    case_dir: Path,
) -> dict[str, Any]:
    """Exercise floor transport through the public authenticated artifact API."""
    manifest_sha = "a" * 64
    closure_sha = "b" * 64
    pin = {"version": "1.21.1", "commit": "d" * 40, "tree": "e" * 40}
    capture = {
        "manifest_sha256": manifest_sha,
        "closure_sha256": closure_sha,
        "head": "c" * 40,
        "pin": pin,
        "schema_sha256": sha256(schema_bytes),
    }
    member = {
        "order": 0,
        "path": "spec/frontend/fixtures/parser_source_span_floor_division/01_star_then_floor.cr",
        "bytes": len(source),
        "sha256": sha256(source),
    }
    document = {
        "schema": wire.WIRE_SCHEMA,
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

    def validate(value: dict[str, Any], label: str) -> tuple[dict[str, Any], bytes]:
        raw = wire.canonical_json(value)
        write_once(case_dir / f"public-artifact-{label}.json", raw)
        validated = wire.validate_artifact_bytes(
            raw,
            expected_sha256=sha256(raw),
            expected_member=member,
            capture=capture,
            schema=schema,
            source_bytes=source,
            cap=wire.MAX_ARTIFACT_BYTES_EACH,
        )
        return validated, raw

    valid, valid_raw = validate(document, "valid")
    require(valid["tree"] == tree, "public artifact validation changed the candidate tree")
    controls: list[dict[str, Any]] = [
        {"label": "valid-actual-candidate-tree", "result": "accepted", "sha256": sha256(valid_raw), "bytes": len(valid_raw)}
    ]
    star_nodes = [node for node in tree["nodes"] if node["name"] == "*"]
    require(len(star_nodes) == 1, "public controls: expected one generic star Call in the candidate tree")
    star_name_span = copy.deepcopy(star_nodes[0]["name_span"])
    require(
        source[star_name_span["start_byte"]:star_name_span["end_byte"]] == b"*",
        "public controls: shifted name span is not the source-authentic star token",
    )

    for label, mutate, expected in (
        (
            "wrong-name-keeps-authentic-name-span",
            lambda node: node.__setitem__("name", "+"),
            "names `//` without the exact Call/Operator shape",
        ),
        (
            "missing-name-span",
            lambda node: node.__setitem__("name_span", None),
            ".name_span is missing its exact source range",
        ),
        (
            "name-plus-missing-name-span",
            lambda node: (node.__setitem__("name", "+"), node.__setitem__("name_span", None)),
            "names `//` without the exact Call/Operator shape",
        ),
        (
            "name-plus-shifted-name-span",
            lambda node: (node.__setitem__("name", "+"), node.__setitem__("name_span", copy.deepcopy(star_name_span))),
            "names `//` without the exact Call/Operator shape",
        ),
        (
            "name-plus-missing-span-reversed-children",
            lambda node: (
                node.__setitem__("name", "+"),
                node.__setitem__("name_span", None),
                node.__setitem__("children", list(reversed(node["children"]))),
            ),
            "names `//` without the exact Call/Operator shape",
        ),
        (
            "and-kind-name-form-span-erased",
            lambda node: (
                node.__setitem__("kind", "And"),
                node.__setitem__("name", None),
                node.__setitem__("call_form", None),
                node.__setitem__("name_span", None),
            ),
            "names `//` without the exact Call/Operator shape",
        ),
        (
            "wrong-form-name-span-erased",
            lambda node: (
                node.__setitem__("name", None),
                node.__setitem__("call_form", "Implicit"),
                node.__setitem__("name_span", None),
            ),
            "names `//` without the exact Call/Operator shape",
        ),
    ):
        changed = copy.deepcopy(document)
        floor_nodes = [node for node in changed["tree"]["nodes"] if node["name"] == "//"]
        require(len(floor_nodes) == 1, f"public {label}: expected one floor Call")
        mutate(floor_nodes[0])
        raw = wire.canonical_json(changed)
        write_once(case_dir / f"public-artifact-{label}.json", raw)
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
            require("floor-division transport is invalid" in message, f"public {label} missed floor guard: {message}")
            require(expected in message, f"public {label} had the wrong refusal: {message}")
            controls.append({"label": label, "result": "rejected", "sha256": sha256(raw), "error": message})
        else:
            raise CheckError(f"public {label}: resealed artifact passed validate_artifact_bytes")
    return {
        "binding_scope": "fixture-local caller-bound envelope; validates the public v4 artifact reader and floor guard, not verifier-produced closure provenance",
        "controls": controls,
        "capture": capture,
        "member": member,
    }


def selected_projection_controls(helper: Any, normalizer: Any) -> dict[str, Any]:
    """Attack the selected projection's exact source-token boundary directly."""
    def raw_call(source: bytes, left: list[int], operator: list[int], right: list[int], call: list[int] | None = None):
        return {
            "kind": "Call",
            "span": call or [left[0], right[1]],
            "name": "//",
            "value": None,
            "call_form": "Operator",
            "name_span": operator,
            "path_is_absolute": False,
            "is_struct": False,
            "is_abstract": False,
            "visibility": None,
            "end_span": None,
            "integer_literal": None,
            "header_span": None,
            "children": [{"kind": "Var", "span": left}, {"kind": "Var", "span": right}],
            "block_parameters": [],
        }

    def rejects(label: str, source: bytes, node: dict[str, Any], fragment: str | None = None) -> dict[str, str]:
        try:
            helper.project_name_span(source, node)
        except helper.FloorDivisionProjectionError as error:
            message = str(error)
            if fragment is not None:
                require(fragment in message, f"projection {label} refused at the wrong seam: {message}")
            return {"label": label, "result": "rejected", "error": message}
        raise CheckError(f"selected projection accepted {label}")

    base_source = b"a // b"
    base = raw_call(base_source, [0, 1], [2, 4], [5, 6])
    require(helper.project_name_span(base_source, base) == (2, 4), "selected projection baseline failed")
    controls = [
        rejects("one-byte-name-span", base_source, {**copy.deepcopy(base), "name_span": [2, 3]}, "exactly the source token //"),
        rejects("three-byte-name-span", base_source, {**copy.deepcopy(base), "name_span": [2, 5]}, "exactly the source token //"),
        rejects(
            "reversed-child-order",
            base_source,
            {**copy.deepcopy(base), "children": list(reversed(copy.deepcopy(base["children"])))},
            "ordered source envelope",
        ),
    ]
    metadata_mutants = {
        "value": "forged",
        "path_is_absolute": True,
        "is_struct": True,
        "is_abstract": True,
        "visibility": "Public",
        "end_span": [0, 1],
        "integer_literal": {"kind": "DecimalInt64", "raw_spelling": "1", "value": {"type": "Int64", "decimal": "1"}},
        "header_span": [0, 1],
        "block_parameters": [{}],
    }
    for field, value in metadata_mutants.items():
        changed = copy.deepcopy(base)
        changed[field] = value
        controls.append(rejects(f"nonneutral-{field}-metadata", base_source, changed, "neutral Call/Operator"))

    gap_cases = (
        ("comment-left-gap", b"a #\n// b", [0, 1], [4, 6], [7, 8], "left operand gap"),
        ("newline-left-gap", b"a\n// b", [0, 1], [2, 4], [5, 6], "left operand gap"),
        ("comment-right-gap", b"a // #\nb", [0, 1], [2, 4], [7, 8], "right operand gap"),
        ("newline-right-gap", b"a //\nb", [0, 1], [2, 4], [5, 6], "right operand gap"),
    )
    for label, source, left, operator, right, fragment in gap_cases:
        controls.append(rejects(label, source, raw_call(source, left, operator, right), fragment))

    for label, source in (
        ("slash-slash-slash-continuation", b"a ///"),
        ("slash-slash-equals-continuation", b"a //="),
    ):
        # Keep the malformed suffix inside a forged right child so the token
        # continuation guard, rather than a whitespace-gap check, is exercised.
        operator_start = 2
        operator_end = 4
        malformed = raw_call(source, [0, 1], [operator_start, operator_end], [operator_end, operator_end + 1])
        controls.append(rejects(label, source, malformed, "token cannot continue"))

    try:
        normalizer.SourceSpanProjector(
            base_source,
            def_field_schema="legacy-v1",
            ast_field_schema=AST_SCHEMA,
            floor_division_schema=FLOOR_SCHEMA,
        )
    except normalizer.ProjectionError as error:
        schema_message = str(error)
        require("requires source-span with call-block-full-ast-v1 Def and generic-types-v2 AST schemas" in schema_message,
                f"incompatible selector tuple refused at wrong seam: {schema_message}")
    else:
        raise CheckError("floor-division selector accepted an incompatible schema tuple")

    return {
        "baseline": {"result": "accepted", "operator_range": [2, 4]},
        "mutations": controls,
        "incompatible_schema_tuple": {"result": "rejected", "error": schema_message},
    }


def run_case(
    name: str,
    output_root: Path,
    candidate_wire_path: Path,
    runner: Any,
    normalizer: Any,
    wire: Any,
    schema: dict[str, Any],
    schema_bytes: bytes,
) -> dict[str, Any]:
    case_dir = output_root / name
    case_dir.mkdir(mode=0o700)
    source, capture = read_pin_fixture(name)
    adapter = pin_adapter(source, capture)
    source_input = candidate_input(source)
    source_input_path = case_dir / "candidate-input.json"
    adapter_path = case_dir / "pin-adapter.json"
    candidate_path = case_dir / "candidate-wire.json"
    write_json_once(source_input_path, source_input)
    write_json_once(adapter_path, adapter)

    env = crystal_env(case_dir)
    command = [str(CRYSTAL), str(candidate_wire_path), str(source_input_path), str(candidate_path), AST_SCHEMA]
    child = runner.run_bounded(command, cwd=REPOSITORY, env=env, timeout=MAX_CHILD_SECONDS, label=f"{name} candidate wire")
    write_once(case_dir / "candidate.stdout", child.stdout.encode("utf-8"))
    write_once(case_dir / "candidate.stderr", child.stderr.encode("utf-8"))
    require(child.returncode == 0, f"{name} candidate wire exited {child.returncode}: {child.stderr[-1000:]}")

    candidate = json.loads(candidate_path.read_text(encoding="utf-8"))
    require(candidate.get("schema") == 1 and candidate.get("candidate") == "AdamasV2", f"{name} candidate header changed")
    rows = candidate.get("cases")
    require(isinstance(rows, list) and len(rows) == 1, f"{name} candidate row is malformed")
    row = rows[0]
    require(row.get("status") == "Complete", f"{name} candidate did not produce Complete")
    tree_wrapper = row.get("tree")
    require(isinstance(tree_wrapper, dict) and tree_wrapper.get("source_sha256") == sha256(source), f"{name} candidate source identity differs")
    candidate_tree_root = tree_wrapper.get("root")
    require(isinstance(candidate_tree_root, dict), f"{name} candidate omitted its tree root")

    tree = wire_tree(candidate_tree_root)
    wire._validate_tree(tree, source_bytes=source, schema=schema)
    public_controls = (
        public_artifact_controls(wire, tree, source, schema, schema_bytes, case_dir)
        if name == "01_star_then_floor"
        else None
    )
    mutations = [
        rejected_tree(
            wire, tree, source, schema, "resealed_wrong_name_keeps_source_name_span",
            lambda node: node.__setitem__("name", "+"),
            "names `//` without the exact Call/Operator shape",
        ),
        rejected_tree(
            wire, tree, source, schema, "missing_name_span",
            lambda node: node.__setitem__("name_span", None),
            ".name_span is missing its exact source range",
        ),
        rejected_tree(
            wire, tree, source, schema, "wrong_call_form",
            lambda node: node.__setitem__("call_form", "Implicit"),
            "names `//` without the exact Call/Operator shape",
        ),
        rejected_tree(
            wire, tree, source, schema, "nonneutral_value_metadata",
            lambda node: node.__setitem__("value", "forged"),
            "carries unrelated metadata",
        ),
        rejected_tree(
            wire, tree, source, schema, "short_name_span",
            lambda node: node["name_span"].__setitem__("end_byte", node["name_span"]["start_byte"] + 1),
            "name_span is not the exact two-byte `//` token",
        ),
    ]
    require(len(mutations) == 5, f"{name} strict wire mutation count changed")

    compare = normalizer.compare_files(
        candidate_path,
        adapter_path,
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
        floor_division_schema=FLOOR_SCHEMA,
    )
    require(compare.get("projected_node_count") == capture.get("node_count"), f"{name} Pin node count differs")
    require(compare.get("candidate_refs_seen") == tree_wrapper.get("node_count"), f"{name} candidate ref count differs")
    return {
        "name": name,
        "source_bytes": len(source),
        "source_sha256": sha256(source),
        "pin_capture_sha256": sha256_file(FIXTURE_ROOT / f"{name}.json"),
        "pin_node_count": capture["node_count"],
        "candidate_node_count": tree_wrapper["node_count"],
        "projection": "PASS",
        "strict_tree": "PASS",
        "public_artifact": public_controls,
        "mutations": mutations,
        "candidate_stdout_sha256": sha256(child.stdout.encode("utf-8")),
        "candidate_stderr_bytes": len(child.stderr.encode("utf-8")),
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--output-root", required=True, type=Path)
    args = parser.parse_args()
    output_root = args.output_root.expanduser().absolute()
    require(not output_root.exists(), f"output root already exists: {output_root}")
    output_root.mkdir(parents=True, mode=0o700)

    before = input_snapshot()
    record: dict[str, Any] = {
        "schema": "adamas-floor-division-projection-check/v1",
        "pin_commit": PIN_COMMIT,
        "pin_tree": PIN_TREE,
        "pin_compiler_sha256": PIN_COMPILER_SHA256,
        "selectors": {"def_field_schema": DEF_SCHEMA, "ast_field_schema": AST_SCHEMA, "floor_division_schema": FLOOR_SCHEMA},
        "input_before": before,
        "cases": [],
    }
    try:
        normalizer = load_module(REPOSITORY / "tools/candidate/source_span_pin_normalizer.py", "_floor_projection_normalizer")
        runner = load_module(REPOSITORY / "tools/candidate/compare_native_slice.py", "_floor_projection_runner")
        wire = load_module(REPOSITORY / "tools/candidate/source_closure_candidate_tree/wire.py", "_floor_projection_wire")
        schema_path = REPOSITORY / "tools/candidate/source_closure_candidate_schema_v4.json"
        schema_bytes = schema_path.read_bytes()
        schema = json.loads(schema_bytes.decode("utf-8"))
        candidate_wire_path = REPOSITORY / "tools/candidate/source_span_candidate_wire.cr"
        for name in FIXTURES:
            record["cases"].append(
                run_case(name, output_root, candidate_wire_path, runner, normalizer, wire, schema, schema_bytes)
            )

        floor_helper = load_module(
            REPOSITORY / "tools/candidate/source_span_floor_division_projection.py",
            "_floor_projection_helper",
        )
        record["selected_projection_controls"] = selected_projection_controls(floor_helper, normalizer)

        source, capture = read_pin_fixture("01_star_then_floor")
        candidate_path = output_root / "01_star_then_floor/candidate-wire.json"
        adapter_path = output_root / "01_star_then_floor/pin-adapter.json"
        try:
            normalizer.compare_files(
                candidate_path,
                adapter_path,
                def_field_schema=DEF_SCHEMA,
                ast_field_schema=AST_SCHEMA,
            )
        except normalizer.ProjectionError as error:
            require("explicit floor-division-v1 selector" in str(error), f"default selector refusal changed: {error}")
            record["default_selector_refusal"] = str(error)
        else:
            raise CheckError("floor-division Pin projection was accepted without its explicit selector")

        try:
            normalizer.SourceSpanProjector(
                source,
                def_field_schema=DEF_SCHEMA,
                ast_field_schema=AST_SCHEMA,
                floor_division_schema="unrecognized",
            )
        except normalizer.ProjectionError as error:
            require("unknown floor-division projection schema" in str(error), f"unknown selector refusal changed: {error}")
            record["unknown_selector_refusal"] = str(error)
        else:
            raise CheckError("unknown floor-division selector was accepted")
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
    print(json.dumps({"verdict": "PASS", "cases": len(record["cases"]), "result": str(output_root / "result.json")}, sort_keys=True))
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except CheckError as error:
        print(f"floor-division projection check failed: {error}", file=sys.stderr)
        raise SystemExit(1)
