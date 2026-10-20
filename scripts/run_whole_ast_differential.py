#!/usr/bin/env python3
"""Build fresh Pin/candidate probes and compare their whole-root ASTs."""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import shutil
import sys
from typing import Any


ROOT = Path(__file__).resolve().parents[1]
PACKET = ROOT / "tools/oracle/whole_ast_differential"
ORACLE_MANIFEST = ROOT / "tools/oracle/oracle-manifest.json"
PREPARE_ORACLE = ROOT / "scripts/prepare_oracle.py"
VERSION = "1.21.1"

sys.path.insert(0, str(PACKET))
import runner_support as support


def _python_test_code(packet: Path) -> str:
    return (
        "import sys,unittest; "
        f"sys.path.insert(0,{str(packet)!r}); "
        f"suite=unittest.defaultTestLoader.discover({str(packet)!r}, "
        "pattern='test_*.py', "
        f"top_level_dir={str(packet)!r}); "
        "result=unittest.TextTestRunner(verbosity=2).run(suite); "
        "raise SystemExit(0 if result.wasSuccessful() else 1)"
    )


def _verify_pin_authority(
    oracle_manifest: dict[str, Any], fixture_manifest: dict[str, Any],
    crystal: Path, pin_source: Path,
) -> dict[str, Any]:
    oracle = oracle_manifest.get("oracle")
    authority = fixture_manifest.get("pin_authority")
    if type(oracle) is not dict or type(authority) is not dict:
        raise support.RunnerError("Pin authority metadata is missing")
    declared = {
        "version": oracle.get("version"),
        "commit": oracle.get("commit"),
        "tree": oracle.get("tree"),
    }
    if declared != {
        "version": VERSION,
        "commit": "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef",
        "tree": "730a7bb495489de56f9d9681e2f6fbcf86d64794",
    }:
        raise support.RunnerError("oracle manifest does not declare the reviewed Pin")
    if authority.get("crystal_version") != VERSION:
        raise support.RunnerError("fixture manifest Pin version differs from the runner")
    observed_binary = support.sha256_file(crystal)
    if observed_binary != authority.get("crystal_sha256"):
        raise support.RunnerError("observed Pin binary hash differs from the frozen fixture authority")
    observed_sources = {
        relative: support.sha256_file(pin_source / relative)
        for relative in support.PIN_SOURCE_FILES
    }
    expected_sources = {
        "src/compiler/crystal/syntax/parser.cr": authority.get("parser_source_sha256"),
        "src/compiler/crystal/syntax/lexer.cr": authority.get("lexer_source_sha256"),
        "src/compiler/crystal/syntax/ast.cr": authority.get("ast_source_sha256"),
    }
    if observed_sources != expected_sources:
        raise support.RunnerError("observed Pin parser/lexer/AST source hashes differ from the fixture authority")
    return {
        "declared_manifest_identity": declared,
        "observed_binary_sha256": observed_binary,
        "observed_source_sha256": observed_sources,
        "identity_note": "declared commit/tree are manifest claims; binary/source hashes are local observations",
    }


def _parse_version(stdout_path: Path) -> None:
    text = stdout_path.read_text(encoding="utf-8", errors="replace")
    if not re.search(r"(?m)^Crystal 1\.21\.1(?:\s|$)", text):
        raise support.RunnerError("--crystal did not report the pinned Crystal 1.21.1 version")


def run(args: argparse.Namespace) -> tuple[int, Path]:
    if os.name != "posix":
        raise support.RunnerError("the differential runner requires POSIX process groups")
    crystal = support.canonical_file(args.crystal, "--crystal")
    python = support.canonical_file(Path(sys.executable), "Python", allow_symlink=True)
    pin_source = support.crystal_source_root(crystal)
    temp_root, run_root, runtime = support.private_run_root(args.temp_root, ROOT)

    receipt: dict[str, Any] = {
        "schema": "whole-ast-differential-run/v1",
        "status": "running",
        "repo_root": str(ROOT),
        "run_directory": str(run_root),
        "temp_root": str(temp_root),
        "runtime_root": "runtime",
        "stages": [],
    }
    before: dict[str, Any] | None = None
    comparison_status: str | None = None
    final_code = 2
    failure: str | None = None

    try:
        before = support.snapshot_inputs(
            repo_root=ROOT, packet=PACKET, runner=Path(__file__).resolve(),
            manifest_path=PACKET / "fixture-manifest.json",
            oracle_manifest=ORACLE_MANIFEST, prepare_oracle=PREPARE_ORACLE,
            crystal=crystal, pin_source=pin_source, python=python,
        )
        fixture_manifest = support.read_json(PACKET / "fixture-manifest.json")
        oracle_manifest = support.read_json(ORACLE_MANIFEST)
        pin_observation = _verify_pin_authority(
            oracle_manifest, fixture_manifest, crystal, pin_source,
        )
        receipt["pin_authority"] = pin_observation
        receipt["inputs_before"] = before

        path_value = support.CHILD_PATH
        pin_env = support.child_env(runtime, f"{pin_source / 'src'}:{pin_source / 'lib'}", path_value)
        candidate_env = support.child_env(
            runtime, f"{ROOT / 'src'}:{pin_source / 'src'}:{pin_source / 'lib'}", path_value,
        )
        python_env = support.child_env(runtime, None, path_value)

        selftest = [
            str(python), "-I", "-B", "-S", "-c", _python_test_code(PACKET),
        ]
        support.run_stage(
            "python-selftests", selftest, cwd=ROOT, env=python_env,
            run_root=run_root, receipt=receipt, timeout=120,
        )
        version_stage = support.run_stage(
            "pin-version", [str(crystal), "--version"], cwd=pin_source,
            env=pin_env, run_root=run_root, receipt=receipt, timeout=30,
        )
        _parse_version(run_root / version_stage["stdout"]["path"])

        support.run_stage(
            "format-check", [str(crystal), "tool", "format", "--check",
                             str(PACKET / "pin_normalized_ast_probe.cr"),
                             str(PACKET / "candidate_normalized_ast_probe.cr")],
            cwd=ROOT, env=candidate_env, run_root=run_root, receipt=receipt,
        )

        pin_binary = runtime / "out/pin_normalized_ast_probe"
        candidate_binary = runtime / "out/candidate_normalized_ast_probe"
        support.run_stage(
            "pin-build", [str(crystal), "build", str(PACKET / "pin_normalized_ast_probe.cr"),
                          "-o", str(pin_binary)],
            cwd=ROOT, env=pin_env, run_root=run_root, receipt=receipt,
        )
        support.run_stage(
            "candidate-build", [str(crystal), "build", str(PACKET / "candidate_normalized_ast_probe.cr"),
                                "-o", str(candidate_binary)],
            cwd=ROOT, env=candidate_env, run_root=run_root, receipt=receipt,
        )
        receipt["built_probe_sha256"] = {
            "pin": support.sha256_file(pin_binary),
            "candidate": support.sha256_file(candidate_binary),
        }

        manifest = PACKET / "fixture-manifest.json"
        probe_args = [str(manifest), str(PACKET)]
        pin_stage = support.run_stage(
            "pin-run", [str(pin_binary), *probe_args], cwd=ROOT, env=pin_env,
            run_root=run_root, receipt=receipt,
        )
        candidate_stage = support.run_stage(
            "candidate-run", [str(candidate_binary), *probe_args], cwd=ROOT, env=candidate_env,
            run_root=run_root, receipt=receipt,
        )
        pin_records = run_root / pin_stage["stdout"]["path"]
        candidate_records = run_root / candidate_stage["stdout"]["path"]
        compare_stage = support.run_stage(
            "offline-compare",
            [str(python), "-I", "-B", "-S", str(PACKET / "compare_normalized_ast.py"),
             "--manifest", str(manifest), "--fixture-root", str(PACKET),
             "--pin-records", str(pin_records), "--candidate-records", str(candidate_records)],
            cwd=ROOT, env=python_env, run_root=run_root, receipt=receipt,
            timeout=120, allowed_returncodes=(0, 1, 2),
        )
        if compare_stage["returncode"] == 2:
            raise support.RunnerError("offline comparator reported an infrastructure error")
        comparison = support.read_json(run_root / compare_stage["stdout"]["path"])
        rows = fixture_manifest["fixtures"]
        final_code = support.comparison_exit_code(
            compare_stage["returncode"], comparison, [row["id"] for row in rows],
        )
        comparison_status = "match" if final_code == 0 else "different"
        receipt["comparison"] = comparison
    except (support.RunnerError, OSError, ValueError, KeyError, TypeError) as error:
        failure = str(error)
        final_code = 2

    if before is not None:
        try:
            after = support.snapshot_inputs(
                repo_root=ROOT, packet=PACKET, runner=Path(__file__).resolve(),
                manifest_path=PACKET / "fixture-manifest.json",
                oracle_manifest=ORACLE_MANIFEST, prepare_oracle=PREPARE_ORACLE,
                crystal=crystal, pin_source=pin_source, python=python,
            )
            receipt["inputs_after"] = after
            receipt["inputs_stable"] = before == after
            if not receipt["inputs_stable"]:
                failure = failure or "declared inputs changed during the run"
                final_code = 2
        except (support.RunnerError, OSError, ValueError) as error:
            failure = failure or f"could not capture post-run inputs: {error}"
            final_code = 2

    try:
        receipt["runtime_before_cleanup"] = support.runtime_inventory(runtime)
        receipt["open_file_guard"] = support.guard_runtime_open_files(runtime, run_root, support.canonical_file(
            Path(shutil.which("lsof") or ""), "lsof", allow_symlink=True,
        ))
        receipt["runtime_cleanup"] = support.remove_runtime(runtime, run_root, temp_root)
    except (support.RunnerError, OSError) as error:
        receipt["runtime_cleanup"] = {"removed": False, "error": str(error)}
        failure = failure or str(error)
        final_code = 2

    receipt["status"] = comparison_status if final_code in (0, 1) else "infrastructure_error"
    receipt["exit_code"] = final_code
    if failure:
        receipt["failure"] = failure
    support.write_receipt(run_root / "receipt.json", receipt)
    return final_code, run_root


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--crystal", type=Path, required=True, help="built pinned Crystal binary")
    parser.add_argument("--temp-root", type=Path, required=True, help="existing external directory owned by the current user")
    args = parser.parse_args(argv)
    try:
        code, run_root = run(args)
    except support.RunnerError as error:
        print(f"whole AST differential infrastructure error: {error}", file=sys.stderr)
        return 2
    receipt_path = run_root / "receipt.json"
    print(json.dumps({"exit_code": code, "run_directory": str(run_root), "receipt": str(receipt_path)}, sort_keys=True))
    return code


if __name__ == "__main__":
    raise SystemExit(main())
