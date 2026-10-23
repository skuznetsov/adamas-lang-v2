"""Focused stdlib checks for the runner's fail-closed result and process policy."""
from __future__ import annotations

import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

import runner_support as support


class RunnerPolicyTests(unittest.TestCase):
    def test_frozen_corpus_count_matches_runner_preflight_gate(self):
        packet = Path(__file__).resolve().parent
        manifest = support.read_json(packet / "fixture-manifest.json")
        self.assertEqual(support.FIXTURE_COUNT, 328)
        self.assertEqual(len(support.validate_tool_inputs(manifest, packet)), 328)

    def result(self, outcomes):
        rows = [
            {"fixture": f"fixture-{index}", "outcome": outcome}
            for index, outcome in enumerate(outcomes)
        ]
        summary = {}
        for outcome in outcomes:
            summary[outcome] = summary.get(outcome, 0) + 1
        return {
            "schema": support.RESULT_SCHEMA,
            "results": rows,
            "summary": summary,
        }

    def test_only_ordered_all_match_results_return_success(self):
        result = self.result(["match", "match"])
        self.assertEqual(support.comparison_exit_code(0, result, ["fixture-0", "fixture-1"]), 0)

    def test_valid_difference_is_not_infrastructure_failure(self):
        result = self.result(["match", "incomparable"])
        self.assertEqual(support.comparison_exit_code(1, result, ["fixture-0", "fixture-1"]), 1)

    def test_comparison_status_cannot_hide_order_or_summary_changes(self):
        result = self.result(["match", "ast_shape_mismatch"])
        with self.assertRaises(support.RunnerError):
            support.comparison_exit_code(1, result, ["fixture-1", "fixture-0"])
        result["summary"] = {"match": 2}
        with self.assertRaises(support.RunnerError):
            support.comparison_exit_code(1, result, ["fixture-0", "fixture-1"])
        result = self.result(["invented_outcome"])
        with self.assertRaises(support.RunnerError):
            support.comparison_exit_code(1, result, ["fixture-0"])

    def test_child_environment_is_allowlisted_and_uses_private_directories(self):
        runtime = Path("/external/run/runtime")
        with patch.dict(os.environ, {"PATH": "/untrusted", "CRYSTAL_EXTRA": "ignored"}, clear=True):
            env = support.child_env(runtime, "/repo/src:/pin/src:/pin/lib")
        self.assertEqual(env["PATH"], support.CHILD_PATH)
        self.assertEqual(env["CRYSTAL_PATH"], "/repo/src:/pin/src:/pin/lib")
        self.assertNotIn("CRYSTAL_EXTRA", env)
        self.assertEqual(env["HOME"], str(runtime / "home"))
        self.assertEqual(env["TMPDIR"], str(runtime / "tmp"))
        self.assertEqual(env["CRYSTAL_CACHE_DIR"], str(runtime / "cache"))
        self.assertEqual(set(env), {
            "PATH", "LANG", "LC_ALL", "HOME", "TMPDIR", "TMP", "TEMP",
            "CRYSTAL_CACHE_DIR", "XDG_CACHE_HOME", "CRYSTAL_WORKERS", "CRYSTAL_PATH",
        })

    def test_failed_stage_is_recorded_before_it_raises(self):
        with tempfile.TemporaryDirectory() as temporary:
            run_root = Path(temporary)
            receipt = {"stages": []}
            with self.assertRaises(support.RunnerError):
                support.run_stage(
                    "expected-failure",
                    [sys.executable, "-I", "-B", "-S", "-c", "print('partial'); raise SystemExit(7)"],
                    cwd=run_root,
                    env={"PATH": support.CHILD_PATH, "LANG": "C", "LC_ALL": "C"},
                    run_root=run_root,
                    receipt=receipt,
                    timeout=10,
                )
            self.assertEqual(len(receipt["stages"]), 1)
            stage = receipt["stages"][0]
            self.assertEqual(stage["returncode"], 7)
            self.assertFalse(stage["timed_out"])
            self.assertEqual((run_root / "expected-failure.stdout.log").read_text(), "partial\n")

    def test_snapshot_resolves_installed_git_and_lsof_symlinks(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo = root / "repo"
            packet = repo / "tools/oracle/whole_ast_differential"
            packet.mkdir(parents=True)
            (repo / "src").mkdir()
            (repo / "bin").mkdir()

            runner = repo / "scripts/run_whole_ast_differential.py"
            runner.parent.mkdir()
            runner.write_text("runner\n")
            oracle_manifest = repo / "tools/oracle/oracle-manifest.json"
            oracle_manifest.parent.mkdir(parents=True, exist_ok=True)
            oracle_manifest.write_text("{}\n")
            prepare_oracle = repo / "scripts/prepare_oracle.py"
            prepare_oracle.write_text("prepare\n")
            required_packet_files = (
                "runner_support.py", "pin_normalized_ast_probe.cr",
                "candidate_normalized_ast_probe.cr", "compare_normalized_ast.py",
                "test_compare_normalized_ast.py", "test_runner_policy.py", "contract.md",
            )
            for name in required_packet_files:
                (packet / name).write_text(name + "\n")

            fixture_rows = []
            for index in range(support.FIXTURE_COUNT):
                relative = f"fixtures/{index:02}.cr"
                fixture = packet / relative
                fixture.parent.mkdir(exist_ok=True)
                raw = f"fixture {index}\n".encode()
                fixture.write_bytes(raw)
                fixture_rows.append({
                    "id": f"fixture-{index}", "path": relative,
                    "bytes": len(raw), "sha256": support.sha256_bytes(raw),
                    "comparison_role": "common_control",
                })
            manifest_path = packet / "fixture-manifest.json"
            manifest_path.write_text(json.dumps({
                "status": "FROZEN_FIXTURE_CORPUS", "fixtures": fixture_rows,
            }))

            fixture_rows[0]["comparison_role"] = {}
            with self.assertRaises(support.RunnerError):
                support.validate_tool_inputs({
                    "status": "FROZEN_FIXTURE_CORPUS", "fixtures": fixture_rows,
                }, packet)
            fixture_rows[0]["comparison_role"] = "common_control"

            crystal = root / "crystal"
            python = root / "python"
            crystal.write_text("crystal\n")
            python.write_text("python\n")
            pin_source = root / "pin"
            for relative in support.PIN_SOURCE_FILES:
                source = pin_source / relative
                source.parent.mkdir(parents=True, exist_ok=True)
                source.write_text(relative + "\n")

            tools = root / "installed-tools"
            tools.mkdir()
            git_target = tools / "git"
            lsof_target = tools / "lsof"
            for target in (git_target, lsof_target):
                target.write_text("#!/bin/sh\nexit 1\n")
                target.chmod(0o755)
            git_link = root / "git"
            lsof_link = root / "lsof"
            git_link.symlink_to(git_target)
            lsof_link.symlink_to(lsof_target)
            with self.assertRaises(support.RunnerError):
                support.canonical_file(git_link, "git")

            def installed_tool(name):
                return str(git_link if name == "git" else lsof_link)

            with patch.object(support.shutil, "which", side_effect=installed_tool):
                snapshot = support.snapshot_inputs(
                    repo_root=repo, packet=packet, runner=runner,
                    manifest_path=manifest_path, oracle_manifest=oracle_manifest,
                    prepare_oracle=prepare_oracle, crystal=crystal,
                    pin_source=pin_source, python=python,
                )

            tool_hashes = snapshot["tool_input_sha256"]
            self.assertEqual(tool_hashes["git_executable"], support.sha256_file(git_target))
            self.assertEqual(tool_hashes["lsof_executable"], support.sha256_file(lsof_target))
            self.assertIsNone(snapshot["observed_git_head"])


if __name__ == "__main__":
    unittest.main()
