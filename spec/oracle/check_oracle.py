#!/usr/bin/env python3
"""Run pinned Crystal adapters and assert hand-written lexer/parser fixtures."""

from __future__ import annotations

import argparse
import base64
import hashlib
import importlib.util
import json
import os
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
PIN = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
CACHE = ROOT / ".cache/oracle" / f"crystal-{PIN}"
MANIFEST_PATH = ROOT / "tools/oracle/oracle-manifest.json"
BOOTSTRAP_PATH = ROOT / "scripts/prepare_oracle.py"
SOURCE_ROOT = CACHE / "source"
COMPILER = SOURCE_ROOT / ".build/crystal"


def import_bootstrap():
    spec = importlib.util.spec_from_file_location("prepare_oracle", BOOTSTRAP_PATH)
    if spec is None or spec.loader is None:
        raise RuntimeError("cannot import oracle bootstrap helpers")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def read_jsonl(path: Path) -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    for line_number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        if not line.strip():
            continue
        try:
            row = json.loads(line)
        except json.JSONDecodeError as exc:
            raise AssertionError(f"{path}:{line_number}: invalid JSON: {exc}") from exc
        if not isinstance(row, dict):
            raise AssertionError(f"{path}:{line_number}: fixture row must be an object")
        rows.append(row)
    return rows


def unique_by_id(rows: list[dict[str, Any]], label: str) -> dict[str, dict[str, Any]]:
    result: dict[str, dict[str, Any]] = {}
    for row in rows:
        row_id = row.get("id")
        if not isinstance(row_id, str) or not row_id:
            raise AssertionError(f"{label}: every row requires a non-empty string id")
        if row_id in result:
            raise AssertionError(f"{label}: duplicate id {row_id!r}")
        result[row_id] = row
    return result


def lexer_context(fixture: dict[str, Any]) -> dict[str, Any]:
    context = fixture.get("context", {})
    if not isinstance(context, dict):
        raise AssertionError(f"lexer fixture {fixture['id']}: context must be an object")
    return {
        "comments_enabled": context.get("comments_enabled", False),
        "count_whitespace": context.get("count_whitespace", False),
        "wants_symbol": context.get("wants_symbol", True),
        "slash_is_regex": context.get("slash_is_regex", True),
        "rewind_wants_symbol": fixture.get("rewind_wants_symbol", []),
    }


def parser_context(fixture: dict[str, Any]) -> dict[str, Any]:
    scopes = fixture.get("var_scopes", [[]])
    if not isinstance(scopes, list) or not all(isinstance(scope, list) for scope in scopes):
        raise AssertionError(f"parser fixture {fixture['id']}: var_scopes must be an array of arrays")
    copied = [[str(name) for name in scope] for scope in scopes]
    context = fixture.get("context", {})
    if not isinstance(context, dict):
        raise AssertionError(f"parser fixture {fixture['id']}: context must be an object")
    return {
        "filename": fixture["id"],
        "initial_var_scopes": copied,
        "capture_location": bool(context.get("capture_location", False)),
    }


def launch_adapter(
    adapter_name: str,
    fixtures_path: Path,
    run_dir: Path,
    manifest: dict[str, Any],
    bootstrap: Any,
) -> tuple[list[dict[str, Any]], dict[str, Any], str]:
    adapter = ROOT / "tools/oracle" / adapter_name
    cache_dir = run_dir / f"{adapter.stem}-cache"
    tmp_dir = run_dir / f"{adapter.stem}-tmp"
    home_dir = run_dir / f"{adapter.stem}-home"
    for directory in (cache_dir, tmp_dir, home_dir):
        directory.mkdir()
    toolchain = manifest["toolchain"]
    env = {
        "PATH": f"{Path(toolchain['llvm_config']).parent}:/opt/homebrew/bin:/usr/bin:/bin",
        "HOME": str(home_dir),
        "LC_ALL": "C",
        "SDKROOT": toolchain["sdkroot"],
        "DEVELOPER_DIR": toolchain["developer_dir"],
        "TMPDIR": str(tmp_dir),
        "TMP": str(tmp_dir),
        "TEMP": str(tmp_dir),
        "CRYSTAL_CACHE_DIR": str(cache_dir),
        "CRYSTAL_PATH": f"{SOURCE_ROOT / 'lib'}:{SOURCE_ROOT / 'src'}",
        "CRYSTAL_LIBRARY_PATH": toolchain["crystal_library_path"],
        "CRYSTAL": str(COMPILER),
        "LLVM_CONFIG": toolchain["llvm_config"],
    }
    compile_log_path = run_dir / f"{adapter.stem}-compile.log"
    executable_path = run_dir / adapter.stem
    log_path = run_dir / f"{adapter.stem}.jsonl"
    limits = {
        "wall_seconds": 300,
        "term_grace_seconds": 2,
        "log_bytes": 8 * 1024 * 1024,
        "tree_bytes": 1024**3,
        "sample_interval_seconds": 0.1,
        "sampled_group_rss_bytes": int(manifest["limits"]["sampled_group_rss_bytes"]),
    }
    fixture_payload = base64.b64encode(fixtures_path.read_bytes()).decode("ascii")
    compile_command = [str(COMPILER), "build", "--error-trace", str(adapter), "-o", str(executable_path)]
    compile_stats = bootstrap.run_bounded(
        compile_command,
        cwd=ROOT,
        env=env,
        log_path=compile_log_path,
        limits=limits,
        output_root=run_dir,
    )
    if compile_stats["exit_code"] != 0:
        tail = compile_log_path.read_text(encoding="utf-8", errors="replace")[-5000:]
        raise RuntimeError(f"{adapter_name} compile exited {compile_stats['exit_code']}:\n{tail}")
    command = [str(executable_path), fixture_payload]
    run_stats = bootstrap.run_bounded(
        command,
        cwd=ROOT,
        env=env,
        log_path=log_path,
        limits=limits,
        output_root=run_dir,
    )
    if run_stats["exit_code"] != 0:
        tail = log_path.read_text(encoding="utf-8", errors="replace")[-5000:]
        raise RuntimeError(f"{adapter_name} exited {run_stats['exit_code']}:\n{tail}")
    output = read_jsonl(log_path)
    return output, {"compile": compile_stats, "run": run_stats}, f"{' '.join(compile_command)} && {' '.join(command)}"


def compare_rows(
    label: str,
    fixtures: list[dict[str, Any]],
    expected_rows: list[dict[str, Any]],
    observed_rows: list[dict[str, Any]],
    context_for: Any,
) -> list[str]:
    failures: list[str] = []
    fixture_by_id = unique_by_id(fixtures, f"{label} fixtures")
    expected_by_id = unique_by_id(expected_rows, f"{label} expected")
    observed_by_id = unique_by_id(observed_rows, f"{label} output")
    if fixture_by_id.keys() != expected_by_id.keys():
        failures.append(f"{label}: fixture IDs differ from expected IDs")
    if fixture_by_id.keys() != observed_by_id.keys():
        failures.append(f"{label}: output IDs differ from fixture IDs")
    for fixture_id, fixture in fixture_by_id.items():
        if fixture_id not in observed_by_id or fixture_id not in expected_by_id:
            continue
        observed = observed_by_id[fixture_id]
        expected = expected_by_id[fixture_id]
        for key, value in (("schema", 1), ("pin", PIN), ("id", fixture_id)):
            if observed.get(key) != value:
                failures.append(f"{label}/{fixture_id}: protocol {key} expected {value!r}, got {observed.get(key)!r}")
        if observed.get("context") != context_for(fixture):
            failures.append(
                f"{label}/{fixture_id}: context mismatch expected {context_for(fixture)!r}, "
                f"got {observed.get('context')!r}"
            )
        expected_payload = {key: value for key, value in expected.items() if key != "id"}
        observed_payload = {key: value for key, value in observed.items() if key not in {"schema", "pin", "id", "context"}}
        if observed_payload != expected_payload:
            expected_keys = set(expected_payload)
            observed_keys = set(observed_payload)
            differing = sorted(expected_keys | observed_keys)
            first = next(
                (key for key in differing if expected_payload.get(key) != observed_payload.get(key)),
                "<shape>",
            )
            failures.append(
                f"{label}/{fixture_id}: {first} mismatch expected "
                f"{expected_payload.get(first)!r}, got {observed_payload.get(first)!r}"
            )
        actual_keys = set(observed)
        required_keys = {"schema", "pin", "id", "context"} | set(expected_payload)
        if actual_keys != required_keys:
            failures.append(f"{label}/{fixture_id}: output fields {sorted(actual_keys)} != {sorted(required_keys)}")
    return failures


def node(node_type: str, **fields: Any) -> dict[str, Any]:
    return {"node": node_type, **fields}


def assert_behavior(lexer: dict[str, dict[str, Any]], parser: dict[str, dict[str, Any]]) -> None:
    colon = lexer["colon_mode_same_byte"]
    assert colon["kinds"] == ["SYMBOL", "OP_COLON", "SYMBOL"], colon
    assert colon["values"] == ["name", None, "name"], colon
    assert len(set(colon["source_byte_start"])) == 1, colon
    mutable = lexer["mutable_token_capture"]
    assert mutable["values"] == ["alpha", None, "beta", None], mutable
    assert mutable["value_kinds"] == ["string", "nil", "string", "nil"], mutable
    expected_keywords = unique_by_id(
        read_jsonl(ROOT / "spec/oracle/expected/lexer.jsonl"), "lexer expected"
    )["keyword_inventory"]["keywords"]
    assert lexer["keyword_inventory"]["keywords"] == expected_keywords
    assert lexer["keyword_inventory"]["keyword_value_kinds"] == ["keyword"] * len(expected_keywords)
    boundary = lexer["value_kind_boundaries"]
    assert list(zip(boundary["values"], boundary["value_kinds"]))[:2] == [("as?", "keyword"), ("x", "string")]
    assert list(zip(boundary["values"], boundary["value_kinds"]))[3:5] == [("nil?", "string"), ("x", "string")]
    assert lexer["token_start_branches"]["token_starts"] == [[0, 0], [3, 3]]

    operator_regex = parser["operator_then_regex"]["ast"]
    assert operator_regex == node(
        "Call",
        obj=node("NumberLiteral", value="1", kind="i32"),
        name="+",
        args=[node("RegexLiteral", value=node("StringLiteral", value="foo"))],
    ), operator_regex
    assert parser["division_spaced"]["ast"]["obj"]["kind"] == "i32"
    assert parser["division_spaced"]["ast"]["args"][0]["kind"] == "i32"
    for row_id in ("local_then_space_slash", "local_then_unspaced_slash"):
        final = parser[row_id]["ast"]["expressions"][1]
        assert final["obj"] == node("Var", name="a") and final["args"] == [node("Call", name="b")], final
    assert parser["type_declaration_colon"]["ast"] == node(
        "TypeDeclaration", var=node("Var", name="name"), declared_type=node("Path", names=["Type"])
    )
    assert parser["multibyte_ast_end"]["location"] == {
        "start": [1, 1], "end": [1, 4], "byte_start": 0, "byte_end_exclusive": 5
    }
    assert parser["multibyte_before_error"]["diagnostic"] == {
        "kind": "Crystal::SyntaxException",
        "message": 'unexpected token: ")"',
        "line": 1,
        "column": 5,
        "byte_offset": 5,
    }
    assert parser["crlf_eof_error"]["diagnostic"] == {
        "kind": "Crystal::SyntaxException",
        "message": "unexpected token: EOF",
        "line": 2,
        "column": 1,
        "byte_offset": 13,
    }
    assert parser["fresh_scope_after_assignment"]["ast"] == node("Call", name="a")
    assert parser["empty_source"]["ast"] == node("Nop")
    assert parser["paren_expressions_normalized"]["ast"] == node(
        "Expressions", expressions=[node("Call", name="foo"), node("Call", name="bar")]
    )
    assert parser["unsupported_array_projection"]["status"] == "unsupported_projection"
    for row_id in (
        "unsupported_call_block_projection",
        "unsupported_named_arguments_projection",
        "unsupported_regex_options_projection",
        "unsupported_global_path_projection",
        "unsupported_begin_wrapper_projection",
    ):
        assert parser[row_id]["status"] == "unsupported_projection", parser[row_id]
    assert parser["invalid_utf8"]["status"] == "rejected"


def check_limits(manifest: dict[str, Any], run_dir: Path, bootstrap: Any) -> dict[str, Any]:
    probes = run_dir / "resource-probes"
    probes.mkdir()
    python = sys.executable
    base = {
        "wall_seconds": 5,
        "term_grace_seconds": 0.25,
        "log_bytes": 2 * 1024 * 1024,
        "tree_bytes": 1024**3,
        "sample_interval_seconds": 0.05,
        "sampled_group_rss_bytes": 6 * 1024**3,
    }
    env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "LC_ALL": "C"}
    results: dict[str, Any] = {}

    def expect_stop(name: str, code: str, limits: dict[str, Any], output_root: Path | None = None) -> dict[str, Any]:
        log = probes / f"{name}.log"
        try:
            stats = bootstrap.run_bounded(
                [python, "-c", code],
                cwd=probes,
                env=env,
                log_path=log,
                limits=limits,
                output_root=output_root,
            )
        except bootstrap.ResourceLimitExceeded as exc:
            if exc.reason != name:
                raise AssertionError(f"{name}: expected stop reason {name}, got {exc.reason}: {exc.stats}")
            remaining = bootstrap.group_pids(exc.stats["pgid"])
            if remaining:
                raise AssertionError(f"{name}: owned process group remains after cleanup: {remaining}")
            return exc.stats
        raise AssertionError(f"{name}: expected the bounded runner to stop, completed with {stats}")

    def expect_kill_after_probe_failure() -> dict[str, Any]:
        ready = probes / "term-ignoring-child.ready"
        process = subprocess.Popen(
            [
                python,
                "-c",
                "import pathlib,signal,time; signal.signal(signal.SIGTERM,signal.SIG_IGN); "
                f"pathlib.Path({str(ready)!r}).write_text('ready'); time.sleep(30)",
            ],
            cwd=probes,
            env=env,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        deadline = time.monotonic() + 3.0
        while time.monotonic() < deadline and not ready.exists() and process.poll() is None:
            time.sleep(0.01)
        if not ready.exists():
            bootstrap.terminate_group(process, 0.1)
            raise AssertionError("ps_failure_cleanup: TERM-ignoring child did not become ready")

        original_group_pids = bootstrap.group_pids
        injected = False

        def fail_one_group_observation(pgid: int) -> list[int]:
            nonlocal injected
            if pgid == process.pid and not injected:
                injected = True
                raise bootstrap.OracleError("injected metadata-only ps failure")
            return original_group_pids(pgid)

        bootstrap.group_pids = fail_one_group_observation
        termination_error: Exception | None = None
        try:
            fallback_used = bootstrap.terminate_group(process, 0.2)
        except Exception as exc:
            termination_error = exc
            fallback_used = False
        finally:
            bootstrap.group_pids = original_group_pids
            if process.poll() is None:
                try:
                    bootstrap.signal_owned_group(process.pid, signal.SIGKILL)
                    process.wait(timeout=2.0)
                except Exception:
                    pass
        if termination_error is not None:
            raise AssertionError(f"ps_failure_cleanup: termination failed: {termination_error}") from termination_error
        if not injected:
            raise AssertionError("ps_failure_cleanup: injected ps failure was not observed")
        if process.poll() is None:
            raise AssertionError("ps_failure_cleanup: TERM-ignoring child survived the KILL attempt")
        remaining = original_group_pids(process.pid)
        if remaining:
            raise AssertionError(f"ps_failure_cleanup: owned process group remains: {remaining}")
        return {
            "injected_ps_failure": True,
            "term_ignored": True,
            "sigkill_cleanup": "verified_empty_group",
            "termination_fallback": fallback_used,
        }

    results["ps_failure_cleanup"] = expect_kill_after_probe_failure()

    wall_code = (
        "import subprocess,sys,time,signal; "
        "signal.signal(signal.SIGTERM, signal.SIG_IGN); "
        "subprocess.Popen([sys.executable,'-c',"
        "'import signal,time; signal.signal(signal.SIGTERM,signal.SIG_IGN); time.sleep(20)']); "
        "time.sleep(20)"
    )
    results["wall_seconds"] = expect_stop(
        "wall_seconds", wall_code, {**base, "wall_seconds": 0.6}
    )
    remaining = bootstrap.group_pids(results["wall_seconds"]["pgid"])
    if remaining:
        raise AssertionError(f"wall_seconds: owned process group remains after cleanup: {remaining}")

    log_code = "import os,time; chunk=b'x'*65536; exec('while True:\\n os.write(1,chunk)')"
    results["log_bytes"] = expect_stop("log_bytes", log_code, {**base, "log_bytes": 4096})
    if (probes / "log_bytes.log").stat().st_size != 4096:
        raise AssertionError("log_bytes: capped output file exceeded the exact declared cap")

    output_dir = probes / "tree-output"
    output_dir.mkdir()
    output_code = (
        f"from pathlib import Path; import time; "
        f"Path({str(output_dir)!r}).joinpath('payload').write_bytes(b'x'*1048576); time.sleep(5)"
    )
    results["tree_bytes"] = expect_stop(
        "tree_bytes",
        output_code,
        {**base, "wall_seconds": 3, "tree_bytes": 128 * 1024},
        output_root=output_dir,
    )

    rss_code = (
        "import time; b=bytearray(128*1024*1024); "
        "[b.__setitem__(i,1) for i in range(0,len(b),4096)]; time.sleep(5)"
    )
    results["sampled_group_rss_bytes"] = expect_stop(
        "sampled_group_rss_bytes",
        rss_code,
        {**base, "sampled_group_rss_bytes": 32 * 1024 * 1024},
    )
    for name, stats in results.items():
        if name == "ps_failure_cleanup":
            continue
        if stats.get("stop_reason") != name:
            raise AssertionError(f"{name}: resource observation lacks matching stop reason: {stats}")
    return results


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, default=MANIFEST_PATH)
    parser.add_argument("--resource-probes", action="store_true")
    args = parser.parse_args()
    bootstrap = import_bootstrap()
    manifest_path = args.manifest.resolve()
    run_dir: Path | None = None
    report: dict[str, Any] = {"schema": 1, "pin": PIN, "passed": False}
    try:
        manifest = bootstrap.read_manifest(manifest_path)
        bootstrap.ensure_cache_ignored()
        bootstrap.validate_toolchain(manifest)
        build = bootstrap.validate_install(manifest_path, manifest)
        run_dir = Path(tempfile.mkdtemp(prefix="check-", dir=CACHE))
        lexer_fixtures_path = ROOT / "spec/oracle/fixtures/lexer.jsonl"
        parser_fixtures_path = ROOT / "spec/oracle/fixtures/parser.jsonl"
        lexer_expected_path = ROOT / "spec/oracle/expected/lexer.jsonl"
        parser_expected_path = ROOT / "spec/oracle/expected/parser.jsonl"
        lexer_fixtures = read_jsonl(lexer_fixtures_path)
        parser_fixtures = read_jsonl(parser_fixtures_path)
        lexer_expected = read_jsonl(lexer_expected_path)
        parser_expected = read_jsonl(parser_expected_path)
        lexer_out, lexer_stats, lexer_command = launch_adapter(
            "lexer.cr", lexer_fixtures_path, run_dir, manifest, bootstrap
        )
        parser_out, parser_stats, parser_command = launch_adapter(
            "parser.cr", parser_fixtures_path, run_dir, manifest, bootstrap
        )
        failures = compare_rows("lexer", lexer_fixtures, lexer_expected, lexer_out, lexer_context)
        failures.extend(compare_rows("parser", parser_fixtures, parser_expected, parser_out, parser_context))
        lexer_by_id = unique_by_id(lexer_out, "lexer output")
        parser_by_id = unique_by_id(parser_out, "parser output")
        if not failures:
            try:
                assert_behavior(lexer_by_id, parser_by_id)
            except (AssertionError, KeyError, IndexError, TypeError) as exc:
                failures.append(f"behavior assertion failed: {exc}")
        probes = check_limits(manifest, run_dir, bootstrap) if args.resource_probes and not failures else {}
        report.update(
            {
                "manifest_sha256": sha256(manifest_path),
                "source_tree_sha256": build["source_tree_sha256"],
                "compiler_sha256": build["compiler"]["sha256"],
                "archive_sha256": build["archive"]["sha256"],
                "commands": {"lexer": lexer_command, "parser": parser_command},
                "run_stats": {"lexer": lexer_stats, "parser": parser_stats},
                "fixtures": {
                    "lexer_count": len(lexer_fixtures),
                    "parser_count": len(parser_fixtures),
                    "lexer_sha256": sha256(lexer_fixtures_path),
                    "parser_sha256": sha256(parser_fixtures_path),
                    "expected_lexer_sha256": sha256(lexer_expected_path),
                    "expected_parser_sha256": sha256(parser_expected_path),
                },
                "tool_sha256": {
                    str(path.relative_to(ROOT)): sha256(path)
                    for path in (
                        BOOTSTRAP_PATH,
                        Path(__file__).resolve(),
                        ROOT / "tools/oracle/lexer.cr",
                        ROOT / "tools/oracle/parser.cr",
                    )
                },
                "resource_probes": probes,
                "failures": failures,
                "passed": not failures and (not args.resource_probes or bool(probes)),
            }
        )
        (run_dir / "oracle-check.json").write_text(json.dumps(report, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        print(json.dumps({"passed": report["passed"], "run_dir": str(run_dir), "failures": failures}, sort_keys=True))
        return 0 if report["passed"] else 1
    except Exception as exc:
        report["error"] = f"{type(exc).__name__}: {exc}"
        if run_dir:
            (run_dir / "oracle-check.json").write_text(json.dumps(report, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        print(json.dumps({"passed": False, "run_dir": str(run_dir) if run_dir else None, "error": report["error"]}, sort_keys=True), file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
