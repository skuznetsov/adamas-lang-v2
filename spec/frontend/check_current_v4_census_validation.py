#!/usr/bin/env python3
"""Focused synthetic controls for the current-v4 census boundary.

These controls exercise the receipt validator against a temporary Git repo.
Only the deep literal-require manifest replay is stubbed; receipt parsing,
derived paths, Git state, source inventory, byte bindings, caps, and current
input snapshots run through the production validator.
"""
from __future__ import annotations

import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import types
import unittest


REPO = Path(__file__).resolve().parents[2]
MODULE_PATH = REPO / "tools/candidate/current_v4_census_validation.py"
MANIFEST_FILES = (
    "source_closure_manifest.py",
    "_source_closure_manifest_types.py",
    "_source_closure_manifest_io.py",
    "_source_closure_manifest_metadata.py",
    "_source_closure_manifest_graph.py",
)
FIXED_REPO_FILES = (
    "tools/candidate/owner_static_method_gate.py",
    "tools/candidate/compare_native_slice.py",
    "tools/candidate/character_literal_gate_operations.py",
    "tools/candidate/current_v4_candidate_operations.py",
    "tools/candidate/current_v4_census_validation.py",
    "tools/candidate/compare_source_closure.py",
    "tools/oracle/oracle-manifest.json",
    "shard.yml",
)


def load_module():
    name = "_current_v4_census_validation_controls"
    spec = importlib.util.spec_from_file_location(name, MODULE_PATH)
    if spec is None or spec.loader is None:
        raise RuntimeError("cannot load census validator")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


V = load_module()


def sha(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def canonical(value) -> bytes:
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")


class CensusControls(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory(prefix="current-v4-census-controls-", dir="/private/tmp")
        cls.root = Path(cls.tmp.name)
        cls.repo = cls.root / "repo"
        cls.repo.mkdir()
        cls._build_repo()
        V.TMP_ROOT = cls.root / "packages"
        V.TMP_ROOT.mkdir()

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()
        for name in (
            "_adamas_current_v4_source_closure_manifest",
            "_adamas_source_closure_manifest_types",
            "_adamas_source_closure_manifest_io",
            "_adamas_source_closure_manifest_metadata",
            "_adamas_source_closure_manifest_graph",
        ):
            sys.modules.pop(name, None)

    @classmethod
    def _git_setup(cls, *args: str):
        subprocess.run([str(V.GIT), *args], cwd=cls.repo, check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)

    @classmethod
    def _build_repo(cls):
        subprocess.run([str(V.GIT), "init", "-q"], cwd=cls.repo, check=True)
        source_files = {
            "src/adamas_v2.cr": b"require \"adamas_v2/a\"\n",
            "src/adamas_v2/a.cr": b"module AdamasV2\nend\n",
        }
        for relative, raw in source_files.items():
            path = cls.repo / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(raw)
        for relative in FIXED_REPO_FILES:
            path = cls.repo / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b"synthetic fixed input\n")
        # Use the real facade and helper bytes for the canonical closure digest
        # contract, while the deep source-walk replay remains explicitly stubbed.
        for name in MANIFEST_FILES:
            source = REPO / "tools/candidate" / name
            target = cls.repo / "tools/candidate" / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, target)
        pin_root = cls.repo / ".cache/oracle" / f"crystal-{V.PIN[1]}" / "source"
        (pin_root / "src").mkdir(parents=True)
        (pin_root / "shard.yml").write_text("name: crystal\n", encoding="utf-8")
        for relative in V.PIN_EXTERNAL:
            target = pin_root / "src" / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(b"synthetic pinned source\n")
        cls._git_setup("add", "-A")
        env = os.environ.copy()
        env.update({
            "GIT_AUTHOR_NAME": "Census Controls",
            "GIT_AUTHOR_EMAIL": "census-controls@example.invalid",
            "GIT_COMMITTER_NAME": "Census Controls",
            "GIT_COMMITTER_EMAIL": "census-controls@example.invalid",
            "GIT_AUTHOR_DATE": "2026-01-01T00:00:00Z",
            "GIT_COMMITTER_DATE": "2026-01-01T00:00:00Z",
        })
        subprocess.run(
            [str(V.GIT), "-c", "user.name=Census Controls", "-c", "user.email=census-controls@example.invalid", "commit", "-qm", "synthetic census fixture"],
            cwd=cls.repo,
            env=env,
            check=True,
        )
        cls.head = subprocess.run(
            [str(V.GIT), "rev-parse", "HEAD"], cwd=cls.repo, check=True, stdout=subprocess.PIPE, text=True
        ).stdout.strip()

    def setUp(self):
        self._original_loader = V._load_verified_manifest
        self._original_manifest_module_loader = V._load_manifest_module
        self.package_paths = V._paths(self.head, 7)
        self._make_valid_package()
        V._load_verified_manifest = self._manifest_loader_stub

    def tearDown(self):
        V._load_verified_manifest = self._original_loader
        V._load_manifest_module = self._original_manifest_module_loader

    def _manifest_loader_stub(self, repo, manifest_path, manifest_sha, closure_sha, head):
        """Synthetic control stub: replace only manifest graph replay, not receipt checks."""
        raw = V._regular_file(manifest_path, V.MAX_MANIFEST_BYTES, "synthetic manifest")
        document = json.loads(raw.decode("utf-8"))
        members = tuple(
            types.SimpleNamespace(path=row["path"], bytes=row["bytes"], sha256=row["sha256"])
            for row in document["members"]
        )
        return types.SimpleNamespace(
            head=head,
            pin=V.PIN,
            closure_sha256=closure_sha,
            manifest_sha256=manifest_sha,
            members=members,
        )

    def _make_valid_package(self):
        p = self.package_paths
        if p.package.exists():
            shutil.rmtree(p.package)
        (p.package / "census-preflight").mkdir(parents=True)
        p.run.mkdir(parents=True)
        p.private_tmp.mkdir()
        p.preparer.write_bytes(b"synthetic preparer\n")
        p.runner.write_bytes(b"synthetic runner\n")
        p.producer.write_bytes(b"synthetic producer\n")

        inventory = V._compiler_inventory(self.repo)
        binding = {
            "expected_head": self.head,
            "note": "synthetic current source roster for validator controls",
            "prior_manifest_path": str(V.PRIOR_MANIFEST),
            "prior_manifest_sha256": V.PRIOR_MANIFEST_SHA256,
            "schema": "adamas-v2-committed-source-census-binding/v1",
            "source_bindings": inventory,
            "source_roster_sha256": sha(canonical(inventory)),
            "status": "BOUND_FOR_PREFLIGHT",
        }
        binding_raw = (json.dumps(binding, sort_keys=True, indent=2) + "\n").encode()
        p.binding.write_bytes(binding_raw)

        input_paths = V._fixed_input_paths(self.repo, p, {row["path"] for row in inventory})
        inputs = V._snapshot_inputs(self.repo, p, {row["path"] for row in inventory}, input_paths)
        producer_input = next(row for row in inputs if row["path"] == str(p.producer))
        prior_document = json.loads(V.PRIOR_MANIFEST.read_text(encoding="utf-8"))
        plan = {
            "schema": "adamas-v2-committed-source-census-plan/v1",
            "status": "PREPARED_ONLY",
            "operation_label": "current-v4-source-census",
            "scope": "single bounded literal/header source inventory; no lineage replay or candidate capture in this child",
            "repository": {
                "root": str(self.repo),
                "head": self.head,
                "git_status_bytes": 0,
                "git_status_sha256": sha(b""),
                "git_status_base64": "",
                "clean_required": True,
            },
            "historical_source_anchor": {
                "path": str(V.PRIOR_MANIFEST),
                "bytes": V.PRIOR_MANIFEST.stat().st_size,
                "sha256": V.PRIOR_MANIFEST_SHA256,
                "members": len(prior_document["members"]),
                "use": "authenticate prior path/source-key/edge rows for a separate delta receipt; current member and edge counts are observed, not required to equal this historical roster",
            },
            "pin": {
                "version": V.PIN[0],
                "commit": V.PIN[1],
                "tree": V.PIN[2],
                "external_source_paths": list(V.PIN_EXTERNAL),
                "resolution_policy": "the fixed scanner external vocabulary is source-bound under the immutable Crystal Pin",
            },
            "producer": {
                "path": str(p.producer),
                "sha256": producer_input["sha256"],
                "argv": [
                    str(V.PYTHON), "-I", "-B", "-S", str(p.producer), str(self.repo), str(p.manifest),
                    "--head", self.head, "--prior-sha256", V.PRIOR_MANIFEST_SHA256,
                ],
                "environment": {"PATH": "/usr/bin:/bin", "TMPDIR": str(p.private_tmp)},
            },
            "runner": {
                "path": str(p.runner),
                "bounded_gate": str(self.repo / "tools/candidate/owner_static_method_gate.py"),
                "process_api": "owner_static_method_gate.run_raw",
            },
            "limits": V._exact_limits(),
            "outputs": {
                "fresh_manifest": {"path": str(p.manifest), "must_be_absent": True},
                "run_dir": {"path": str(p.run), "must_be_absent": True},
                "private_tmp": {"path": str(p.private_tmp), "must_be_absent": True},
            },
            "committed_source_roster_sha256": sha(canonical(inventory)),
            "source_binding_path": str(p.binding),
            "source_binding_sha256": sha(binding_raw),
            "input_count": len(inputs),
            "input_snapshot_sha256": sha(canonical(inputs)),
            "inputs": inputs,
            "source_pairing": "bind tracked compiler inputs src/adamas_v2.cr plus src/adamas_v2/**/*.cr at this clean HEAD",
        }
        plan_raw = (json.dumps(plan, sort_keys=True, indent=2) + "\n").encode()
        p.plan.write_bytes(plan_raw)

        # Closure intentionally contains only the root file while the independent
        # tracked/live inventory contains both source files.
        root_raw = (self.repo / "src/adamas_v2.cr").read_bytes()
        members = [{"order": 0, "path": "src/adamas_v2.cr", "bytes": len(root_raw), "sha256": sha(root_raw)}]
        counts = {
            "cycle_back_edges": 0,
            "external_edges": 0,
            "external_names": 0,
            "local_edges": 0,
            "members": len(members),
            "source_bytes": len(root_raw),
            "unresolved_inputs": 0,
        }
        # Start from a real historical manifest so this fixture keeps the
        # strict schema's top-level shape (notably, scope.root is nested and
        # there is no top-level root field).
        manifest = json.loads(V.PRIOR_MANIFEST.read_text(encoding="utf-8"))
        manifest["schema"] = "adamas-v2-static-literal-local-require-closure/v2"
        manifest["repository"] = {
            **manifest["repository"],
            "root": str(self.repo),
            "head": self.head,
            "dirty_src_paths": [],
        }
        manifest["scope"] = {
            **manifest["scope"],
            "root": "src/adamas_v2.cr",
            "limits": {**manifest["scope"]["limits"], "members": V.MAX_MEMBERS},
        }
        manifest["members"] = members
        manifest["edges"] = []
        manifest["counts"] = counts
        manifest["cycles"] = []
        manifest["unresolved_inputs"] = []
        self.assertNotIn("root", manifest)
        self.assertEqual(manifest["scope"]["root"], "src/adamas_v2.cr")
        manifest_raw = (json.dumps(manifest, sort_keys=True, indent=2) + "\n").encode()
        p.manifest.write_bytes(manifest_raw)
        loader = V._load_manifest_module(self.repo)
        closure_sha = sha(loader._canonical_json({"root": manifest["scope"]["root"], "members": members, "edges": [], "counts": counts}))
        summary = json.dumps(
            {"output": str(p.manifest), "output_sha256": sha(manifest_raw), "head": self.head},
            sort_keys=True,
        ).encode()
        p.stdout.write_bytes(summary)
        p.stderr.write_bytes(b"")
        child = {
            "exit_code": 0,
            "timed_out": False,
            "whole_timeout": False,
            "output_limit_exceeded": False,
            "elapsed_seconds": 0.01,
            "total_output_bytes_observed": len(summary),
            "child_timeout_seconds": V.MAX_CHILD_SECONDS,
            "stdout": {"path": str(p.stdout), "bytes": len(summary), "sha256": sha(summary)},
            "stderr": {"path": str(p.stderr), "bytes": 0, "sha256": sha(b"")},
            "raw_bytes_captured": len(summary),
            "raw_bytes_observed": len(summary),
        }
        record = {
            "schema": "adamas-v2-committed-source-census-run/v1",
            "operation_label": "current-v4-source-census",
            "status": "committed_literal_source_manifest_published",
            "phase": "complete",
            "success": True,
            "inputs_stable": True,
            "git_status_stable": True,
            "raw_receipt_complete": True,
            "child_launched": True,
            "timed_out": False,
            "whole_timeout": False,
            "output_limit_exceeded": False,
            "head_expected": self.head,
            "head_before": self.head,
            "head_after": self.head,
            "git_status_before_sha256": sha(b""),
            "git_status_after_sha256": sha(b""),
            "plan_path": str(p.plan),
            "plan_sha256": sha(plan_raw),
            "record_path": str(p.record),
            "input_count": len(inputs),
            "input_snapshot_sha256": plan["input_snapshot_sha256"],
            "argv": plan["producer"]["argv"],
            "environment_allowlist": plan["producer"]["environment"],
            "producer_path": str(p.producer),
            "producer_sha256": producer_input["sha256"],
            "whole_timeout_seconds": V.MAX_WHOLE_SECONDS,
            "child_timeout_max_seconds": V.MAX_CHILD_SECONDS,
            "post_reserve_seconds": V.POST_RESERVE_SECONDS,
            "combined_raw_cap_bytes": V.MAX_RAW_BYTES,
            "fresh_manifest": {"path": str(p.manifest), "bytes": len(manifest_raw), "sha256": sha(manifest_raw)},
            "children": {"producer": child},
            "elapsed_seconds": 0.02,
            "raw_bytes_captured": len(summary),
        }
        p.record.write_bytes((json.dumps(record, sort_keys=True, indent=2) + "\n").encode())
        self.closure_sha = closure_sha

    def validate(self):
        return V.validate_census(self.repo, self.head, 7)

    def _rewrite_json(self, path: Path, value):
        path.write_bytes((json.dumps(value, sort_keys=True, indent=2) + "\n").encode())

    def test_valid_receipt_allows_closure_subset_of_independent_inventory(self):
        inventory = V._compiler_inventory(self.repo)
        artifact = self.validate()
        self.assertEqual(len(inventory), 2)
        self.assertEqual(artifact.member_count, 1)
        self.assertEqual(artifact.closure_sha256, self.closure_sha)
        self.assertEqual(artifact.pin, V.PIN)

    def test_selectors_reject_bool_and_wrong_head(self):
        with self.assertRaises(V.CensusValidationError):
            V.validate_census(self.repo, self.head, True)
        with self.assertRaises(V.CensusValidationError):
            V.validate_census(self.repo, "0" * 40, 7)

    def test_duplicate_json_key_is_rejected(self):
        self.package_paths.plan.write_bytes(b'{"schema":"first","schema":"second"}')
        with self.assertRaisesRegex(V.CensusValidationError, "duplicate"):
            self.validate()

    def test_plan_cannot_choose_arbitrary_input_path(self):
        plan = json.loads(self.package_paths.plan.read_text(encoding="utf-8"))
        plan["inputs"][0]["path"] = "/etc/passwd"
        plan["input_snapshot_sha256"] = sha(canonical(plan["inputs"]))
        self._rewrite_json(self.package_paths.plan, plan)
        with self.assertRaisesRegex(V.CensusValidationError, "inputs"):
            self.validate()

    def test_bool_cannot_substitute_for_integer_or_true_in_receipt(self):
        mutations = (
            ("plan", lambda value: value["repository"].update(git_status_bytes=False)),
            ("plan", lambda value: value["repository"].update(clean_required=1)),
            ("plan", lambda value: value["outputs"]["fresh_manifest"].update(must_be_absent=1)),
            ("plan", lambda value: value["inputs"][0].update(bytes=False)),
            ("plan", lambda value: value.update(input_count=True)),
            ("record", lambda value: value.update(input_count=True)),
            ("record", lambda value: value.update(raw_bytes_captured=True)),
            ("record", lambda value: value["children"]["producer"].update(raw_bytes_captured=True)),
            ("record", lambda value: value["children"]["producer"]["stdout"].update(bytes=True)),
        )
        for document, mutate in mutations:
            with self.subTest(document=document, mutation=mutate):
                self._make_valid_package()
                path = self.package_paths.plan if document == "plan" else self.package_paths.record
                value = json.loads(path.read_text(encoding="utf-8"))
                mutate(value)
                self._rewrite_json(path, value)
                with self.assertRaises(V.CensusValidationError):
                    self.validate()

    def test_producer_must_bind_run_raw_observation_and_have_no_error_fields(self):
        p = self.package_paths
        record = json.loads(p.record.read_text(encoding="utf-8"))
        record["children"]["producer"]["raw_bytes_observed"] += 1
        self._rewrite_json(p.record, record)
        with self.assertRaisesRegex(V.CensusValidationError, "observed"):
            self.validate()

        self._make_valid_package()
        record = json.loads(p.record.read_text(encoding="utf-8"))
        record["children"]["producer"]["post_head_error"] = "synthetic error"
        self._rewrite_json(p.record, record)
        with self.assertRaisesRegex(V.CensusValidationError, "error, or post-run"):
            self.validate()

    def test_symlink_record_and_record_cap_are_rejected(self):
        p = self.package_paths
        saved = p.record.read_bytes()
        p.record.unlink()
        p.record.symlink_to(p.plan)
        with self.assertRaises(V.CensusValidationError):
            self.validate()
        p.record.unlink()
        p.record.write_bytes(saved + b" " * (V.MAX_RECORD_BYTES + 1))
        with self.assertRaisesRegex(V.CensusValidationError, "cap"):
            self.validate()

    def test_manifest_cap_is_rejected(self):
        p = self.package_paths
        p.manifest.write_bytes(b" " * (V.MAX_MANIFEST_BYTES + 1))
        with self.assertRaisesRegex(V.CensusValidationError, "cap"):
            self.validate()

    def test_dirty_git_is_rejected_at_entry(self):
        dirty = self.repo / "src/adamas_v2/untracked.cr"
        dirty.write_text("module Dirty\nend\n", encoding="utf-8")
        try:
            with self.assertRaisesRegex(V.CensusValidationError, "clean HEAD"):
                self.validate()
        finally:
            dirty.unlink()

    def test_input_drift_during_manifest_replay_is_rejected(self):
        target = self.repo / "tools/candidate/owner_static_method_gate.py"
        original = target.read_bytes()
        original_loader = V._load_verified_manifest

        def drift_after_parse(repo, manifest_path, manifest_sha, closure_sha, head):
            verified = self._manifest_loader_stub(repo, manifest_path, manifest_sha, closure_sha, head)
            target.write_bytes(original + b"drift\n")
            return verified

        V._load_verified_manifest = drift_after_parse
        try:
            with self.assertRaisesRegex(V.CensusValidationError, "inputs changed"):
                self.validate()
        finally:
            target.write_bytes(original)
            V._load_verified_manifest = original_loader

    def test_tracked_live_inventory_positive_then_mismatch_in_temporary_git(self):
        self.assertEqual(len(V._compiler_inventory(self.repo)), 2)
        extra = self.repo / "src/adamas_v2/untracked_inventory.cr"
        extra.write_text("module Extra\nend\n", encoding="utf-8")
        try:
            with self.assertRaisesRegex(V.CensusValidationError, "inventory differs"):
                V._compiler_inventory(self.repo)
        finally:
            extra.unlink()


if __name__ == "__main__":
    unittest.main(verbosity=2)
