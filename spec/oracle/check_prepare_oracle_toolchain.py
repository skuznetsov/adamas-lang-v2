#!/usr/bin/env python3
"""Regression checks for the pinned oracle's versioned LLVM linkage guard."""

from __future__ import annotations

import hashlib
import importlib.util
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
BOOTSTRAP_PATH = ROOT / "scripts/prepare_oracle.py"
CHECK_ORACLE_PATH = ROOT / "spec/oracle/check_oracle.py"


def import_bootstrap():
    spec = importlib.util.spec_from_file_location("prepare_oracle", BOOTSTRAP_PATH)
    if spec is None or spec.loader is None:
        raise RuntimeError("cannot import oracle bootstrap helpers")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


bootstrap = import_bootstrap()


def import_check_oracle():
    spec = importlib.util.spec_from_file_location("check_oracle", CHECK_ORACLE_PATH)
    if spec is None or spec.loader is None:
        raise RuntimeError("cannot import frozen oracle fixture runner")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


check_oracle = import_check_oracle()


class OracleToolchainTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory(prefix="oracle-toolchain-test-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.seed = self.root / "seed-crystal"
        self.seed.write_bytes(b"seed executable")
        self.llvm_config = self.root / "llvm-config"
        self.llvm_config.write_bytes(b"llvm config executable")
        self.sdkroot = self.root / "SDK"
        self.sdkroot.mkdir()
        self.developer_dir = self.root / "Developer"
        self.developer_dir.mkdir()

        self.canonical = self.root / "Cellar/llvm@22/22.1.8/lib/libLLVM.dylib"
        self.canonical.parent.mkdir(parents=True)
        self.library_bytes = b"pinned llvm dylib bytes"
        self.canonical.write_bytes(self.library_bytes)
        self.load_name = self.root / "opt/llvm@22/lib/libLLVM.dylib"
        self.load_name.parent.mkdir(parents=True)
        self.load_name.symlink_to(self.canonical)

        self.toolchain = {
            "os": "Darwin",
            "architecture": "arm64",
            "target": "aarch64-apple-darwin25.6.0",
            "sdkroot": str(self.sdkroot),
            "developer_dir": str(self.developer_dir),
            "seed_crystal": str(self.seed),
            "seed_sha256": hashlib.sha256(self.seed.read_bytes()).hexdigest(),
            "seed_version": "1.22.0",
            "crystal_library_path": str(self.canonical.parent),
            "llvm_config": str(self.llvm_config),
            "llvm_config_sha256": hashlib.sha256(self.llvm_config.read_bytes()).hexdigest(),
            "llvm_version": "22.1.8",
            "llvm_dylib_load_name": str(self.load_name),
            "llvm_dylib_canonical_path": str(self.canonical),
            "llvm_dylib_sha256": hashlib.sha256(self.library_bytes).hexdigest(),
        }

    def validate(self) -> None:
        def fake_capture(command, **_kwargs):
            if command[0] == str(self.seed):
                return "Crystal 1.22.0 (test)\nLLVM: 23.1.3\nDefault target: aarch64-apple-darwin25.6.0"
            if command[0] == str(self.llvm_config):
                return "22.1.8"
            raise AssertionError(f"unexpected toolchain command: {command}")

        with (
            patch.object(bootstrap.platform, "system", return_value="Darwin"),
            patch.object(bootstrap.platform, "machine", return_value="arm64"),
            patch.object(bootstrap, "run_capture", side_effect=fake_capture),
        ):
            bootstrap.validate_toolchain({"toolchain": self.toolchain})

    def test_rejects_versioned_load_name_resolving_to_another_cellar(self) -> None:
        other = self.root / "Cellar/llvm@22/22.2.0/lib/libLLVM.dylib"
        other.parent.mkdir(parents=True)
        other.write_bytes(self.library_bytes)
        self.load_name.unlink()
        self.load_name.symlink_to(other)

        with self.assertRaisesRegex(bootstrap.OracleError, "resolves to unexpected"):
            self.validate()

    def test_rejects_wrong_llvm_dylib_sha256(self) -> None:
        self.canonical.write_bytes(b"unexpected llvm dylib bytes")

        with self.assertRaisesRegex(bootstrap.OracleError, "LLVM dylib SHA-256"):
            self.validate()

    def test_validates_each_library_search_root_and_preserves_llvm_precedence(self) -> None:
        second_root = self.root / "homebrew-lib"
        second_root.mkdir()
        self.toolchain["crystal_library_path"] = f"{self.canonical.parent}:{second_root}"
        self.validate()

        source = self.root / "source"
        source.mkdir()
        stage = self.root / "stage"
        stage.mkdir()
        env = bootstrap.build_environment(
            {"toolchain": self.toolchain, "oracle": {"commit_date": "2026-09-26T11:44:26Z"}},
            stage,
            source,
        )
        self.assertEqual(env["CRYSTAL_LIBRARY_PATH"], f"{self.canonical.parent}:{second_root}")
        self.assertTrue(env["PATH"].startswith(f"{self.llvm_config.parent}:"))
        self.assertTrue(Path(env["HOME"]).is_dir())
        self.assertTrue(Path(env["TMPDIR"]).is_dir())
        self.assertTrue(Path(env["CRYSTAL_CACHE_DIR"]).is_dir())
        self.assertNotEqual(env["HOME"], str(stage))

    def test_compiler_identity_checks_load_entry_before_running_compiler(self) -> None:
        generic_output = (
            f"{self.root}/crystal:\n"
            "/opt/homebrew/opt/llvm/lib/libLLVM.dylib (compatibility version 1.0.0, current version 1.0.0)\n"
        )
        binary = self.root / "crystal"
        binary.write_bytes(b"compiler bytes")
        source = self.root / "source"
        source.mkdir()
        temp = self.root / "temporary"
        temp.mkdir()
        manifest = {
            "toolchain": self.toolchain,
            "oracle": {"commit_date": "2026-09-26T11:44:26Z"},
        }
        with patch.object(bootstrap, "run_capture", return_value=generic_output) as capture:
            with self.assertRaisesRegex(bootstrap.OracleError, "LLVM load entry"):
                bootstrap.compiler_identity(binary, source, temp, manifest)
        self.assertEqual(capture.call_count, 1)
        self.assertEqual(capture.call_args.args[0][:2], ["/usr/bin/otool", "-L"])

    def test_rejects_floating_generic_llvm_load_entry(self) -> None:
        output = (
            f"{self.root}/crystal:\n"
            "/opt/homebrew/opt/llvm/lib/libLLVM.dylib (compatibility version 1.0.0, current version 1.0.0)\n"
        )

        with self.assertRaisesRegex(bootstrap.OracleError, "LLVM load entry"):
            bootstrap.validate_llvm_load_entry(output, self.toolchain)

    def test_rejects_missing_llvm_load_entry(self) -> None:
        with self.assertRaisesRegex(bootstrap.OracleError, "LLVM load entry"):
            bootstrap.validate_llvm_load_entry(f"{self.root}/crystal:\n", self.toolchain)

    def test_rejects_additional_llvm_load_entry(self) -> None:
        output = (
            f"{self.root}/crystal:\n"
            f"{self.load_name} (compatibility version 1.0.0, current version 1.0.0)\n"
            "/opt/homebrew/opt/llvm/lib/libLLVM.23.dylib (compatibility version 1.0.0, current version 1.0.0)\n"
        )

        with self.assertRaisesRegex(bootstrap.OracleError, "LLVM load entry"):
            bootstrap.validate_llvm_load_entry(output, self.toolchain)

    def test_frozen_fixture_adapters_use_manifest_llvm_and_owned_home_tmp(self) -> None:
        run_dir = self.root / "frozen-fixture-run"
        run_dir.mkdir()
        fixture_path = self.root / "fixtures.jsonl"
        fixture_path.write_text("{}\n", encoding="utf-8")
        manifest = {
            "toolchain": self.toolchain,
            "limits": {"sampled_group_rss_bytes": 6 * 1024**3},
        }
        observed_envs: list[dict[str, str]] = []

        def capture_run(_command, **kwargs):
            observed_envs.append(dict(kwargs["env"]))
            return {"exit_code": 0}

        with (
            patch.object(bootstrap, "run_bounded", side_effect=capture_run),
            patch.object(check_oracle, "read_jsonl", return_value=[]),
        ):
            check_oracle.launch_adapter("lexer.cr", fixture_path, run_dir, manifest, bootstrap)

        self.assertEqual(len(observed_envs), 2)
        for env in observed_envs:
            self.assertTrue(env["PATH"].startswith(f"{self.llvm_config.parent}:"))
            self.assertNotIn("/opt/homebrew/opt/llvm/bin", env["PATH"])
            self.assertEqual(env["LLVM_CONFIG"], str(self.llvm_config))
            self.assertEqual(env["TMPDIR"], env["TMP"])
            self.assertEqual(env["TMPDIR"], env["TEMP"])
            self.assertTrue(Path(env["HOME"]).is_dir())
            self.assertTrue(Path(env["CRYSTAL_CACHE_DIR"]).is_dir())
            self.assertEqual(env["CRYSTAL_LIBRARY_PATH"], str(self.canonical.parent))


if __name__ == "__main__":
    unittest.main(verbosity=2)
