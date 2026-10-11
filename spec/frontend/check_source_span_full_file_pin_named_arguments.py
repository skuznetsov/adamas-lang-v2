#!/usr/bin/env python3
"""Compare the complete pinned Crystal AST for named-call argument fixtures."""

from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import sys
import tempfile
import time
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
PIN = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
TREE = "730a7bb495489de56f9d9681e2f6fbcf86d64794"
VERSION = "1.21.1"
FIXTURES = Path("spec/frontend/fixtures/parser_source_span_full_file")
EMITTER = Path("tools/oracle/source_span_full_ast.cr")
RUNNER = Path("tools/candidate/compare_native_slice.py")
ORACLE_MANIFEST = Path("tools/oracle/oracle-manifest.json")
TOOLCHAIN_MANIFEST = Path("tools/native/toolchain-manifest.json")
RESULT_PREFIX = "adamas-v2-source-span-named-arguments-regression"
MAX_BYTES = 1_048_576
NAMED = {
    "named_call_arguments_direct": (
        (("decode", ("enabled", "retries", "nested"), ("args[0]", "named_args[0]", "named_args[1]", "named_args[2]"), False, True),
         ("decorate", ("quoted",), ("named_args[0]",), False, True)),
        {"enabled": "enabled:", "retries": "retries:", "nested": "nested:", "quoted": "quoted:"},
    ),
    "named_call_arguments_receiver": (
        (("configure", ("mode", "attempts"), ("obj", "args[0]", "named_args[0]", "named_args[1]"), True, True),
         ("mode", ("enabled",), ("obj", "named_args[0]"), True, True)),
        {"mode": "mode:", "attempts": "attempts:", "enabled": "enabled:"},
    ),
    "named_call_arguments_constant_key": (
        (("decode", ("Mode",), ("named_args[0]",), False, True),), {"Mode": "Mode:"}),
    "named_call_arguments_string_key": (
        (("decode", ("mode",), ("named_args[0]",), False, True),), {"mode": '"mode":'}),
    "named_call_arguments_command_style": (
        (("decode", ("mode",), ("named_args[0]",), False, False),), {"mode": "mode:"}),
}


class CheckError(RuntimeError):
    pass


def require(ok: bool, message: str) -> None:
    if not ok:
        raise CheckError(message)


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def binding(path: Path) -> dict[str, Any]:
    require(path.is_file() and not path.is_symlink(), f"not a regular input file: {path}")
    data = path.read_bytes()
    try:
        label = str(path.relative_to(ROOT))
    except ValueError:
        label = str(path)
    return {"path": label, "bytes": len(data), "sha256": digest(data)}


def read_json(path: Path) -> dict[str, Any]:
    value = json.loads(path.read_text(encoding="utf-8"))
    require(isinstance(value, dict), f"JSON root is not an object: {path}")
    return value


def walk(root: Any, label: str) -> list[dict[str, Any]]:
    require(isinstance(root, dict), f"{label}: AST root is malformed")
    result, seen, stack = [], set(), [root]
    while stack:
        node = stack.pop()
        require(isinstance(node, dict) and type(node.get("id")) is int, f"{label}: malformed AST node")
        require(node["id"] >= 0 and node["id"] not in seen, f"{label}: duplicate/negative AST id")
        require(isinstance(node.get("kind"), str) and isinstance(node.get("fields"), dict), f"{label}: malformed AST fields")
        children = node.get("children")
        require(isinstance(children, list), f"{label}: malformed AST children")
        seen.add(node["id"])
        result.append(node)
        for child in reversed(children):
            require(isinstance(child, dict) and isinstance(child.get("edge"), str), f"{label}: malformed child edge")
            stack.append(child.get("node"))
    require(seen == set(range(len(seen))), f"{label}: AST ids are not dense")
    return result


def load_case(stem: str, source_rel: Path, expected_root: str | None = None) -> tuple[bytes, dict[str, Any]]:
    source = (ROOT / source_rel).read_bytes()
    require(len(source) <= 65_536, f"{stem}: source exceeds capture cap")
    fixture = read_json(ROOT / FIXTURES / f"{stem}.json")
    pin = fixture.get("pin", {})
    require(fixture.get("schema") == 1 and fixture.get("profile") == "source-span", f"{stem}: fixture profile mismatch")
    require(fixture.get("source") == source.decode("utf-8", errors="strict"), f"{stem}: source bytes changed")
    require(fixture.get("source_sha256") == digest(source), f"{stem}: source hash mismatch")
    require(pin.get("commit") == PIN and pin.get("parse_mode") == "Normal", f"{stem}: Pin identity mismatch")
    ast = pin.get("ast")
    nodes = walk(ast, stem)
    require(ast.get("kind") == pin.get("root_kind", ast.get("kind")), f"{stem}: root kind mismatch")
    require(expected_root is None or pin.get("root_kind") == expected_root, f"{stem}: unexpected root kind")
    require(pin.get("node_count") == len(nodes), f"{stem}: node count mismatch")
    return source, fixture


def named_controls(stem: str, ast: dict[str, Any], source: bytes) -> dict[str, Any]:
    expected_calls, markers = NAMED[stem]
    nodes = walk(ast, stem)
    calls = [node for node in nodes if node["kind"] == "Crystal::Call"]
    for call in calls:
        edges = [child["edge"] for child in call["children"]]
        require(call["fields"].get("has_named_args") is any(edge.startswith("named_args[") for edge in edges), f"{stem}: Call named-argument flag mismatch")
    observed = [call for call in calls if call["fields"].get("has_named_args") is True]
    require(len(observed) == len(expected_calls), f"{stem}: named Call count mismatch")
    named_nodes = []
    ordered_names = []
    for call, (name, names, edges, has_obj, has_parens) in zip(observed, expected_calls, strict=True):
        require(call["fields"].get("name") == name and call["fields"].get("has_obj") is has_obj, f"{stem}: Call host mismatch")
        require(call["fields"].get("has_parentheses") is has_parens, f"{stem}: parenthesized/command-style mismatch")
        require(tuple(child["edge"] for child in call["children"]) == edges, f"{stem}: child edge order mismatch for {name}")
        args = [child["node"] for child in call["children"] if child["edge"].startswith("named_args[")]
        keys = tuple(arg["fields"].get("name") for arg in args)
        require(keys == names, f"{stem}: named key order mismatch for {name}")
        named_nodes.extend(args)
        ordered_names.extend(keys)
    for node in named_nodes:
        name = node["fields"].get("name")
        require(set(node["fields"]) == {"name"} and isinstance(name, str), f"{stem}: NamedArgument field set mismatch")
        require(node.get("name_location") is None, f"{stem}: NamedArgument name_location must be null")
        children = node["children"]
        require(len(children) == 1 and children[0]["edge"] == "value", f"{stem}: NamedArgument value edge mismatch")
        marker = markers[name].encode("ascii")
        start = source.find(marker)
        require(start >= 0 and source.rfind(marker) == start, f"{stem}: key marker missing/ambiguous for {name}")
        loc, end_loc = node.get("location"), node.get("end_location")
        value_end = children[0]["node"].get("end_location")
        require(isinstance(loc, dict) and loc.get("byte_offset") == start, f"{stem}: key byte location mismatch for {name}")
        require(isinstance(end_loc, dict) and isinstance(value_end, dict), f"{stem}: value end location missing")
        end = end_loc.get("byte_offset")
        require(type(end) is int and start <= end < len(source) and value_end.get("byte_offset") == end, f"{stem}: NamedArgument/value geometry mismatch for {name}")
    require(ordered_names == [name for _, names, *_ in expected_calls for name in names], f"{stem}: NamedArgument traversal order mismatch")
    return {"named_calls": [row[0] for row in expected_calls], "ordered_keys": ordered_names, "key/value_geometries_checked": len(named_nodes), "candidate_support_tested": False}


def load_runner(path: Path) -> Any:
    spec = importlib.util.spec_from_file_location("_named_argument_bounded_runner", path)
    require(spec is not None and spec.loader is not None, "cannot load bounded runner")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    require(module.PIN == PIN and module.TREE == TREE and module.MAX_CAPTURE_BYTES == MAX_BYTES, "bounded runner constants changed")
    return module


def run(runner: Any, argv: list[str], env: dict[str, str], timeout: int, label: str) -> tuple[dict[str, Any], Any | None]:
    started = time.monotonic()
    step = {"label": label, "argv": argv, "timeout_seconds": timeout, "combined_output_bytes": MAX_BYTES}
    try:
        result = runner.run_bounded(argv, cwd=ROOT, env=env, timeout=timeout, label=label)
    except Exception as exc:
        step.update(status="RUNNER_ERROR", exit_code=None, raw_streams_complete=False, stdout_bytes=None, stdout_sha256=None, stderr_bytes=None, stderr_sha256=None, failure=f"{type(exc).__name__}: {exc}")
        step["elapsed_seconds"] = round(time.monotonic() - started, 6)
        return step, None
    stdout, stderr = result.stdout.encode("utf-8"), result.stderr.encode("utf-8")
    ascii_streams = result.stdout.isascii() and result.stderr.isascii()
    step.update(status="PASS" if result.returncode == 0 and ascii_streams else "EXIT_OR_ENCODING_FAILURE", exit_code=result.returncode,
                raw_streams_complete=ascii_streams, stdout_bytes=len(stdout), stdout_sha256=digest(stdout),
                stderr_bytes=len(stderr), stderr_sha256=digest(stderr), failure=None if result.returncode == 0 and ascii_streams else "nonzero exit or non-ASCII stream")
    step["elapsed_seconds"] = round(time.monotonic() - started, 6)
    return step, result


def result_path_from_args(argv: list[str] | None = None) -> Path:
    parser = argparse.ArgumentParser(description="Compare the pinned full-AST emitter with retained fixtures.")
    parser.add_argument("--result", type=Path, help="exclusive JSON receipt path; defaults to a unique file under /private/tmp")
    args = parser.parse_args(argv)
    if args.result is None:
        path = Path("/private/tmp") / f"{RESULT_PREFIX}-{time.time_ns()}-{os.getpid()}.json"
    else:
        path = args.result if args.result.is_absolute() else Path.cwd() / args.result
        path = Path(os.path.abspath(path))
    require(path.parent.is_dir(), f"result parent directory does not exist: {path.parent}")
    require(not path.exists() and not path.is_symlink(), f"no-clobber refusal: {path}")
    return path


def main() -> int:
    result_path = result_path_from_args()
    emitter, runner_path = ROOT / EMITTER, ROOT / RUNNER
    oracle_path, toolchain_path = ROOT / ORACLE_MANIFEST, ROOT / TOOLCHAIN_MANIFEST
    oracle = read_json(oracle_path)["oracle"]
    toolchain = read_json(toolchain_path)
    require((oracle.get("version"), oracle.get("commit"), oracle.get("tree")) == (VERSION, PIN, TREE), "oracle manifest identity mismatch")
    require(toolchain["oracle_manifest"]["path"] == str(ORACLE_MANIFEST) and toolchain["oracle_manifest"]["sha256"] == digest(oracle_path.read_bytes()), "toolchain manifest does not bind oracle manifest")
    sdk = toolchain["sdk"]
    sdk_root, developer_dir = Path(sdk["path"]).resolve(strict=True), Path(sdk["developer_dir"]).resolve(strict=True)
    sdk_settings = Path(sdk["settings_path"]).resolve(strict=True)
    require(digest(sdk_settings.read_bytes()) == sdk["settings_sha256"], "SDK settings hash mismatch")
    pin_source = ROOT / ".cache/oracle" / f"crystal-{PIN}" / "source"
    build_path = pin_source.parent / "oracle-build.json"
    build = read_json(build_path)
    require(build.get("schema") == 1 and build.get("pin") == PIN and build.get("tree") == TREE, "pinned build identity mismatch")
    require(build.get("manifest_sha256") == digest(oracle_path.read_bytes()), "pinned build does not bind oracle manifest")
    compiler_rel = Path(build["compiler"]["path"])
    require(not compiler_rel.is_absolute() and ".." not in compiler_rel.parts, "invalid pinned compiler path")
    crystal = pin_source / compiler_rel
    compiler_hash = binding(crystal)["sha256"]
    require(compiler_hash == build["compiler"]["sha256"], "pinned Crystal binary hash mismatch")
    emitter_hash = binding(emitter)["sha256"]
    runner = load_runner(runner_path)

    cases = []
    for stem in NAMED:
        source_rel = FIXTURES / f"{stem}.cr"
        source, fixture = load_case(stem, source_rel, "Crystal::ClassDef")
        pin_data = fixture["pin"]
        require(pin_data.get("compiler_sha256") == compiler_hash, f"{stem}: fixture compiler binding mismatch")
        cases.append({"name": stem, "source_rel": source_rel, "source": source, "fixture": fixture, "controls": stem})
    nominal_source_rel = Path("src/adamas_v2/semantic/nominal_index.cr")
    nominal_source, nominal_fixture = load_case("nominal_index", nominal_source_rel)
    cases.append({"name": "nominal_index_positional_control", "source_rel": nominal_source_rel, "source": nominal_source, "fixture": nominal_fixture, "controls": None})

    syntax = pin_source / "src/compiler/crystal/syntax"
    project_syntax = ROOT / "src/compiler/crystal/syntax.cr"
    require(syntax.is_dir() and not project_syntax.exists(), "pinned syntax missing or shadowed by project source")
    syntax_files = [pin_source / "src/compiler/crystal/syntax.cr", *sorted(syntax.rglob("*.cr"))]
    tracked = [Path(__file__).resolve(), emitter, runner_path, oracle_path, toolchain_path, build_path, sdk_settings, crystal]
    tracked.extend(ROOT / case["source_rel"] for case in cases)
    tracked.extend(ROOT / FIXTURES / f"{case['name'].removesuffix('_positional_control')}.json" for case in cases)
    tracked.extend(syntax_files)
    tracked = list(dict.fromkeys(tracked))
    before = [binding(path) for path in tracked]

    report: dict[str, Any] = {"schema": 1, "scope": "Pin full-AST emitter only; candidate support is not tested",
        "pin": {"version": VERSION, "commit": PIN, "tree": TREE}, "limits": {"build_seconds": 120, "program_seconds_each": 10, "combined_output_bytes_each": MAX_BYTES},
        "compiler_sha256": compiler_hash, "emitter_sha256": emitter_hash, "result_path": str(result_path), "inputs_before": before,
        "build": None, "cases": [], "inputs_after": None, "inputs_stable": False, "status": "FAIL_CLOSED"}

    with tempfile.TemporaryDirectory(prefix="source-span-named-arguments-", dir="/private/tmp") as temp:
        private = Path(temp)
        (private / "cache").mkdir()
        (private / "tmp").mkdir()
        env = {"PATH": "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin", "HOME": str(private), "LANG": "C.UTF-8", "LC_ALL": "C.UTF-8",
            "CRYSTAL_PATH": f"{ROOT / 'src'}:{pin_source / 'lib'}:{pin_source / 'src'}", "CRYSTAL_CACHE_DIR": str(private / "cache"),
            "TMPDIR": str(private / "tmp"), "SDKROOT": str(sdk_root), "DEVELOPER_DIR": str(developer_dir)}
        binary = private / "source_span_full_ast"
        report["build"], build_result = run(runner, [str(crystal), "build", str(emitter), "-o", str(binary)], env, 120, "compile full-AST emitter")
        if build_result is not None and build_result.returncode == 0 and binary.is_file():
            for case in cases:
                source_path = ROOT / case["source_rel"]
                step, result = run(runner, [str(binary), str(source_path)], env, 10, f"emit {case['name']}")
                pin_data = case["fixture"]["pin"]
                entry = {"name": case["name"], "source": str(case["source_rel"]), "fixture": str((FIXTURES / f"{case['name'].removesuffix('_positional_control')}.json")),
                    "source_sha256": case["fixture"]["source_sha256"], "expected_node_count": pin_data["node_count"], "process": step, "whole_ast_equal": False}
                try:
                    require(result is not None and result.returncode == 0 and step["status"] == "PASS", f"{case['name']}: emitter process failed")
                    emitted = json.loads(result.stdout)
                    ast = emitted["ast"]
                    require(emitted.get("schema") == 1 and emitted.get("profile") == "source-span-full-file-pin-ast-v1", f"{case['name']}: output profile mismatch")
                    require(emitted.get("source_sha256") == case["fixture"]["source_sha256"] and emitted.get("source_bytes") == len(case["source"]), f"{case['name']}: emitted source identity mismatch")
                    require(emitted.get("root_kind") == pin_data.get("root_kind", ast["kind"]), f"{case['name']}: emitted root kind mismatch")
                    require(emitted.get("pin", {}).get("commit") == PIN and emitted.get("pin", {}).get("tree") == TREE and emitted.get("pin", {}).get("parse_mode") == "Normal" and emitted.get("pin", {}).get("eof_checked") is True, f"{case['name']}: emitted Pin identity mismatch")
                    require(emitted.get("node_count") == len(walk(ast, case["name"])) == pin_data["node_count"], f"{case['name']}: node count mismatch")
                    entry["whole_ast_equal"] = ast == pin_data["ast"]
                    require(entry["whole_ast_equal"], f"{case['name']}: full AST differs from immutable capture")
                    if case["controls"]:
                        entry["controls"] = named_controls(case["controls"], ast, case["source"])
                    else:
                        calls = [node for node in walk(ast, case["name"]) if node["kind"] == "Crystal::Call"]
                        require(all(call["fields"].get("has_named_args") is False and not any(child["edge"].startswith("named_args[") for child in call["children"]) for call in calls), "positional control admitted named arguments")
                        entry["controls"] = {"positional_only_calls": len(calls), "named_argument_nodes": 0, "whole_old_fixture_ast_equal": True}
                except Exception as exc:
                    entry["failure"] = f"{type(exc).__name__}: {exc}"
                report["cases"].append(entry)

    try:
        after = [binding(path) for path in tracked]
        report["inputs_after"] = after
        report["inputs_stable"] = before == after
    except Exception as exc:
        report["inputs_after_error"] = f"{type(exc).__name__}: {exc}"
    passed = report["build"]["status"] == "PASS" and len(report["cases"]) == 6 and all(
        case["process"]["status"] == "PASS" and case["whole_ast_equal"] and "failure" not in case for case in report["cases"]
    ) and report["inputs_stable"] is True
    report["status"] = "PASS" if passed else "FAIL_CLOSED"
    payload = (json.dumps(report, sort_keys=True, indent=2) + "\n").encode("ascii")
    fd = os.open(result_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "wb") as stream:
        stream.write(payload)
        stream.flush()
        os.fsync(stream.fileno())
    print(json.dumps({"status": report["status"], "result": str(result_path), "bytes": len(payload), "sha256": digest(payload), "cases": len(report["cases"]), "inputs_stable": report["inputs_stable"]}, sort_keys=True))
    return 0 if passed else 1


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (CheckError, OSError, ValueError, KeyError, TypeError) as exc:
        raise SystemExit(str(exc))
