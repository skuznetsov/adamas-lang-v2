#!/usr/bin/env python3
"""Focused controls for relocated source-closure oracle cache paths."""

from __future__ import annotations

import importlib
import os
from pathlib import Path
import sys
import subprocess
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools/candidate"))
sys.path.insert(0, str(ROOT / "scripts"))
harness = importlib.import_module("compare_source_closure")
oracle_setup = importlib.import_module("prepare_oracle")


class RelocatedOracleCacheTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory(prefix="adamas-relocated-oracle-")
        self.root = Path(self.temp.name).resolve(strict=True)
        self.oracle = {"commit": harness.PIN, "tree": harness.PIN_TREE}
        self.repo_number = 0

    def tearDown(self) -> None:
        self.temp.cleanup()

    def make_cache(self, path: Path, *, oracle_name: str = "oracle") -> tuple[Path, Path, Path]:
        pin_root = path / oracle_name / f"crystal-{harness.PIN}" / "source"
        (pin_root / ".build").mkdir(parents=True)
        (pin_root / ".build" / "crystal").write_bytes(b"synthetic pinned compiler")
        (pin_root / "src").mkdir()
        (pin_root / "lib").mkdir()
        return pin_root / ".build" / "crystal", pin_root / "src", pin_root / "lib"

    def make_repo(self, *, relocated: bool) -> tuple[Path, Path]:
        number = self.repo_number
        self.repo_number += 1
        repo = self.root / f"{'relocated' if relocated else 'ordinary'}-repo-{number}"
        repo.mkdir()
        cache = self.root / f"{'relocated' if relocated else 'ordinary'}-cache-{number}"
        self.make_cache(cache)
        if relocated:
            (repo / ".cache").symlink_to(cache, target_is_directory=True)
        else:
            (repo / ".cache").mkdir()
            for child in cache.iterdir():
                child.rename(repo / ".cache" / child.name)
            cache.rmdir()
            cache = repo / ".cache"
        return repo, cache

    def test_ordinary_cache_is_accepted(self) -> None:
        repo, cache = self.make_repo(relocated=False)
        paths = harness._pinned_paths(repo, self.oracle)
        self.assertEqual(paths, (
            cache / "oracle" / f"crystal-{harness.PIN}" / "source" / ".build" / "crystal",
            cache / "oracle" / f"crystal-{harness.PIN}" / "source" / "src",
            cache / "oracle" / f"crystal-{harness.PIN}" / "source" / "lib",
        ))

    def test_dangling_or_looping_cache_link_is_refused(self) -> None:
        for kind in ("dangling", "loop"):
            with self.subTest(kind=kind):
                repo = self.root / f"{kind}-cache-link"
                repo.mkdir()
                cache_link = repo / ".cache"
                if kind == "dangling":
                    cache_link.symlink_to(self.root / "missing-cache", target_is_directory=True)
                else:
                    cache_link.symlink_to(".cache", target_is_directory=True)
                with self.assertRaisesRegex(harness.ClosureError, "cache root cannot be resolved"):
                    harness._pinned_paths(repo, self.oracle)

    def test_relocated_cache_is_accepted_and_pinned_physically(self) -> None:
        repo, cache = self.make_repo(relocated=True)
        paths = harness._pinned_paths(repo, self.oracle)
        self.assertEqual(paths[0], cache / "oracle" / f"crystal-{harness.PIN}" / "source" / ".build" / "crystal")
        self.assertNotIn(repo, paths[0].parents)

        replacement = self.root / "replacement-cache"
        self.make_cache(replacement)
        (repo / ".cache").unlink()
        (repo / ".cache").symlink_to(replacement, target_is_directory=True)
        self.assertEqual(paths[0].read_bytes(), b"synthetic pinned compiler")
        with self.assertRaisesRegex(harness.ClosureError, "cache root changed"):
            harness._verify_pinned_paths_unchanged(repo, self.oracle, paths)

    def test_symlinks_below_the_cache_boundary_are_refused(self) -> None:
        for relative in (
            Path("oracle"),
            Path("oracle") / f"crystal-{harness.PIN}" / "source" / ".build" / "crystal",
            Path("oracle") / f"crystal-{harness.PIN}" / "source" / "src",
            Path("oracle") / f"crystal-{harness.PIN}" / "source" / "lib",
        ):
            with self.subTest(relative=relative):
                repo, cache = self.make_repo(relocated=False)
                outside = self.root / f"outside-{relative.name}"
                if relative.name == "oracle":
                    (cache / "oracle").rename(cache / "oracle-target")
                    (cache / "oracle").symlink_to(cache / "oracle-target", target_is_directory=True)
                else:
                    target = cache / relative
                    if target.is_dir():
                        target.rmdir()
                        outside.mkdir()
                        target.symlink_to(outside, target_is_directory=True)
                    else:
                        target.unlink()
                        outside.write_bytes(b"aliased artifact")
                        target.symlink_to(outside)
                with self.assertRaisesRegex(harness.ClosureError, "symlink"):
                    harness._pinned_paths(repo, self.oracle)

    def test_changed_manifest_commit_or_tree_is_refused(self) -> None:
        repo, _ = self.make_repo(relocated=False)
        for field in ("commit", "tree"):
            changed = dict(self.oracle)
            changed[field] = "0" * len(changed[field])
            with self.subTest(field=field), self.assertRaisesRegex(harness.ClosureError, "manifest pin identity"):
                harness._pinned_paths(repo, changed)

    def test_baseline_private_root_uses_the_standard_tmpdir(self) -> None:
        repo, _ = self.make_repo(relocated=False)
        standard_tmp = self.root / "caller-tmp"
        standard_tmp.mkdir()
        manifest = {"manifest_sha256": "synthetic"}
        oracle_document = {
            "oracle": self.oracle,
            "toolchain": {
                "seed_crystal": "/synthetic/bin/crystal",
                "sdkroot": "/synthetic/sdk",
                "developer_dir": "/synthetic/developer",
            },
        }
        captured: dict[str, str] = {}

        def stop_after_private_root(command: list[str], *, cwd: Path, env: dict[str, str], timeout: int, label: str):
            captured.update(env)
            raise RuntimeError("test stopped after controlled temp allocation")

        output = repo / "baseline-output"
        fake_runner = SimpleNamespace(run_bounded=stop_after_private_root)
        with (
            patch.dict(os.environ, {"TMPDIR": str(standard_tmp)}),
            patch.object(tempfile, "tempdir", None),
            patch.dict(sys.modules, {"compare_native_slice": fake_runner}),
            patch.object(harness, "_require_legacy_runner_profile"),
            patch.object(harness, "_require_ready_profile"),
            patch.object(harness, "_load_json", side_effect=[manifest, oracle_document]),
            patch.object(harness, "validate_manifest_document"),
            patch.object(harness, "verify_current_inputs"),
            patch.object(harness, "_allowed_output_roots", return_value=[repo]),
            patch.object(harness, "_baseline_input_identity", return_value=[]),
            patch.object(harness, "_atomic_write"),
        ):
            with self.assertRaisesRegex(RuntimeError, "controlled temp allocation"):
                harness.run_baseline(repo / "manifest.json", output, repo)
        self.assertEqual(Path(captured["HOME"]).parent.parent, standard_tmp)

    def make_git_repo(self, name: str, *, ignored: bool, cache_is_symlink: bool) -> Path:
        repo = self.root / name
        repo.mkdir()
        subprocess.run(["git", "init", "-q"], cwd=repo, check=True)
        if ignored:
            (repo / ".gitignore").write_text("/.cache\n", encoding="utf-8")
        if cache_is_symlink:
            target = self.root / f"{name}-cache-target"
            target.mkdir()
            (repo / ".cache").symlink_to(target, target_is_directory=True)
        else:
            (repo / ".cache").mkdir()
        return repo

    def test_prepare_oracle_preserves_ignore_guard_for_both_cache_shapes(self) -> None:
        ordinary = self.make_git_repo("ordinary-git", ignored=True, cache_is_symlink=False)
        with patch.object(oracle_setup, "ROOT", ordinary):
            oracle_setup.ensure_cache_ignored()

        ignored_link = self.make_git_repo("ignored-link-git", ignored=True, cache_is_symlink=True)
        with patch.object(oracle_setup, "ROOT", ignored_link):
            oracle_setup.ensure_cache_ignored()

        unignored_link = self.make_git_repo("unignored-link-git", ignored=False, cache_is_symlink=True)
        with patch.object(oracle_setup, "ROOT", unignored_link):
            with self.assertRaisesRegex(oracle_setup.OracleError, "not ignored"):
                oracle_setup.ensure_cache_ignored()


if __name__ == "__main__":
    unittest.main(verbosity=2)
