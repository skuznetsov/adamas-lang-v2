#!/usr/bin/env python3
"""Compare and adversarially validate the bounded receiver-brace lane.

The three Pin JSON files are retained source-span full-AST observations. The
v4 envelopes made here are fixture-local caller-bound controls; they do not
claim verified-closure provenance. This checker does not invoke Crystal or
Pin and does not make a parser, runtime, or compatibility claim beyond the
three measured fixtures.
"""
from __future__ import annotations

import argparse
import copy
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import sys
from typing import Any, Callable


REPOSITORY = Path(__file__).resolve().parents[2]
FIXTURE_ROOT = REPOSITORY / "spec/frontend/fixtures/parser_source_span_full_file"
PIN_COMMIT = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
PIN_TREE = "730a7bb495489de56f9d9681e2f6fbcf86d64794"
PIN_VERSION = "1.21.1"
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"
BLOCK_PARAMETER_SCHEMA = "call-block-params-v1"
BLOCK_AST_SCHEMA = "source-span-full-ast-block-v1"
FIXTURES = {
    "receiver_brace_postfix_if": {
        "source": "3a48960a7a62919730b56d3a37684dbd4891ff9133bb926e3332800e70b649e8",
        "pin": "a4f7b0c107e7e1cbe79a54a14eb4ff148b345c456f8207f36bd9192bf6df6745",
        "control_kind": "If",
    },
    "receiver_brace_postfix_unless": {
        "source": "4a9848d1e537d29337a5591e862150c705cb6cfdb0803d2f3c9ae0dda13cc100",
        "pin": "a6c442f480ce21f9f95b0f134478091bbd065f96f352b4f7c4093b5000a4ac62",
        "control_kind": "Unless",
    },
    "receiver_brace_decimal_i64_inspect": {
        "source": "5257d0378d656917a564e554cc17761d2919fe924f38de59b5dc029fefcee315",
        "pin": "ac416a53777c6c76d914d857f01b7106f676a3365fcce76d320d4d7cf054f3ef",
        "control_kind": "Unless",
    },
}


class CheckError(RuntimeError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckError(message)


def sha256(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def write_once(path: Path, raw: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(fd, "wb") as stream:
            stream.write(raw)
            stream.flush()
            os.fsync(stream.fileno())
    except BaseException:
        try:
            path.unlink()
        except OSError:
            pass
        raise


def write_json_once(path: Path, value: Any) -> None:
    write_once(path, (json.dumps(value, ensure_ascii=False, sort_keys=True, indent=2) + "\n").encode("utf-8"))


def load_module(path: Path, name: str) -> Any:
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise CheckError(f"cannot load fixed module: {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(name, None)
        raise
    return module


def sha256_file(path: Path) -> str:
    return sha256(path.read_bytes())


def required_inputs(candidate_root: Path) -> list[Path]:
    files = [
        REPOSITORY / "src/adamas_v2.cr",
        REPOSITORY / "tools/candidate/source_span_candidate_wire.cr",
        REPOSITORY / "docs/RECEIVER_BRACE_POSTFIX_CONTROL_SDD.md",
        REPOSITORY / "docs/RECEIVER_BRACE_POSTFIX_CONTROL_IMPLEMENTATION_PLAN.md",
        Path(__file__).resolve(),
    ]
    files.extend(sorted((REPOSITORY / "tools/candidate").rglob("*.py")))
    files.append(REPOSITORY / "tools/candidate/source_closure_candidate_schema_v4.json")
    files.extend(sorted((REPOSITORY / "src/adamas_v2").rglob("*.cr")))
    for name in FIXTURES:
        files.extend((FIXTURE_ROOT / f"{name}.cr", FIXTURE_ROOT / f"{name}.json"))
        files.append(candidate_root / name / "candidate-wire.json")
    return sorted(set(files), key=str)


def snapshot(paths: list[Path]) -> dict[str, dict[str, Any]]:
    result: dict[str, dict[str, Any]] = {}
    for path in paths:
        require(path.is_file() and not path.is_symlink(), f"input is not a regular file: {path}")
        raw = path.read_bytes()
        try:
            key = str(path.relative_to(REPOSITORY))
        except ValueError:
            key = str(path)
        result[key] = {"bytes": len(raw), "sha256": sha256(raw)}
    return result


def read_fixture(name: str) -> tuple[bytes, dict[str, Any], bytes]:
    source_path = FIXTURE_ROOT / f"{name}.cr"
    pin_path = FIXTURE_ROOT / f"{name}.json"
    source_raw = source_path.read_bytes()
    pin_raw = pin_path.read_bytes()
    expected = FIXTURES[name]
    require(sha256(source_raw) == expected["source"], f"{name}: source fixture bytes changed")
    require(sha256(pin_raw) == expected["pin"], f"{name}: captured Pin bytes changed")
    capture = json.loads(pin_raw.decode("utf-8"))
    require(
        capture.get("schema") == 1
        and capture.get("profile") == "source-span-full-file-pin-ast-v1"
        and capture.get("root_kind") == "Crystal::ClassDef"
        and capture.get("source_sha256") == sha256(source_raw)
        and capture.get("source_bytes") == len(source_raw)
        and capture.get("pin", {}).get("version") == PIN_VERSION
        and capture.get("pin", {}).get("commit") == PIN_COMMIT
        and capture.get("pin", {}).get("tree") == PIN_TREE
        and capture.get("pin", {}).get("parse_mode") == "Normal"
        and capture.get("pin", {}).get("eof_checked") is True,
        f"{name}: captured Pin/source identity is incomplete",
    )
    return source_raw, capture, pin_raw


def pin_adapter(source: bytes, capture: dict[str, Any]) -> dict[str, Any]:
    pin = capture["pin"]
    return {
        "schema": 1,
        "profile": "source-span",
        "source": source.decode("utf-8", "strict"),
        "source_sha256": sha256(source),
        "pin": {
            "commit": pin["commit"],
            "parse_mode": pin["parse_mode"],
            "ast": capture["ast"],
            "node_count": capture["node_count"],
        },
    }


def wire_range(value: Any) -> dict[str, Any] | None:
    if value is None:
        return None
    require(isinstance(value, list) and len(value) == 2, "candidate range is malformed")
    return {"revision_ref": "r0", "start_byte": value[0], "end_byte": value[1]}


def wire_literal(value: Any) -> dict[str, Any] | None:
    if value is None:
        return None
    kind = value.get("kind")
    numeric_type = "UInt64" if kind == "DecimalUInt64" else "Int64"
    return {
        "kind": kind,
        "raw_spelling": value.get("raw_spelling"),
        "value": {"type": numeric_type, "decimal": str(value.get("value"))},
    }


def wire_tree(root: dict[str, Any]) -> dict[str, Any]:
    by_ref: dict[int, dict[str, Any]] = {}
    stack = [root]
    while stack:
        raw = stack.pop()
        ref = raw.get("ref")
        require(type(ref) is int and ref not in by_ref, "candidate tree refs are duplicated or malformed")
        by_ref[ref] = raw
        children = raw.get("children")
        require(isinstance(children, list), "candidate children are malformed")
        stack.extend(reversed(children))
    require(set(by_ref) == set(range(len(by_ref))), "candidate tree refs are not dense")

    rows: list[dict[str, Any]] = []
    for ref in range(len(by_ref)):
        raw = by_ref[ref]
        rows.append({
            "ref": {"arena_ref": "a0", "slot": ref},
            "kind": raw.get("kind"),
            "span": wire_range(raw.get("span")),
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
            "children": [
                {"arena_ref": "a0", "slot": child["ref"]}
                for child in raw["children"]
            ],
            "block_parameters": [
                {"name": parameter["name"], "name_span": wire_range(parameter["name_span"])}
                for parameter in raw.get("block_parameters", [])
            ],
        })
    return {
        "revision_ref": "r0",
        "arena_ref": "a0",
        "root": {"arena_ref": "a0", "slot": root["ref"]},
        "allocated_node_count": len(rows),
        "nodes": rows,
    }


def find_node(tree: dict[str, Any], *, kind: str, name: str | None = None) -> dict[str, Any]:
    found = [
        row for row in tree["nodes"]
        if row["kind"] == kind and (name is None or row["name"] == name)
    ]
    require(len(found) == 1, f"expected one {kind} {name!r}, found {len(found)}")
    return found[0]


def find_nodes(tree: dict[str, Any], *, kind: str, name: str | None = None) -> list[dict[str, Any]]:
    return [
        row for row in tree["nodes"]
        if row["kind"] == kind and (name is None or row["name"] == name)
    ]


def child_rows(tree: dict[str, Any], node: dict[str, Any]) -> list[dict[str, Any]]:
    rows = tree["nodes"]
    children = node.get("children")
    require(isinstance(children, list), "node children are malformed")
    result = []
    for child in children:
        require(
            isinstance(child, dict) and child.get("arena_ref") == tree["arena_ref"]
            and type(child.get("slot")) is int and 0 <= child["slot"] < len(rows),
            "node child reference is malformed",
        )
        result.append(rows[child["slot"]])
    return result


def subtree_rows(tree: dict[str, Any], root: dict[str, Any]) -> list[dict[str, Any]]:
    rows = tree["nodes"]
    result: list[dict[str, Any]] = []
    seen: set[int] = set()
    stack = [root["ref"]["slot"]]
    while stack:
        slot = stack.pop()
        require(type(slot) is int and 0 <= slot < len(rows), "subtree ref is malformed")
        require(slot not in seen, "subtree contains a cycle or shared node")
        seen.add(slot)
        node = rows[slot]
        result.append(node)
        stack.extend(child["slot"] for child in reversed(node["children"]))
    return result


def source_receiver_call(tree: dict[str, Any], control_kind: str) -> tuple[dict[str, Any], dict[str, Any], dict[str, Any]]:
    """Return the authored condition CallWithBlock, its direct Call, and Block."""
    control = source_receiver_control(tree, control_kind)
    control_children = child_rows(tree, control)
    require(len(control_children) == 3, f"{control_kind} control has the wrong child count")
    wrapper = control_children[0]
    require(wrapper["kind"] == "CallWithBlock", "postfix condition is not CallWithBlock")
    wrapper_children = child_rows(tree, wrapper)
    require(len(wrapper_children) == 2 and wrapper_children[1]["kind"] == "Block",
            "CallWithBlock does not retain its direct Call and Block")
    receiver_call = wrapper_children[0]
    require(receiver_call["kind"] == "Call", "CallWithBlock receiver is not a Call")
    return wrapper, receiver_call, wrapper_children[1]


def source_receiver_control(tree: dict[str, Any], control_kind: str) -> dict[str, Any]:
    """Select the unique control whose condition is the receiver-brace wrapper."""
    matches = []
    for row in tree["nodes"]:
        if row["kind"] != control_kind:
            continue
        children = row.get("children")
        if not isinstance(children, list) or len(children) != 3:
            continue
        first = children[0]
        if not isinstance(first, dict):
            continue
        slot = first.get("slot")
        if (first.get("arena_ref") == tree["arena_ref"] and type(slot) is int
                and 0 <= slot < len(tree["nodes"])
                and tree["nodes"][slot]["kind"] == "CallWithBlock"):
            matches.append(row)
    require(len(matches) == 1, f"expected one {control_kind} receiver-brace control, found {len(matches)}")
    return matches[0]


def rebase_subtree(tree: dict[str, Any], root: dict[str, Any]) -> dict[str, Any]:
    """Keep a connected subtree byte-for-byte in shape while densely rebasing refs."""
    ordered = sorted(subtree_rows(tree, root), key=lambda row: row["ref"]["slot"])
    remap = {row["ref"]["slot"]: index for index, row in enumerate(ordered)}
    result_rows = []
    for row in ordered:
        changed = copy.deepcopy(row)
        old_slot = row["ref"]["slot"]
        changed["ref"] = {"arena_ref": tree["arena_ref"], "slot": remap[old_slot]}
        changed["children"] = [
            {"arena_ref": tree["arena_ref"], "slot": remap[child["slot"]]}
            for child in row["children"]
        ]
        result_rows.append(changed)
    root_slot = remap[root["ref"]["slot"]]
    return {
        "revision_ref": tree["revision_ref"],
        "arena_ref": tree["arena_ref"],
        "root": {"arena_ref": tree["arena_ref"], "slot": root_slot},
        "allocated_node_count": len(result_rows),
        "nodes": result_rows,
    }


def artifact_document(wire: Any, schema_sha: str, source: bytes, path: str, tree: dict[str, Any]) -> tuple[dict[str, Any], dict[str, Any]]:
    manifest = "a" * 64
    closure = "b" * 64
    capture = {
        "manifest_sha256": manifest,
        "closure_sha256": closure,
        "head": "c" * 40,
        "pin": {"version": PIN_VERSION, "commit": PIN_COMMIT, "tree": PIN_TREE},
        "schema_sha256": schema_sha,
    }
    member = {"order": 0, "path": path, "bytes": len(source), "sha256": sha256(source)}
    document = {
        "schema": wire.WIRE_SCHEMA,
        "candidate": "AdamasV2",
        "capture": capture,
        "member": member,
        "source_unit": {
            "workspace_id": "adamas-v2-source-closure",
            "uri": f"source-closure://{manifest}/{path}",
            "resolution_root_id": f"closure:{closure}",
        },
        "parse": {"status": "Complete", "issue": None},
        "projection": {"status": "Complete", "issue": None},
        "tree": tree,
    }
    return document, {"capture": capture, "member": member}


def validate_public(wire: Any, document: dict[str, Any], bound: dict[str, Any], schema: dict[str, Any], source: bytes) -> tuple[dict[str, Any], bytes]:
    raw = wire.canonical_json(document)
    validated = wire.validate_artifact_bytes(
        raw,
        expected_sha256=sha256(raw),
        expected_member=bound["member"],
        capture=bound["capture"],
        schema=schema,
        source_bytes=source,
        cap=wire.MAX_ARTIFACT_BYTES_EACH,
    )
    return validated, raw


def direct_control_artifact(
    wire: Any, source: bytes, schema_sha: str, path: str, tree: dict[str, Any],
) -> tuple[dict[str, Any], dict[str, Any]]:
    """Build a fixture-local caller-bound artifact around one actual candidate tree."""
    return artifact_document(wire, schema_sha, source, path, tree)


NESTED_SHORTHAND_SOURCE = (
    b"class NestedShorthand\n"
    b"  def run(items : String)\n"
    b"    fallback() if items.ready? { |token| items.map(&.empty?) }\n"
    b"  end\n"
    b"end\n"
)


def nested_shorthand_tree(source: bytes) -> dict[str, Any]:
    """Construct a source-ranged negative only; this is not parser evidence."""
    require(source == NESTED_SHORTHAND_SOURCE, "nested-shorthand source bytes changed")

    def find(needle: bytes, start: int = 0) -> int:
        position = source.find(needle, start)
        require(position >= 0, f"nested-shorthand source lacks anchor {needle!r}")
        return position

    def node(kind: str, start: int, end: int, children: list[dict[str, Any]] | None = None, **fields: Any) -> dict[str, Any]:
        result: dict[str, Any] = {
            "kind": kind,
            "span": [start, end],
            "path_is_absolute": False,
            "is_struct": False,
            "is_abstract": False,
            "children": children or [],
        }
        result.update(fields)
        return result

    class_start = find(b"class NestedShorthand")
    class_name_start = find(b"NestedShorthand", class_start)
    class_name_end = class_name_start + len(b"NestedShorthand")
    class_end_start = source.rfind(b"end")
    class_end = class_end_start + len(b"end")

    method_start = find(b"def run")
    method_name_start = method_start + len(b"def ")
    method_name_end = method_name_start + len(b"run")
    method_end_start = source.rfind(b"  end\nend") + 2
    method_end = method_end_start + len(b"end")
    signature_open = find(b"(", method_name_end)
    signature_close = find(b")", signature_open)
    parameter_start = find(b"items", signature_open)
    parameter_name_end = parameter_start + len(b"items")
    type_start = find(b"String", parameter_name_end)
    type_end = type_start + len(b"String")

    fallback_start = find(b"fallback()")
    fallback_end = fallback_start + len(b"fallback()")
    condition_start = find(b"items.ready?")
    receiver_end = condition_start + len(b"items")
    condition_name_start = find(b"ready?", receiver_end)
    condition_name_end = condition_name_start + len(b"ready?")
    brace_start = find(b"{ |token|", condition_name_end)
    close_brace = source.rfind(b"}")
    brace_end = close_brace + 1
    condition_end = brace_end
    header_start = find(b"|", brace_start)
    header_end = find(b"|", header_start + 1) + 1
    block_parameter_start = find(b"token", header_start + 1)
    block_parameter_end = block_parameter_start + len(b"token")

    body_receiver_start = find(b"items.map", header_end)
    body_receiver_end = body_receiver_start + len(b"items")
    body_name_start = find(b"map", body_receiver_end)
    body_name_end = body_name_start + len(b"map")
    shorthand_amp = find(b"&.empty?", body_name_end)
    shorthand_dot = shorthand_amp + 1
    shorthand_name_start = shorthand_dot + 1
    shorthand_name_end = shorthand_name_start + len(b"empty?")
    body_end = find(b")", shorthand_name_end) + 1

    implicit = node("ImplicitBlockReceiver", shorthand_dot, shorthand_dot)
    empty_call = node(
        "Call", shorthand_dot, shorthand_name_end, [implicit],
        name="empty?", name_span=[shorthand_name_start, shorthand_name_end], call_form="Receiver",
    )
    shorthand = node("ShorthandBlock", shorthand_amp, shorthand_name_end, [empty_call])
    body_receiver = node("Var", body_receiver_start, body_receiver_end, name="items")
    body_call = node(
        "Call", body_receiver_start, body_end, [body_receiver, shorthand],
        name="map", name_span=[body_name_start, body_name_end], call_form="ReceiverParenthesizedShorthand",
    )
    block = node(
        "Block", brace_start, brace_end, [body_call], end_span=[close_brace, brace_end],
        header_span=[header_start, header_end],
        block_parameters=[{"name": "token", "name_span": [block_parameter_start, block_parameter_end]}],
    )
    condition_receiver = node("Var", condition_start, receiver_end, name="items")
    condition_call = node(
        "Call", condition_start, condition_name_end, [condition_receiver],
        name="ready?", name_span=[condition_name_start, condition_name_end], call_form="Receiver",
    )
    wrapper = node("CallWithBlock", condition_start, condition_end, [condition_call, block])
    fallback = node(
        "Call", fallback_start, fallback_end, [], name="fallback",
        name_span=[fallback_start, fallback_start + len(b"fallback")], call_form="ParenthesizedDirect",
    )
    else_anchor = node("Nop", condition_end, condition_end)
    control = node("If", fallback_start, condition_end, [wrapper, fallback, else_anchor])
    # The admitted method statement lane owns the postfix control directly.
    # This synthetic artifact tests only strict transport refusal, not parser
    # or Pin behavior.
    body = node("MethodBody", fallback_start, condition_end, [control])
    string_segment = node("PathSegment", type_start, type_end, name="String")
    string_path = node("Path", type_start, type_end, [string_segment])
    parameter = node(
        "MethodParameter", parameter_start, type_end, [string_path],
        name="items", name_span=[parameter_start, parameter_name_end],
    )
    signature = node("MethodSignature", signature_open, signature_close + 1, [parameter])
    method = node(
        "MethodDef", method_start, method_end, [signature, body], name="run",
        name_span=[method_name_start, method_name_end], end_span=[method_end_start, method_end],
    )
    class_segment = node("PathSegment", class_name_start, class_name_end, name="NestedShorthand")
    class_path = node("Path", class_name_start, class_name_end, [class_segment])
    nominal_body = node("NominalBody", method_start, method_end, [method])
    root = node(
        "ClassDef", class_start, class_end, [class_path, nominal_body],
        end_span=[class_end_start, class_end],
    )

    next_ref = 0

    def assign_refs(current: dict[str, Any]) -> None:
        nonlocal next_ref
        for child in current["children"]:
            assign_refs(child)
        current["ref"] = next_ref
        next_ref += 1

    assign_refs(root)
    return root


def nested_shorthand_control(wire: Any, schema: dict[str, Any], schema_sha: str) -> dict[str, Any]:
    source = NESTED_SHORTHAND_SOURCE
    tree = wire_tree(nested_shorthand_tree(source))
    document, bound = artifact_document(
        wire, schema_sha, source, "synthetic/nested_shorthand.cr", tree,
    )
    return {"source": source, "tree": tree, "document": document, "bound": bound, "schema": schema}


def reject_nested_shorthand_control(
    wire: Any, schema: dict[str, Any], schema_sha: str, output_dir: Path,
) -> dict[str, Any]:
    """Exercise the family guard with a caller-bound synthetic complete tree."""
    case_dir = output_dir / "synthetic-nested-shorthand"
    case_dir.mkdir(mode=0o700)
    case = nested_shorthand_control(wire, schema, schema_sha)
    raw = wire.canonical_json(case["document"])
    artifact_path = case_dir / "caller-bound-synthetic-artifact.json"
    write_once(artifact_path, raw)
    try:
        wire.validate_artifact_bytes(
            raw,
            expected_sha256=sha256(raw),
            expected_member=case["bound"]["member"],
            capture=case["bound"]["capture"],
            schema=case["schema"],
            source_bytes=case["source"],
            cap=wire.MAX_ARTIFACT_BYTES_EACH,
        )
    except wire.CandidateWireError as error:
        message = str(error)
        expected = "strict wire receiver-brace Call subtree cannot contain a nested Block, CallWithBlock, or ShorthandBlock"
        require(expected in message, f"nested shorthand reached the wrong guard: {message}")
        return {
            "label": "nested-shorthand-body",
            "result": "rejected",
            "error": message,
            "synthetic_scope": "source-ranged caller-bound negative; no parser or Pin evidence",
            "source_sha256": sha256(case["source"]),
            "artifact_sha256": sha256(raw),
            "artifact_bytes": len(raw),
            "node_count": case["tree"]["allocated_node_count"],
        }
    raise CheckError("synthetic nested-shorthand artifact was accepted")


def public_mutation(
    wire: Any,
    baseline: dict[str, Any],
    bound: dict[str, Any],
    schema: dict[str, Any],
    source: bytes,
    output_dir: Path,
    label: str,
    mutate: Callable[[dict[str, Any]], None],
    expected: str,
) -> dict[str, Any]:
    changed = copy.deepcopy(baseline)
    mutate(changed["tree"])
    raw = wire.canonical_json(changed)
    try:
        wire.validate_artifact_bytes(
            raw,
            expected_sha256=sha256(raw),
            expected_member=bound["member"],
            capture=bound["capture"],
            schema=schema,
            source_bytes=source,
            cap=wire.MAX_ARTIFACT_BYTES_EACH,
        )
    except wire.CandidateWireError as error:
        message = str(error)
        require(expected in message, f"{label}: wrong rejection seam: {message}")
        path = output_dir / f"mutation-{label}.json"
        write_once(path, raw)
        return {"label": label, "result": "rejected", "sha256": sha256(raw), "bytes": len(raw), "error": message}
    raise CheckError(f"public mutation {label} was accepted")



def _slot(reference: Any) -> int:
    if (not isinstance(reference, dict) or reference.get("arena_ref") != "a0" or
            type(reference.get("slot")) is not int):
        raise ValueError("unexpected strict-v4 arena reference")
    return reference["slot"]


def _row(tree: dict[str, Any], slot: int) -> dict[str, Any]:
    rows = tree.get("nodes")
    if not isinstance(rows, list) or not 0 <= slot < len(rows):
        raise ValueError("strict-v4 node slot is outside the candidate tree")
    return rows[slot]


def _children(row: dict[str, Any]) -> list[int]:
    children = row.get("children")
    if not isinstance(children, list):
        raise ValueError("strict-v4 child list is malformed")
    return [_slot(child) for child in children]


def _family(tree: dict[str, Any]) -> tuple[dict[str, Any], dict[str, Any], dict[str, Any], dict[str, Any]]:
    matches = []
    for control in tree.get("nodes", []):
        if control.get("kind") not in {"If", "Unless"}:
            continue
        child_slots = _children(control)
        if len(child_slots) == 3 and _row(tree, child_slots[0]).get("kind") == "CallWithBlock":
            matches.append((control, _row(tree, child_slots[0])))
    if len(matches) != 1:
        raise ValueError(f"expected one postfix receiver-brace control, found {len(matches)}")
    control, wrapper = matches[0]
    wrapped = _children(wrapper)
    if (len(wrapped) != 2 or _row(tree, wrapped[0]).get("kind") != "Call" or
            _row(tree, wrapped[1]).get("kind") != "Block"):
        raise ValueError("baseline does not contain CallWithBlock -> [Call, Block]")
    return control, wrapper, _row(tree, wrapped[0]), _row(tree, wrapped[1])


def _reference(slot: int) -> dict[str, Any]:
    return {"arena_ref": "a0", "slot": slot}


def _descendants(tree: dict[str, Any], root_slot: int) -> set[int]:
    pending = [root_slot]
    found: set[int] = set()
    while pending:
        slot = pending.pop()
        if slot in found:
            raise ValueError("baseline contains shared or cyclic descendants")
        found.add(slot)
        pending.extend(_children(_row(tree, slot)))
    return found


def _drop_wrapper_and_block(tree: dict[str, Any]) -> None:
    """Replace the condition with its existing receiver Call and prune the rest."""
    control, wrapper, call, block = _family(tree)
    control_slot = _slot(control["ref"])
    wrapper_slot = _slot(wrapper["ref"])
    call_slot = _slot(call["ref"])
    block_slot = _slot(block["ref"])

    # The nested receiver Call remains a complete source-ranged Call subtree.
    # Remove the wrapper and the complete Block subtree, then relink the
    # postfix control directly to that Call. This is a coherent omission, not
    # a dangling-edge or orphan-node transport failure.
    removed = _descendants(tree, block_slot) | {wrapper_slot}
    control_children = _children(control)
    if control_children[0] != wrapper_slot:
        raise ValueError("condition wrapper moved during omission construction")
    control["children"][0] = _reference(call_slot)

    old_rows = tree["nodes"]
    kept_old_slots = [slot for slot in range(len(old_rows)) if slot not in removed]
    remap = {old: new for new, old in enumerate(kept_old_slots)}
    if control_slot not in remap or call_slot not in remap:
        raise ValueError("omission accidentally pruned a required condition node")

    dense_rows = []
    for old_slot in kept_old_slots:
        row = old_rows[old_slot]
        rewritten = []
        for child in row["children"]:
            child_slot = _slot(child)
            if old_slot == control_slot and child_slot == call_slot:
                rewritten.append(_reference(remap[call_slot]))
            elif child_slot in removed:
                raise ValueError("pruned node still has an incoming retained edge")
            else:
                rewritten.append(_reference(remap[child_slot]))
        row["children"] = rewritten
        row["ref"] = _reference(remap[old_slot])
        dense_rows.append(row)

    old_root = _slot(tree["root"])
    if old_root not in remap or remap[old_root] != len(dense_rows) - 1:
        raise ValueError("dense omission did not retain the final root allocation")
    tree["nodes"] = dense_rows
    tree["allocated_node_count"] = len(dense_rows)
    tree["root"] = _reference(remap[old_root])


def append_extra_mutants(
    wire: Any,
    baseline: dict[str, Any],
    bound: dict[str, Any],
    schema: dict[str, Any],
    source: bytes,
    output_dir: Any,
    find_node: Callable[..., dict[str, Any]],
    require: Callable[[bool, str], None],
    public_mutation: Callable[..., dict[str, Any]],
) -> list[dict[str, Any]]:
    """Run additional coherent public-reader mutations against one fixture."""
    results: list[dict[str, Any]] = []

    def mutate_wrapper_order(tree: dict[str, Any]) -> None:
        _control, wrapper, _call, _block = _family(tree)
        wrapper["children"].reverse()

    results.append(public_mutation(
        wire, baseline, bound, schema, source, output_dir, "wrapper-child-order",
        mutate_wrapper_order, "strict wire postfix condition must retain CallWithBlock->[Call, Block]",
    ))

    def mutate_header_span(tree: dict[str, Any]) -> None:
        _control, _wrapper, _call, block = _family(tree)
        header = block.get("header_span")
        require(isinstance(header, dict) and header["start_byte"] < header["end_byte"],
                "brace header has no mutable source range")
        header["start_byte"] += 1

    results.append(public_mutation(
        wire, baseline, bound, schema, source, output_dir, "block-header-span",
        mutate_header_span, "strict wire Block spans/header/closing delimiter differ from immutable source facts",
    ))

    def mutate_parameter_span(tree: dict[str, Any]) -> None:
        _control, _wrapper, _call, block = _family(tree)
        parameters = block.get("block_parameters")
        require(isinstance(parameters, list) and len(parameters) == 1,
                "brace Block does not have one parameter")
        name_span = parameters[0].get("name_span")
        require(isinstance(name_span, dict) and name_span["start_byte"] < name_span["end_byte"],
                "brace parameter has no mutable source range")
        name_span["start_byte"] += 1

    results.append(public_mutation(
        wire, baseline, bound, schema, source, output_dir, "block-parameter-span",
        mutate_parameter_span, "strict wire Block parameter differs from immutable source facts",
    ))

    def mutate_body_span(tree: dict[str, Any]) -> None:
        _control, _wrapper, _call, block = _family(tree)
        body_slots = _children(block)
        require(len(body_slots) == 1, "brace Block does not have one body child")
        body = _row(tree, body_slots[0])
        body_span = body["span"]
        # Widen left over source trivia while retaining every child/name span.
        # This keeps the mutation inside the Block and reaches the immutable
        # source-range guard instead of generic child-containment checks.
        require(body["kind"] in {"And", "Call"}, "brace body has an unexpected kind")
        header = block.get("header_span")
        require(isinstance(header, dict) and body_span["start_byte"] > header["end_byte"],
                "brace body has no preceding contained trivia byte")
        body_span["start_byte"] -= 1

    results.append(public_mutation(
        wire, baseline, bound, schema, source, output_dir, "body-span-contained",
        mutate_body_span, "strict wire receiver-brace body span differs from its immutable source fact",
    ))

    control, _wrapper, _call, block = _family(baseline["tree"])
    body_slot = _children(block)[0]
    body_row = _row(baseline["tree"], body_slot)
    if body_row.get("kind") == "Call":
        def mutate_body_var(tree: dict[str, Any]) -> None:
            _control, _wrapper, _call, current_block = _family(tree)
            current_body = _row(tree, _children(current_block)[0])
            body_nodes = _descendants(tree, _slot(current_body["ref"]))
            variables = [
                _row(tree, slot) for slot in body_nodes
                if _row(tree, slot).get("kind") == "Var"
            ]
            require(len(variables) == 1, "ordinary fixture body does not have one source Var")
            variables[0]["name"] = "forged"

        results.append(public_mutation(
            wire, baseline, bound, schema, source, output_dir, "ordinary-body-var-name",
            mutate_body_var, "receiver-brace Call/Var subtree differs from source-authenticated geometry",
        ))

    if body_row.get("kind") == "And":
        def mutate_operator_name(tree: dict[str, Any]) -> None:
            comparison = find_node(tree, kind="Call", name=">=")
            comparison["name"] = ">"

        results.append(public_mutation(
            wire, baseline, bound, schema, source, output_dir, "range-comparison-operator-name",
            mutate_operator_name, "strict wire comparison Call operator/source range is inconsistent",
        ))

    def mutate_control_slots(tree: dict[str, Any]) -> None:
        control_row, _wrapper, _call, _block = _family(tree)
        control_row["children"][1], control_row["children"][2] = (
            control_row["children"][2], control_row["children"][1]
        )

    results.append(public_mutation(
        wire, baseline, bound, schema, source, output_dir, "postfix-control-body-else-relink",
        mutate_control_slots, "strict wire postfix control span/body/else slot is not source-authenticated",
    ))

    results.append(public_mutation(
        wire, baseline, bound, schema, source, output_dir, "complete-wrapper-block-erasure-dense-relink",
        _drop_wrapper_and_block, "source-authenticated postfix receiver-brace control is erased or retagged",
    ))
    return results

def fixture_case(name: str, candidate_path: Path, output_root: Path, normalizer: Any, wire: Any, schema: dict[str, Any], schema_sha: str, source_module: Any) -> dict[str, Any]:
    case_dir = output_root / name
    case_dir.mkdir(mode=0o700)
    source, capture, pin_raw = read_fixture(name)
    candidate_raw = candidate_path.read_bytes()
    candidate = json.loads(candidate_raw.decode("utf-8", "strict"))
    require(candidate.get("schema") == 1 and candidate.get("candidate") == "AdamasV2", f"{name}: candidate wire identity changed")
    require(candidate.get("ast_field_schema") == "call-block-params-v1", f"{name}: serializer omitted block-parameter schema")
    rows = candidate.get("cases")
    require(isinstance(rows, list) and len(rows) == 1, f"{name}: candidate case roster changed")
    row = rows[0]
    require(row.get("name") == "source-span" and row.get("status") == "Complete", f"{name}: candidate parse not Complete")
    wrapper = row.get("tree")
    require(isinstance(wrapper, dict) and wrapper.get("source_sha256") == sha256(source), f"{name}: candidate source hash differs")
    require(type(wrapper.get("node_count")) is int, f"{name}: candidate node count is missing")
    root = wrapper.get("root")
    require(isinstance(root, dict) and root.get("kind") == "ClassDef", f"{name}: expected the full nominal ClassDef root")
    tree = wire_tree(root)
    require(tree["allocated_node_count"] == wrapper["node_count"], f"{name}: raw arena node count differs")
    control_kind = FIXTURES[name]["control_kind"]
    wrapper_node, receiver_call, brace_block = source_receiver_call(tree, control_kind)
    source_facts = source_module.discover_source_facts(source)
    require(len(source_facts) == 1, f"{name}: source index must discover exactly one receiver-brace family")
    source_fact = source_facts[0]
    require(source_fact.keyword == control_kind.lower(), f"{name}: source index returned the wrong postfix keyword")
    schema_module = load_module(REPOSITORY / "tools/candidate/source_closure_candidate_schema.py", f"_receiver_schema_{name}")
    # This also proves that the current binding map and all referenced source bytes are live.
    loaded_schema, loaded_sha = schema_module.load_verified_schema_binding(REPOSITORY)
    require(loaded_schema == schema and loaded_sha == schema_sha, f"{name}: schema loader result changed")
    wire._validate_tree(tree, source_bytes=source, schema=schema)

    adapter_path = case_dir / "pin-adapter.json"
    write_json_once(adapter_path, pin_adapter(source, capture))
    compare = normalizer.compare_files(
        candidate_path,
        adapter_path,
        profile="source-span",
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
        block_parameter_schema=BLOCK_PARAMETER_SCHEMA,
        block_ast_schema=BLOCK_AST_SCHEMA,
    )
    require(compare.get("candidate_refs_seen") == wrapper["node_count"], f"{name}: projected refs differ from candidate arena")
    require(compare.get("projected_node_count") == capture.get("node_count"), f"{name}: projected AST node count differs from Pin")

    relative_path = str((FIXTURE_ROOT / f"{name}.cr").relative_to(REPOSITORY))
    baseline, bound = artifact_document(wire, schema_sha, source, relative_path, tree)
    validated, baseline_raw = validate_public(wire, baseline, bound, schema, source)
    require(validated["tree"] == tree, f"{name}: public v4 reader changed the actual candidate tree")
    write_once(case_dir / "caller-bound-baseline-artifact.json", baseline_raw)

    controls: list[dict[str, Any]] = []
    expected_kind = control_kind
    alternate_kind = "Unless" if expected_kind == "If" else "If"
    controls.append(public_mutation(
        wire, baseline, bound, schema, source, case_dir, "retag-control-kind",
        lambda mutated, k=alternate_kind: source_receiver_control(mutated, expected_kind).__setitem__("kind", k),
        "source-authenticated postfix receiver-brace control is erased or retagged",
    ))

    def mutate_end_span(mutated: dict[str, Any]) -> None:
        control = source_receiver_control(mutated, expected_kind)
        control["end_span"] = control["span"]
    controls.append(public_mutation(
        wire, baseline, bound, schema, source, case_dir, "control-end-span",
        mutate_end_span, "strict wire postfix control span/body/else slot is not source-authenticated",
    ))

    def mutate_nop_span(mutated: dict[str, Any]) -> None:
        control = source_receiver_control(mutated, expected_kind)
        nop = mutated["nodes"][control["children"][2]["slot"]]
        start = nop["span"]["start_byte"]
        require(start > 0, f"{name}: no room for Nop point-span mutation")
        nop["span"]["start_byte"] = start - 1
        nop["span"]["end_byte"] = start - 1
    controls.append(public_mutation(
        wire, baseline, bound, schema, source, case_dir, "else-nop-point-span",
        mutate_nop_span, "strict wire postfix control span/body/else slot is not source-authenticated",
    ))

    def mutate_call_name(mutated: dict[str, Any]) -> None:
        call = source_receiver_call(mutated, expected_kind)[1]
        call["name"] = "forged?"
    controls.append(public_mutation(
        wire, baseline, bound, schema, source, case_dir, "receiver-call-name-source-retained",
        mutate_call_name, "strict wire condition must retain the exact source-authenticated direct receiver Call",
    ))

    def mutate_parameter(mutated: dict[str, Any]) -> None:
        block = find_node(mutated, kind="Block")
        require(len(block["block_parameters"]) == 1, f"{name}: expected one block parameter")
        block["block_parameters"][0]["name"] = "forged"
    controls.append(public_mutation(
        wire, baseline, bound, schema, source, case_dir, "block-parameter-name",
        mutate_parameter, "strict wire Block parameter differs from immutable source facts",
    ))

    def mutate_receiver_var(mutated: dict[str, Any]) -> None:
        _wrapper, call, _block = source_receiver_call(mutated, expected_kind)
        variables = [node for node in subtree_rows(mutated, call) if node["kind"] == "Var"]
        require(len(variables) == 1, f"{name}: condition receiver must contain one source Var")
        variable = variables[0]
        variable["name"] = "other"
    controls.append(public_mutation(
        wire, baseline, bound, schema, source, case_dir, "receiver-var-name-retained-span",
        mutate_receiver_var, "receiver-brace Call/Var subtree differs from source-authenticated geometry",
    ))

    def mutate_shortened_receiver_var(mutated: dict[str, Any]) -> None:
        _wrapper, call, _block = source_receiver_call(mutated, expected_kind)
        variables = [node for node in subtree_rows(mutated, call) if node["kind"] == "Var"]
        require(len(variables) == 1, f"{name}: condition receiver must contain one source Var")
        variable = variables[0]
        span = variable["span"]
        original = source[span["start_byte"]:span["end_byte"]]
        require(len(original) > 2, f"{name}: source receiver Var is too short for a narrowed substring")
        shortened = original[2:]
        variable["span"] = {**span, "start_byte": span["start_byte"] + 2}
        variable["name"] = shortened.decode("utf-8", "strict")
    controls.append(public_mutation(
        wire, baseline, bound, schema, source, case_dir, "receiver-var-shortened-source-subspan",
        mutate_shortened_receiver_var, "receiver-brace Call/Var subtree differs from source-authenticated geometry",
    ))

    if name == "receiver_brace_decimal_i64_inspect":
        def mutate_middle_call(mutated: dict[str, Any]) -> None:
            call = find_node(mutated, kind="Call", name="each_byte")
            call["name"] = "each_bytx"
        controls.append(public_mutation(
            wire, baseline, bound, schema, source, case_dir, "intermediate-call-name-retained-span",
            mutate_middle_call, "receiver-brace Call/Var subtree differs from source-authenticated geometry",
        ))

        def mutate_and_kind(mutated: dict[str, Any]) -> None:
            find_node(mutated, kind="And")["kind"] = "Or"
        controls.append(public_mutation(
            wire, baseline, bound, schema, source, case_dir, "range-predicate-and-kind",
            mutate_and_kind, "strict wire And is not the exact parameter-bound UInt8 range predicate",
        ))

        def mutate_literal_value(mutated: dict[str, Any]) -> None:
            literals = [
                node for node in mutated["nodes"]
                if node["kind"] == "NumberLiteral"
                and isinstance(node.get("integer_literal"), dict)
                and node["integer_literal"].get("kind") == "HexUInt8"
            ]
            require(len(literals) == 2, "Decimal fixture should contain two HexUInt8 range literals")
            literals[0]["integer_literal"]["raw_spelling"] = "0x31_u8"
            literals[0]["integer_literal"]["value"]["decimal"] = "49"
        controls.append(public_mutation(
            wire, baseline, bound, schema, source, case_dir, "hex-literal-value-source-retained",
            mutate_literal_value, "strict wire comparison right operand is not the exact source-owned HexUInt8 literal",
        ))

        def mutate_comparison_span(mutated: dict[str, Any]) -> None:
            comparison = find_node(mutated, kind="Call", name=">=")
            and_node = find_node(mutated, kind="And")
            require(comparison["span"]["end_byte"] < and_node["span"]["end_byte"],
                    "comparison has no following byte inside the And span")
            comparison["span"]["end_byte"] += 1
        controls.append(public_mutation(
            wire, baseline, bound, schema, source, case_dir, "comparison-call-span",
            mutate_comparison_span, "strict wire comparison Call operator/source range is inconsistent",
        ))

    controls.extend(append_extra_mutants(
        wire, baseline, bound, schema, source, case_dir, find_node, require, public_mutation,
    ))

    def mutate_detach_control(mutated: dict[str, Any]) -> None:
        control = source_receiver_control(mutated, expected_kind)
        rebased = rebase_subtree(mutated, control)
        mutated.clear()
        mutated.update(rebased)

    controls.append(public_mutation(
        wire, baseline, bound, schema, source, case_dir, "detached-control-subtree-owner",
        mutate_detach_control, "strict wire postfix control has no nominal method owner",
    ))

    no_fact_sources = {
        "quoted-and-commented-lookalikes": b'class Fake\n  def f(items : String) : Bool\n    "return true if items.any? { |byte| byte.zero? }"\n    # if items.any? { |byte| byte.zero? }\n    false\n  end\nend\n',
        "receiver-member-keywords": b'class Fake\n  def f(receiver : String) : Bool\n    receiver.if\n    receiver.unless\n    false\n  end\nend\n',
        "char-brace": b"class Fake\n  def f : Char\n    '}'\n  end\nend\n",
        "ordinary-do-end-block": b'class Fake\n  def f(items : String) : Bool\n    items.any? do |byte|\n      byte.zero?\n    end\n  end\nend\n',
        "collection-brace": b'class Fake\n  def f : Hash(String, Int32)\n    {"x" => 1}\n  end\nend\n',
        "proc-literal-brace-decoy": b'class Fake\n  def f(items : String) : Proc(String, Bool)\n    -> { items.any? { |byte| byte.zero? } }\n  end\nend\n',
    }
    no_fact_results = []
    for label, fake_source in no_fact_sources.items():
        facts = source_module.discover_source_facts(fake_source)
        require(not facts, f"source scanner granted a receiver-brace fact for {label}")
        no_fact_results.append({"label": label, "result": "no-source-fact", "source_sha256": sha256(fake_source)})

    try:
        normalizer.compare_files(
            candidate_path,
            case_dir / "pin-adapter.json",
            profile="source-span",
            def_field_schema=DEF_SCHEMA,
            ast_field_schema=AST_SCHEMA,
        )
    except normalizer.ProjectionError as error:
        message = str(error)
        require("requires the complete source-span call-block-params-v1 full-AST selector tuple" in message,
                f"{name}: omitted selector refused for an unrelated reason: {message}")
        default_refusal = message
    else:
        raise CheckError(f"{name}: receiver-brace full-AST comparison accepted without its selector tuple")

    result = {
        "fixture": name,
        "source_bytes": len(source),
        "source_sha256": sha256(source),
        "pin_capture_sha256": sha256(pin_raw),
        "pin_node_count": capture["node_count"],
        "candidate_artifact_sha256": sha256(candidate_raw),
        "candidate_tree_node_count": wrapper["node_count"],
        "candidate_root_kind": root["kind"],
        "source_index_fact": {
            "keyword": source_fact.keyword,
            "condition": [source_fact.condition_start_byte, source_fact.condition_end_byte],
            "receiver": [source_fact.receiver_start_byte, source_fact.receiver_end_byte],
            "method_name": [source_fact.method_name_start_byte, source_fact.method_name_end_byte],
            "brace": [source_fact.brace_start_byte, source_fact.brace_end_byte],
            "parameter": source_fact.parameter_name,
            "body": [source_fact.body_start_byte, source_fact.body_end_byte],
        },
        "pin_full_ast_projection": "PASS",
        "strict_v4_actual_candidate_tree": "PASS",
        "caller_bound_public_artifact_baseline": {"result": "accepted", "sha256": sha256(baseline_raw), "bytes": len(baseline_raw)},
        "selector_omission_refusal": default_refusal,
        "public_mutations": controls,
        "scanner_no_fact_controls": no_fact_results,
    }
    write_json_once(case_dir / "result.json", result)
    return result


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--candidate-output-root", required=True, type=Path)
    parser.add_argument("--output-dir", required=True, type=Path)
    args = parser.parse_args()
    candidate_root = args.candidate_output_root.expanduser().absolute()
    output_dir = args.output_dir.expanduser().absolute()
    require(candidate_root.is_dir() and not candidate_root.is_symlink(), "candidate output root must be an existing nonsymlink directory")
    require(not output_dir.exists(), f"output directory already exists: {output_dir}")
    paths = required_inputs(candidate_root)
    before = snapshot(paths)
    output_dir.mkdir(parents=True, mode=0o700)
    record: dict[str, Any] = {
        "schema": "adamas-receiver-brace-postfix-control-wire-check/v1",
        "pin": {"version": PIN_VERSION, "commit": PIN_COMMIT, "tree": PIN_TREE},
        "selectors": {
            "profile": "source-span",
            "def_field_schema": DEF_SCHEMA,
            "ast_field_schema": AST_SCHEMA,
            "block_parameter_schema": BLOCK_PARAMETER_SCHEMA,
            "block_ast_schema": BLOCK_AST_SCHEMA,
        },
        "fixture_evidence_scope": "three retained full-file Pin AST captures; no new Pin process was run by this checker",
        "public_envelope_scope": "fixture-local caller-bound synthetic v4 envelopes; no verified source-closure provenance claim",
        "input_before": before,
        "cases": [],
    }
    try:
        schema_module = load_module(REPOSITORY / "tools/candidate/source_closure_candidate_schema.py", "_receiver_brace_schema")
        schema, schema_sha = schema_module.load_verified_schema_binding(REPOSITORY)
        wire = load_module(REPOSITORY / "tools/candidate/source_closure_candidate_tree/wire.py", "_receiver_brace_wire")
        normalizer = load_module(REPOSITORY / "tools/candidate/source_span_pin_normalizer.py", "_receiver_brace_normalizer")
        source_module = load_module(
            REPOSITORY / "tools/candidate/source_closure_candidate_tree/receiver_brace_control_validation.py",
            "_receiver_brace_source_validation",
        )
        schema_bytes = (REPOSITORY / "tools/candidate/source_closure_candidate_schema_v4.json").read_bytes()
        require(sha256(schema_bytes) == schema_sha, "schema bytes differ from the loader-bound digest")
        for name in FIXTURES:
            candidate_path = candidate_root / name / "candidate-wire.json"
            case_result = fixture_case(name, candidate_path, output_dir, normalizer, wire, schema, schema_sha, source_module)
            record["cases"].append(case_result)
        record["synthetic_controls"] = [
            reject_nested_shorthand_control(wire, schema, schema_sha, output_dir),
        ]
        after = snapshot(paths)
        require(after == before, "a source, fixture, schema, checker, or candidate input changed during validation")
        record["input_after"] = after
        record["inputs_stable"] = True
        record["counts"] = {
            "pin_full_ast_equal": len(record["cases"]),
            "strict_v4_baselines": len(record["cases"]),
            "public_artifact_rejections": sum(len(case["public_mutations"]) for case in record["cases"]),
            "scanner_no_fact_controls": sum(len(case["scanner_no_fact_controls"]) for case in record["cases"]),
            "synthetic_public_artifact_rejections": len(record["synthetic_controls"]),
        }
        record["verdict"] = "PASS"
        write_json_once(output_dir / "result.json", record)
        print(json.dumps({"verdict": "PASS", "cases": len(record["cases"]), "result": str(output_dir / "result.json")}, sort_keys=True))
        return 0
    except BaseException as error:
        record["failure"] = f"{type(error).__name__}: {error}"
        try:
            record["input_after"] = snapshot(paths)
            record["inputs_stable"] = record["input_after"] == record["input_before"]
        except BaseException as snapshot_error:
            record["snapshot_failure"] = f"{type(snapshot_error).__name__}: {snapshot_error}"
        if not (output_dir / "result.json").exists():
            write_json_once(output_dir / "result.json", record)
        raise


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except CheckError as error:
        print(f"receiver-brace wire check failed: {error}", file=sys.stderr)
        raise SystemExit(1)
