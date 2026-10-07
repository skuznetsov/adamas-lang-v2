#!/usr/bin/env python3
"""Adversarial Python-only checks for the whole-source closure harness."""

from __future__ import annotations

import importlib
import hashlib
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import types
import unittest
from contextlib import redirect_stderr
from unittest.mock import Mock, patch


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools/candidate"))
harness = importlib.import_module("compare_source_closure")


def candidate_row(*, status: str = "Complete", phase: str = "complete") -> dict:
    complete = status == "Complete"
    return {
        "path": "src/a.cr",
        "source_sha256": "a" * 64,
        "status": status,
        "phase": phase,
        "diagnostic": None if complete else {
            "code": "UnsupportedSyntax",
            "message": "unsupported source form",
            "range": {"start_byte": 1, "end_byte": 2},
        },
        "tree_present": complete,
        "root_present": complete,
        "prefix_acceptance_inferred": False,
        "lexical_gate": {"selected": "parser"},
        "node_kinds": {
            "node_count": 1 if complete else 0,
            "counts": {"Nop": 1} if complete else {},
            "ordered_sample": ["Nop"] if complete else [],
            "sample_truncated": False,
        },
    }


def pin_row(*, status: str = "accepted") -> dict:
    accepted = status == "accepted"
    return {
        "path": "src/a.cr",
        "source_sha256": "a" * 64,
        "parse_status": status,
        "full_projection_status": "open",
        "diagnostic": None if accepted else {
            "kind": "Crystal::SyntaxException",
            "message": "syntax error",
            "line": 1,
            "column": 1,
            "size": None,
            "range": None,
            "range_note": "line/column/size are available, not a byte range",
        },
        "node_kinds": {
            "node_count": 1,
            "counts": {"Crystal::Nop": 1},
            "ordered_sample": ["Crystal::Nop"],
            "sample_truncated": False,
        } if accepted else None,
    }


def schema2_candidate_row(source: bytes) -> dict:
    return {
        "path": "src/a.cr",
        "source_sha256": hashlib.sha256(source).hexdigest(),
        "status": "Rejected",
        "phase": "parser_result",
        "diagnostic": {
            "code": "UnexpectedToken",
            "message": "unexpected token )",
            "range": {"start_byte": 0, "end_byte": 1},
        },
        "tree_present": False,
        "root_present": False,
        "prefix_acceptance_inferred": False,
        "eager_lexer_inventory": {
            "invalid_encoding": None,
            "first_error": {
                "kind": "LexError",
                "code": "UnterminatedString",
                "message": "Unterminated string literal",
                "range": {"start_byte": 2, "end_byte": 3},
            },
            "first_unsupported": None,
        },
        "node_kinds": {
            "node_count": 0,
            "counts": {},
            "ordered_sample": [],
            "sample_truncated": False,
        },
    }


def schema2_document(source: bytes, row: dict) -> tuple[dict, dict]:
    manifest = {
        "manifest_sha256": "m" * 64,
        "closure": {
            "members": [{
                "path": "src/a.cr",
                "bytes": len(source),
                "sha256": hashlib.sha256(source).hexdigest(),
            }],
        },
    }
    document = {
        "schema": 2,
        "manifest_sha256": manifest["manifest_sha256"],
        "members": [row],
    }
    return manifest, document


class GitMetadataPatch:
    def __init__(self, status_output: str = ""):
        self.status_output = status_output

    def __enter__(self):
        def fake_run(command, **kwargs):
            stdout = (
                "d10c8c970579760f299121959428215f3e0192e9\n"
                if command[1] == "rev-parse" else self.status_output
            )
            return subprocess.CompletedProcess(command, 0, stdout, "")

        self.patch = patch.object(harness.subprocess, "run", side_effect=fake_run)
        self.patch.start()
        return self

    def __exit__(self, exc_type, exc, traceback):
        self.patch.stop()


class RequireHeaderTests(unittest.TestCase):
    def test_comments_between_header_requires_are_allowed(self):
        source = 'require "./first"\n# an ordinary comment\n\nrequire "./second"\n'
        self.assertEqual(
            harness._header_requires(source, is_root=False),
            [(0, "./first"), (3, "./second")],
        )

    def test_comment_before_nested_require_does_not_hide_it(self):
        cases = (
            'module Probe\n  # first comment\n  require "./hidden"\nend\n',
            'module Probe\n  # first comment\n  require hidden\nend\n',
        )
        for source in cases:
            with self.subTest(source=source), self.assertRaises(harness.ClosureError):
                harness._header_requires(source, is_root=False)

    def test_root_only_accepts_the_exact_module_version_wrapper(self):
        source = '# docs\nmodule AdamasV2\nVERSION = "1.2.3"\nend\nrequire "./first"\n'
        self.assertEqual(harness._header_requires(source, is_root=True), [(4, "./first")])
        with self.assertRaises(harness.ClosureError):
            harness._header_requires(source.replace("VERSION =", "OTHER ="), is_root=True)

    def test_dynamic_glob_and_escaped_require_paths_fail_closed(self):
        cases = (
            'require "./#{name}"\n',
            'require "./lib*"\n',
            'require "./lib\\x"\n',
            'require path\n',
            'require "./lib" + suffix\n',
        )
        for source in cases:
            with self.subTest(source=source), self.assertRaises(harness.ClosureError):
                harness._header_requires(source, is_root=False)

    def test_directive_like_text_in_strings_and_heredocs_is_rejected(self):
        cases = (
            'message = "start\nrequire "./fake"\nend"\n',
            'message = <<-DOC\nrequire "./fake"\nDOC\n',
            'value = "#{require("./dynamic")}"\n',
        )
        for source in cases:
            with self.subTest(source=source), self.assertRaises(harness.ClosureError):
                harness._header_requires(source, is_root=False)

    def test_comment_inside_interpolation_does_not_hide_later_code(self):
        source = 'message = "#{1 # require \'./commented\'\n + 2}"\n'
        self.assertEqual(harness._code_keywords(source, "require"), [])
        source = 'message = "#{require(\'./dynamic\')}"\n'
        with self.assertRaisesRegex(harness.ClosureError, "dynamic or non-header"):
            harness._header_requires(source, is_root=False)

    def test_percent_literals_are_rejected_before_quote_masking(self):
        source = (
            'module Probe\n'
            '  first = %q(")\n'
            '  begin; require hidden; end\n'
            '  second = %q(")\n'
            'end\n'
        )
        with self.assertRaisesRegex(harness.ClosureError, "percent literal"):
            harness._header_requires(source, is_root=False)
        control = 'module Probe\n  begin; require hidden; end\nend\n'
        with self.assertRaisesRegex(harness.ClosureError, "dynamic or non-header"):
            harness._header_requires(control, is_root=False)


class CanonicalClosureTests(unittest.TestCase):
    def make_root(self, directory: Path, files: dict[str, bytes]) -> Path:
        for relative, content in files.items():
            path = directory / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(content)
        return directory

    def make_compile_session_graph(
        self,
        root: Path,
        *,
        leaf_count: int = 78,
        local_duplicates: int = 5,
        external_edge_count: int = 11,
        external_name_count: int = 5,
        leaf_bytes: int = 32,
    ) -> Path:
        names = ["digest/sha256", "file_utils", "json", "set", "sync/mutex"][:external_name_count]
        local = [f'require "./f{index}"\n' for index in range(leaf_count)]
        local.extend(['require "./f0"\n'] * local_duplicates)
        external = [f'require "{name}"\n' for name in names]
        external.extend(
            f'require "{names[index % len(names)]}"\n'
            for index in range(external_edge_count - len(names))
        )
        source = 'module AdamasV2\nVERSION = "1.0.0"\nend\n' + "".join(local + external)
        files = {"src/adamas_v2.cr": source.encode()}
        files.update(
            {f"src/f{index}.cr": b"#" + b"x" * (leaf_bytes - 1) for index in range(leaf_count)}
        )
        return self.make_root(root, files)

    def make_project_nominal_graph(
        self,
        root: Path,
        *,
        leaf_count: int = 84,
        local_duplicates: int = 5,
        external_edge_count: int = 11,
        external_name_count: int = 5,
        leaf_bytes: int = 32,
    ) -> Path:
        return self.make_compile_session_graph(
            root,
            leaf_count=leaf_count,
            local_duplicates=local_duplicates,
            external_edge_count=external_edge_count,
            external_name_count=external_name_count,
            leaf_bytes=leaf_bytes,
        )

    def test_owner_static_method_profile_freezes_68_member_graph_and_isolates_62_profile(self):
        profile = "owner-static-method-source-v1"
        expected = {
            "schema": 2,
            "members": 68,
            "local_edges": 72,
            "external_edges": 10,
            "external_names": 5,
            "max_closure_bytes": 786_432,
            "ready": True,
        }
        self.assertEqual(harness.SOURCE_CLOSURE_PROFILES[profile], expected)

        previous = harness.SOURCE_CLOSURE_PROFILES[harness.TOP_LEVEL_PATH_RECEIVER_CALL_SOURCE_PROFILE]
        self.assertEqual(
            previous,
            {
                "schema": 2,
                "members": 62,
                "local_edges": 66,
                "external_edges": 7,
                "external_names": 5,
                "max_closure_bytes": 692_224,
                "ready": True,
            },
        )

        external_names = ["digest/sha256", "file_utils", "json", "set", "sync/mutex"]

        def make_graph(root: Path, *, leaf_count: int, leaf_bytes: int = 32, external_duplicates: int = 5):
            local = [f'require "./f{index}"\n' for index in range(leaf_count)]
            local.extend(['require "./f0"\n'] * 5)
            external = [f'require "{name}"\n' for name in external_names]
            external.extend([f'require "{name}"\n' for name in external_names[:external_duplicates]])
            files = {"src/adamas_v2.cr": "".join(local + external).encode()}
            files.update({f"src/f{index}.cr": b"#" + b"x" * (leaf_bytes - 1) for index in range(leaf_count)})
            return self.make_root(root, files)

        with tempfile.TemporaryDirectory(prefix="adamas-owner-static-68-accepted-") as temp:
            root = Path(temp)
            make_graph(root, leaf_count=67)
            with GitMetadataPatch():
                manifest = harness.enumerate_closure(root, profile=profile)
            harness.validate_manifest_document(manifest, profile=profile)
            counts = manifest["closure"]["counts"]
            self.assertEqual(
                (counts["members"], counts["local_edges"], counts["external_edges"], counts["external_names"]),
                (68, 72, 10, 5),
            )
            self.assertEqual(manifest["limits"]["members"], 68)
            self.assertEqual(manifest["limits"]["source_bytes_total"], 786_432)
            with self.assertRaisesRegex(harness.ClosureError, "profile does not match"):
                harness.validate_manifest_document(
                    manifest,
                    profile=harness.TOP_LEVEL_PATH_RECEIVER_CALL_SOURCE_PROFILE,
                )

        with tempfile.TemporaryDirectory(prefix="adamas-owner-static-69-rejected-") as temp:
            root = Path(temp)
            make_graph(root, leaf_count=68)
            with GitMetadataPatch(), self.assertRaisesRegex(harness.ClosureError, "immutable 68 member denominator"):
                harness.enumerate_closure(root, profile=profile)

        with tempfile.TemporaryDirectory(prefix="adamas-owner-static-edge-drift-") as temp:
            root = Path(temp)
            make_graph(root, leaf_count=67, external_duplicates=4)
            with GitMetadataPatch(), self.assertRaisesRegex(harness.ClosureError, "source closure changed from reviewed inventory"):
                harness.enumerate_closure(root, profile=profile)

        with tempfile.TemporaryDirectory(prefix="adamas-owner-static-aggregate-cap-") as temp:
            root = Path(temp)
            make_graph(root, leaf_count=67, leaf_bytes=12_000)
            with GitMetadataPatch(), self.assertRaisesRegex(harness.ClosureError, "source closure exceeds 786432 byte total cap"):
                harness.enumerate_closure(root, profile=profile, enforce_inventory=False)

        with tempfile.TemporaryDirectory(prefix="adamas-owner-static-output-root-") as temp:
            root = Path(temp)
            expected_root = (
                root / ".cache/oracle/vertical-v1-20261005-01/owner-static-method-v1/source-closure-v1"
            ).resolve()
            previous_root = (
                root / ".cache/oracle/vertical-v1-20261005-01/next-frontier/top-level-path-receiver-call/source-closure-v1"
            ).resolve()
            self.assertEqual(harness._allowed_output_roots(root, profile), (expected_root,))
            self.assertNotEqual(harness._allowed_output_roots(root, profile), (previous_root,))

    def test_compile_session_profile_accepts_its_exact_79_member_graph(self):
        profile = "compile-session-source-v1"
        self.assertEqual(
            harness.SOURCE_CLOSURE_PROFILES[profile],
            {
                "schema": 2,
                "members": 79,
                "local_edges": 83,
                "external_edges": 11,
                "external_names": 5,
                "max_closure_bytes": 851_968,
                "ready": True,
            },
        )
        self.assertEqual(harness.DEFAULT_PROFILE, "source-closure-v1")
        self.assertEqual(
            harness.SOURCE_CLOSURE_PROFILES[harness.OWNER_STATIC_METHOD_SOURCE_PROFILE]["members"],
            68,
        )

        with tempfile.TemporaryDirectory(prefix="adamas-compile-session-closure-79-") as temp:
            root = Path(temp)
            self.make_compile_session_graph(root)
            with GitMetadataPatch():
                manifest = harness.enumerate_closure(root, profile=profile)
            harness.validate_manifest_document(manifest, profile=profile)

        counts = manifest["closure"]["counts"]
        self.assertEqual(
            (counts["members"], counts["local_edges"], counts["external_edges"], counts["external_names"]),
            (79, 83, 11, 5),
        )
        self.assertEqual(manifest["schema"], 2)
        self.assertEqual(manifest["profile"], profile)
        self.assertEqual(manifest["limits"]["members"], 79)
        self.assertEqual(manifest["limits"]["source_bytes_total"], 851_968)

    def test_compile_session_profile_rejects_80_members(self):
        profile = "compile-session-source-v1"
        with tempfile.TemporaryDirectory(prefix="adamas-compile-session-closure-80-") as temp:
            root = Path(temp)
            self.make_compile_session_graph(root, leaf_count=79, local_duplicates=4)
            with GitMetadataPatch(), self.assertRaisesRegex(
                harness.ClosureError, "source closure exceeds immutable 79 member denominator"
            ):
                harness.enumerate_closure(root, profile=profile)

    def test_compile_session_profile_rejects_local_external_count_and_name_drift(self):
        profile = "compile-session-source-v1"
        cases = (
            ("local-edge", {"local_duplicates": 4}),
            ("external-edge", {"external_edge_count": 10}),
            ("external-name", {"external_name_count": 4}),
        )
        for label, overrides in cases:
            with self.subTest(label=label), tempfile.TemporaryDirectory(
                prefix=f"adamas-compile-session-{label}-drift-"
            ) as temp:
                root = Path(temp)
                self.make_compile_session_graph(root, **overrides)
                with GitMetadataPatch(), self.assertRaisesRegex(
                    harness.ClosureError, "source closure changed from reviewed inventory"
                ):
                    harness.enumerate_closure(root, profile=profile)

    def test_compile_session_profile_enforces_aggregate_byte_cap(self):
        profile = "compile-session-source-v1"
        with tempfile.TemporaryDirectory(prefix="adamas-compile-session-byte-cap-") as temp:
            root = Path(temp)
            self.make_compile_session_graph(root, leaf_bytes=11_000)
            with GitMetadataPatch(), self.assertRaisesRegex(
                harness.ClosureError, "source closure exceeds 851968 byte total cap"
            ):
                harness.enumerate_closure(root, profile=profile, enforce_inventory=False)

    def test_compile_session_profile_rejects_cross_profile_substitution_both_ways(self):
        compile_profile = "compile-session-source-v1"
        owner_profile = harness.OWNER_STATIC_METHOD_SOURCE_PROFILE
        with tempfile.TemporaryDirectory(prefix="adamas-compile-session-cross-79-") as temp:
            compile_root = Path(temp)
            self.make_compile_session_graph(compile_root)
            with GitMetadataPatch():
                compile_manifest = harness.enumerate_closure(compile_root, profile=compile_profile)
        with tempfile.TemporaryDirectory(prefix="adamas-compile-session-cross-68-") as temp:
            owner_root = Path(temp)
            self.make_compile_session_graph(
                owner_root, leaf_count=67, local_duplicates=5, external_edge_count=10
            )
            with GitMetadataPatch():
                owner_manifest = harness.enumerate_closure(owner_root, profile=owner_profile)

        harness.validate_manifest_document(compile_manifest, profile=compile_profile)
        harness.validate_manifest_document(owner_manifest, profile=owner_profile)
        with self.assertRaisesRegex(harness.ClosureError, "profile does not match"):
            harness.validate_manifest_document(compile_manifest, profile=owner_profile)
        with self.assertRaisesRegex(harness.ClosureError, "profile does not match"):
            harness.validate_manifest_document(owner_manifest, profile=compile_profile)

    def test_compile_session_profile_output_root_is_isolated(self):
        profile = "compile-session-source-v1"
        with tempfile.TemporaryDirectory(prefix="adamas-compile-session-closure-roots-") as temp:
            root = Path(temp)
            new_root = (root / ".cache/oracle/verification/compile-session/source-closure").resolve()
            owner_root = (
                root / ".cache/oracle/vertical-v1-20261005-01/owner-static-method-v1/source-closure-v1"
            ).resolve()
            self.assertEqual(harness._allowed_output_roots(root, profile), (new_root,))
            self.assertNotEqual(harness._allowed_output_roots(root, profile), (owner_root,))

            enumerate_closure = Mock(side_effect=AssertionError("enumeration must not run"))
            atomic_write = Mock(side_effect=AssertionError("output must not be written"))
            stderr = io.StringIO()
            with (
                patch.object(harness, "repository_root", return_value=root),
                patch.object(harness, "enumerate_closure", enumerate_closure),
                patch.object(harness, "_atomic_write", atomic_write),
                redirect_stderr(stderr),
            ):
                status = harness.main([
                    "--profile", profile,
                    "--manifest-only", "--output", str(owner_root / "manifest.json"),
                ])
            self.assertEqual(status, 2)
            self.assertIn("manifest output must remain", stderr.getvalue())
            enumerate_closure.assert_not_called()
            atomic_write.assert_not_called()
            self.assertFalse((owner_root / "manifest.json").exists())

    def test_project_nominal_profile_preserves_historical_compile_session_roster_and_adds_exact_paths(self):
        profile = harness.PROJECT_NOMINAL_SOURCE_PROFILE
        fixture_path = ROOT / "spec/frontend/fixtures/source_closure/compile_session_source_v1_members.json"
        fixture = json.loads(fixture_path.read_text(encoding="utf-8"))
        historical_members = fixture["members"]
        provenance = fixture["provenance"]
        self.assertEqual(fixture["schema"], 1)
        self.assertEqual(fixture["profile"], harness.COMPILE_SESSION_SOURCE_PROFILE)
        self.assertEqual(len(historical_members), 79)
        self.assertEqual(len(set(historical_members)), 79)
        evidence_path = ROOT / provenance["evidence_path"]
        evidence_bytes = evidence_path.read_bytes()
        self.assertEqual(hashlib.sha256(evidence_bytes).hexdigest(), provenance["evidence_sha256"])
        evidence = json.loads(evidence_bytes)
        historical = evidence["verification"]["source_census"]
        self.assertEqual(historical["manifest_path"], provenance["historical_manifest_path"])
        self.assertEqual(historical["manifest_file_sha256"], provenance["historical_manifest_file_sha256"])
        self.assertEqual(historical["manifest_identity_sha256"], provenance["historical_manifest_sha256"])
        self.assertEqual(historical["closure_sha256"], provenance["historical_closure_sha256"])
        self.assertEqual(fixture["counts"], {
            "external_edges": 11, "external_names": 5, "local_edges": 83,
            "members": 79, "source_bytes": 831374,
        })

        with GitMetadataPatch():
            manifest = harness.enumerate_closure(ROOT, profile=profile)
        harness.validate_manifest_document(manifest, profile=profile)
        current_members = [row["path"] for row in manifest["closure"]["members"]]
        additions = {
            "src/adamas_v2/semantic/project_nominal_event_replay.cr",
            "src/adamas_v2/semantic/project_nominal_index.cr",
            "src/adamas_v2/semantic/project_nominal_index_types.cr",
            "src/adamas_v2/semantic/project_nominal_input_validator.cr",
            "src/adamas_v2/semantic/project_nominal_query.cr",
            "src/adamas_v2/semantic/project_nominal_snapshot.cr",
        }
        self.assertTrue(set(historical_members).issubset(current_members))
        self.assertEqual(set(current_members) - set(historical_members), additions)
        self.assertEqual(len(current_members), 85)
        self.assertEqual(
            (
                manifest["closure"]["counts"]["local_edges"],
                manifest["closure"]["counts"]["external_edges"],
                manifest["closure"]["counts"]["external_names"],
            ),
            (89, 11, 5),
        )

    def test_compile_session_historical_roster_retains_owner_static_68_with_exact_additions(self):
        owner_path = ROOT / "spec/frontend/fixtures/source_closure/owner_static_method_source_v1_members.json"
        compile_path = ROOT / "spec/frontend/fixtures/source_closure/compile_session_source_v1_members.json"
        owner_fixture = json.loads(owner_path.read_text(encoding="utf-8"))
        compile_fixture = json.loads(compile_path.read_text(encoding="utf-8"))
        owner_members = set(owner_fixture["members"])
        compile_members = set(compile_fixture["members"])

        self.assertEqual(owner_fixture["schema"], 1)
        self.assertEqual(owner_fixture["profile"], harness.OWNER_STATIC_METHOD_SOURCE_PROFILE)
        self.assertEqual(
            owner_fixture["historical_manifest_sha256"],
            "c93fb721f5552cd30a2102ebf8259a233aebc8e1944f49ebab65f44e32a608b0",
        )
        self.assertEqual(
            owner_fixture["historical_closure_sha256"],
            "a7023e8a3fcd365d0c67d8b422a9fd8c13cb487b710816dc7df3101b47d7c4cf",
        )
        self.assertEqual(len(owner_members), 68)
        self.assertEqual(len(compile_members), 79)
        self.assertTrue(owner_members.issubset(compile_members))
        self.assertEqual(
            compile_members - owner_members,
            {
                "src/adamas_v2/frontend/block_parameter_metadata.cr",
                "src/adamas_v2/frontend/index_write_ownership_validator.cr",
                "src/adamas_v2/frontend/block_parameter_parser.cr",
                "src/adamas_v2/frontend/index_access_parser.cr",
                "src/adamas_v2/frontend/index_write_parser.cr",
                "src/adamas_v2/frontend/nominal_arithmetic_parser.cr",
                "src/adamas_v2/compiler/compile_session_types.cr",
                "src/adamas_v2/compiler/source_provider.cr",
                "src/adamas_v2/compiler/local_require_discovery.cr",
                "src/adamas_v2/compiler/local_require_resolver.cr",
                "src/adamas_v2/compiler/compile_session.cr",
            },
        )

    def test_project_nominal_profile_adds_exact_schema2_contract_without_changing_old_profiles(self):
        expected_old = {
            "source-closure-v1": (1, 50, 54, 7, 5, 524288, True),
            "case-when-v1": (2, 52, 56, 7, 5, 557056, True),
            "property-nominal-54-source-v1": (2, 54, 58, 7, 5, 589824, True),
            "nominal-constant-56-source-v1": (2, 56, 60, 7, 5, 614400, True),
            "union-type-57-source-v1": (2, 57, 61, 7, 5, 655360, True),
            "postfix-index-read-source-v1": (2, 58, 62, 7, 5, 692224, True),
            "visibility-receiver-method-source-v1": (2, 58, 62, 7, 5, 692224, True),
            "visibility-receiver-class-variable-source-v1": (2, 59, 63, 7, 5, 692224, True),
            "receiver-shorthand-source-v1": (2, 61, 65, 7, 5, 692224, True),
            "top-level-path-receiver-call-source-v1": (2, 62, 66, 7, 5, 692224, True),
            "owner-static-method-source-v1": (2, 68, 72, 10, 5, 786432, True),
            "compile-session-source-v1": (2, 79, 83, 11, 5, 851968, True),
        }

        def contract(profile: str) -> tuple:
            config = harness.SOURCE_CLOSURE_PROFILES[profile]
            return (
                config["schema"], config["members"], config["local_edges"],
                config["external_edges"], config["external_names"],
                config["max_closure_bytes"], config["ready"],
            )

        self.assertEqual(set(harness.SOURCE_CLOSURE_PROFILES), set(expected_old) | {
            harness.PROJECT_NOMINAL_SOURCE_PROFILE,
        })
        self.assertEqual({profile: contract(profile) for profile in expected_old}, expected_old)
        self.assertEqual(
            contract(harness.PROJECT_NOMINAL_SOURCE_PROFILE),
            (2, 85, 89, 11, 5, 917504, True),
        )
        self.assertEqual(harness.DEFAULT_PROFILE, "source-closure-v1")
        self.assertEqual(harness.MAX_MEMBERS, 50)
        self.assertEqual(harness.MAX_CLOSURE_BYTES, 512 * 1024)
        self.assertEqual(harness.COMPILE_SESSION_SOURCE_MAX_CLOSURE_BYTES, 851968)

    def test_project_nominal_profile_accepts_exact_graph_and_byte_cap_boundary(self):
        profile = harness.PROJECT_NOMINAL_SOURCE_PROFILE
        with tempfile.TemporaryDirectory(prefix="adamas-project-nominal-closure-85-") as temp:
            root = Path(temp)
            self.make_project_nominal_graph(root)
            with GitMetadataPatch():
                manifest = harness.enumerate_closure(root, profile=profile)
            harness.validate_manifest_document(manifest, profile=profile)

        counts = manifest["closure"]["counts"]
        self.assertEqual(
            (counts["members"], counts["local_edges"], counts["external_edges"], counts["external_names"]),
            (85, 89, 11, 5),
        )
        self.assertEqual(manifest["schema"], 2)
        self.assertEqual(manifest["profile"], profile)
        self.assertEqual(manifest["limits"]["members"], 85)
        self.assertEqual(manifest["limits"]["source_bytes_total"], 917504)

        with tempfile.TemporaryDirectory(prefix="adamas-project-nominal-byte-boundary-") as temp:
            root = Path(temp)
            self.make_project_nominal_graph(root)
            leaves = sorted((root / "src").glob("f*.cr"))
            total = sum(path.stat().st_size for path in (root / "src").rglob("*.cr"))
            remaining = 917504 - total
            for path in leaves:
                source = path.read_bytes()
                addition = min(65536 - len(source), remaining)
                if addition:
                    path.write_bytes(source + b"#" * addition)
                    remaining -= addition
                if remaining == 0:
                    break
            self.assertEqual(remaining, 0)
            with GitMetadataPatch():
                boundary = harness.enumerate_closure(root, profile=profile)
            self.assertEqual(boundary["closure"]["counts"]["source_bytes"], 917504)
            leaves[-1].write_bytes(leaves[-1].read_bytes() + b"#")
            with GitMetadataPatch(), self.assertRaisesRegex(
                harness.ClosureError, "source closure exceeds 917504 byte total cap"
            ):
                harness.enumerate_closure(root, profile=profile)

    def test_project_nominal_profile_per_file_cap_accepts_65536_and_refuses_65537(self):
        profile = harness.PROJECT_NOMINAL_SOURCE_PROFILE
        with tempfile.TemporaryDirectory(prefix="adamas-project-nominal-per-file-cap-") as temp:
            root = Path(temp)
            self.make_project_nominal_graph(root)
            source_path = root / "src/f0.cr"
            source = source_path.read_bytes()
            source_path.write_bytes(source + b"x" * (65_536 - len(source)))
            with GitMetadataPatch():
                boundary = harness.enumerate_closure(root, profile=profile)
            source_row = next(row for row in boundary["closure"]["members"] if row["path"] == "src/f0.cr")
            self.assertEqual(source_row["bytes"], 65_536)
            self.assertEqual(boundary["limits"]["source_bytes_each"], 65_536)

            source_path.write_bytes(source + b"x" * (65_537 - len(source)))
            with GitMetadataPatch(), self.assertRaisesRegex(
                harness.ClosureError, "source exceeds 65536 byte per-file cap: src/f0.cr"
            ):
                harness.enumerate_closure(root, profile=profile)

    def test_project_nominal_profile_rejects_86_members_and_edge_name_drift(self):
        profile = harness.PROJECT_NOMINAL_SOURCE_PROFILE
        with tempfile.TemporaryDirectory(prefix="adamas-project-nominal-closure-86-") as temp:
            root = Path(temp)
            self.make_project_nominal_graph(root, leaf_count=85)
            with GitMetadataPatch(), self.assertRaisesRegex(
                harness.ClosureError, "immutable 85 member denominator"
            ):
                harness.enumerate_closure(root, profile=profile)

        cases = (
            ("local-edge", {"local_duplicates": 4}),
            ("external-edge", {"external_edge_count": 10}),
            ("external-name", {"external_name_count": 4}),
        )
        for label, overrides in cases:
            with self.subTest(label=label), tempfile.TemporaryDirectory(
                prefix=f"adamas-project-nominal-{label}-drift-"
            ) as temp:
                root = Path(temp)
                self.make_project_nominal_graph(root, **overrides)
                with GitMetadataPatch(), self.assertRaisesRegex(
                    harness.ClosureError, "source closure changed from reviewed inventory"
                ):
                    harness.enumerate_closure(root, profile=profile)

    def test_project_nominal_profile_rejects_cross_profile_substitution_both_ways(self):
        project_profile = harness.PROJECT_NOMINAL_SOURCE_PROFILE
        compile_profile = harness.COMPILE_SESSION_SOURCE_PROFILE
        with tempfile.TemporaryDirectory(prefix="adamas-project-nominal-cross-85-") as temp:
            project_root = Path(temp)
            self.make_project_nominal_graph(project_root)
            with GitMetadataPatch():
                project_manifest = harness.enumerate_closure(project_root, profile=project_profile)
        with tempfile.TemporaryDirectory(prefix="adamas-project-nominal-cross-79-") as temp:
            compile_root = Path(temp)
            self.make_compile_session_graph(compile_root)
            with GitMetadataPatch():
                compile_manifest = harness.enumerate_closure(compile_root, profile=compile_profile)

        harness.validate_manifest_document(project_manifest, profile=project_profile)
        harness.validate_manifest_document(compile_manifest, profile=compile_profile)
        with self.assertRaisesRegex(harness.ClosureError, "manifest profile does not match"):
            harness.validate_manifest_document(project_manifest, profile=compile_profile)
        with self.assertRaisesRegex(harness.ClosureError, "manifest profile does not match"):
            harness.validate_manifest_document(compile_manifest, profile=project_profile)

    def test_project_nominal_profile_output_root_is_isolated(self):
        profile = harness.PROJECT_NOMINAL_SOURCE_PROFILE
        with tempfile.TemporaryDirectory(prefix="adamas-project-nominal-closure-roots-") as temp:
            root = Path(temp)
            expected_root = (root / ".cache/oracle/verification/project-nominal/source-closure").resolve()
            compile_root = (root / ".cache/oracle/verification/compile-session/source-closure").resolve()
            owner_root = (
                root / ".cache/oracle/vertical-v1-20261005-01/owner-static-method-v1/source-closure-v1"
            ).resolve()
            self.assertEqual(harness._allowed_output_roots(root, profile), (expected_root,))
            self.assertNotEqual(harness._allowed_output_roots(root, profile), (compile_root,))
            self.assertNotEqual(harness._allowed_output_roots(root, profile), (owner_root,))

            enumerate_closure = Mock(side_effect=AssertionError("enumeration must not run"))
            atomic_write = Mock(side_effect=AssertionError("output must not be written"))
            stderr = io.StringIO()
            with (
                patch.object(harness, "repository_root", return_value=root),
                patch.object(harness, "enumerate_closure", enumerate_closure),
                patch.object(harness, "_atomic_write", atomic_write),
                redirect_stderr(stderr),
            ):
                status = harness.main([
                    "--profile", profile,
                    "--manifest-only", "--output", str(compile_root / "manifest.json"),
                ])
            self.assertEqual(status, 2)
            self.assertIn("manifest output must remain", stderr.getvalue())
            enumerate_closure.assert_not_called()
            atomic_write.assert_not_called()
            self.assertFalse((compile_root / "manifest.json").exists())

    def test_project_nominal_profile_validates_schema2_complete_unsupported_and_malformed_complete(self):
        profile = harness.PROJECT_NOMINAL_SOURCE_PROFILE
        with tempfile.TemporaryDirectory(prefix="adamas-project-nominal-adapter-schema2-") as temp:
            root = Path(temp)
            self.make_project_nominal_graph(root)
            with GitMetadataPatch():
                manifest = harness.enumerate_closure(root, profile=profile)

        rows = []
        for index, member in enumerate(manifest["closure"]["members"]):
            complete = index == 0
            rows.append({
                "path": member["path"],
                "source_sha256": member["sha256"],
                "status": "Complete" if complete else "Unsupported",
                "phase": "complete" if complete else "parser_result",
                "diagnostic": None if complete else {
                    "code": "UnsupportedSyntax", "message": "unsupported source form",
                    "range": {"start_byte": 0, "end_byte": 0},
                },
                "tree_present": complete,
                "root_present": complete,
                "prefix_acceptance_inferred": False,
                "eager_lexer_inventory": {
                    "invalid_encoding": None, "first_error": None, "first_unsupported": None,
                },
                "node_kinds": {
                    "node_count": 1 if complete else 0,
                    "counts": {"Nop": 1} if complete else {},
                    "ordered_sample": ["Nop"] if complete else [],
                    "sample_truncated": False,
                },
            })
        document = {
            "schema": 2,
            "manifest_sha256": manifest["manifest_sha256"],
            "members": rows,
        }
        harness.validate_candidate_document(manifest, document)

        malformed = json.loads(json.dumps(document))
        malformed["members"][0]["node_kinds"]["node_count"] = 0
        malformed["members"][0]["node_kinds"]["counts"] = {}
        malformed["members"][0]["node_kinds"]["ordered_sample"] = []
        with self.assertRaisesRegex(harness.ClosureError, "complete candidate row has an empty syntax tree"):
            harness.validate_candidate_document(manifest, malformed)

    def test_project_nominal_profile_refuses_legacy_run_before_filesystem_or_child(self):
        profile = harness.PROJECT_NOMINAL_SOURCE_PROFILE
        with tempfile.TemporaryDirectory(prefix="adamas-project-nominal-legacy-run-refusal-") as temp:
            root = Path(temp)
            missing_manifest = root / "must-not-be-read.json"
            output_dir = root / "must-not-be-created"
            mocks = {
                "_load_json": Mock(side_effect=AssertionError("manifest read attempted")),
                "repository_root": Mock(side_effect=AssertionError("repository discovery attempted")),
                "verify_current_inputs": Mock(side_effect=AssertionError("source verification attempted")),
                "_pinned_paths": Mock(side_effect=AssertionError("pinned path resolution attempted")),
                "subprocess.run": Mock(side_effect=AssertionError("child launch attempted")),
                "_atomic_write": Mock(side_effect=AssertionError("output write attempted")),
                "enumerate_closure": Mock(side_effect=AssertionError("source read attempted")),
            }
            with (
                patch.object(harness, "_load_json", mocks["_load_json"]),
                patch.object(harness, "repository_root", mocks["repository_root"]),
                patch.object(harness, "verify_current_inputs", mocks["verify_current_inputs"]),
                patch.object(harness, "_pinned_paths", mocks["_pinned_paths"]),
                patch.object(harness.subprocess, "run", mocks["subprocess.run"]),
                patch.object(harness, "_atomic_write", mocks["_atomic_write"]),
                patch.object(harness, "enumerate_closure", mocks["enumerate_closure"]),
                patch.object(Path, "read_bytes", Mock(side_effect=AssertionError("filesystem read attempted"))),
                patch.object(Path, "mkdir", Mock(side_effect=AssertionError("directory creation attempted"))),
            ):
                with self.assertRaisesRegex(harness.ClosureError, "manifest-only"):
                    harness.run_baseline(missing_manifest, output_dir, root, profile=profile)

                stderr = io.StringIO()
                with redirect_stderr(stderr):
                    status = harness.main([
                        "--profile", profile, "--run",
                        "--manifest", str(missing_manifest), "--output", str(output_dir),
                    ])
                self.assertEqual(status, 2)
                self.assertIn("manifest-only", stderr.getvalue())

            for mock in mocks.values():
                mock.assert_not_called()
            self.assertFalse(missing_manifest.exists())
            self.assertFalse(output_dir.exists())

    def test_depth_first_order_deduplicates_files_but_keeps_each_edge(self):
        with tempfile.TemporaryDirectory(prefix="adamas-closure-graph-") as temp:
            root = Path(temp)
            self.make_root(root, {
                "src/adamas_v2.cr": b'require "./a"\nrequire "./b"\n',
                "src/a.cr": b'require "./shared"\n',
                "src/b.cr": b'require "./shared"\n',
                "src/shared.cr": b"# leaf\n",
            })
            with GitMetadataPatch():
                manifest = harness.enumerate_closure(root, enforce_inventory=False)
            closure = manifest["closure"]
            self.assertEqual([item["path"] for item in closure["members"]], [
                "src/adamas_v2.cr", "src/a.cr", "src/shared.cr", "src/b.cr",
            ])
            self.assertEqual(len(closure["local_edges"]), 4)
            self.assertEqual(closure["local_edges"][3]["to"], "src/shared.cr")

    def test_cycle_aborts_manifest_construction(self):
        with tempfile.TemporaryDirectory(prefix="adamas-closure-cycle-") as temp:
            root = Path(temp)
            self.make_root(root, {
                "src/adamas_v2.cr": b'require "./a"\n',
                "src/a.cr": b'require "./b"\n',
                "src/b.cr": b'require "./a"\n',
            })
            with GitMetadataPatch(), self.assertRaisesRegex(harness.ClosureError, "cycle"):
                harness.enumerate_closure(root, enforce_inventory=False)

    def test_unreviewed_external_requirement_aborts(self):
        with tempfile.TemporaryDirectory(prefix="adamas-closure-external-") as temp:
            root = Path(temp)
            self.make_root(root, {"src/adamas_v2.cr": b'require "mystery_package"\n'})
            with GitMetadataPatch(), self.assertRaisesRegex(harness.ClosureError, "unreviewed bare external"):
                harness.enumerate_closure(root, enforce_inventory=False)

    def test_local_paths_must_be_canonical_and_contained(self):
        with tempfile.TemporaryDirectory(prefix="adamas-closure-path-") as temp:
            root = Path(temp)
            source_root = root / "src"
            (source_root / "nested").mkdir(parents=True)
            owner = source_root / "nested" / "owner.cr"
            owner.write_bytes(b"# owner\n")
            (source_root / "leaf.cr").write_bytes(b"# leaf\n")
            self.assertEqual(
                harness._canonical_source_path(root, owner, "../leaf"),
                (source_root / "leaf.cr").resolve(),
            )
            with self.assertRaisesRegex(harness.ClosureError, "escapes"):
                harness._canonical_source_path(root, owner, "../../outside")
            with self.assertRaisesRegex(harness.ClosureError, "unsupported path syntax"):
                harness._canonical_source_path(root, owner, "../leaf*")

    def test_symlink_source_edge_is_rejected(self):
        with tempfile.TemporaryDirectory(prefix="adamas-closure-symlink-") as temp:
            root = Path(temp)
            source_root = root / "src"
            source_root.mkdir()
            outside = root / "outside.cr"
            outside.write_bytes(b"# outside\n")
            link = source_root / "link.cr"
            try:
                link.symlink_to(outside)
            except (OSError, NotImplementedError):
                self.skipTest("symlink creation is unavailable")
            owner = source_root / "owner.cr"
            owner.write_bytes(b"# owner\n")
            with self.assertRaisesRegex(harness.ClosureError, "symlink"):
                harness._canonical_source_path(root, owner, "./link")

    def test_denominator_and_byte_caps_abort_instead_of_filtering(self):
        with tempfile.TemporaryDirectory(prefix="adamas-closure-member-cap-accepted-") as temp:
            root = Path(temp)
            requires = "".join(f'require "./f{index}"\n' for index in range(49))
            files = {"src/adamas_v2.cr": requires.encode()}
            files.update({f"src/f{index}.cr": b"# leaf\n" for index in range(49)})
            self.make_root(root, files)
            with GitMetadataPatch():
                manifest = harness.enumerate_closure(root, enforce_inventory=False)
            self.assertEqual(manifest["closure"]["counts"]["members"], 50)

        with tempfile.TemporaryDirectory(prefix="adamas-closure-member-cap-rejected-") as temp:
            root = Path(temp)
            requires = "".join(f'require "./f{index}"\n' for index in range(50))
            files = {"src/adamas_v2.cr": requires.encode()}
            files.update({f"src/f{index}.cr": b"# leaf\n" for index in range(50)})
            self.make_root(root, files)
            with GitMetadataPatch(), self.assertRaisesRegex(harness.ClosureError, "denominator"):
                harness.enumerate_closure(root, enforce_inventory=False)

        with tempfile.TemporaryDirectory(prefix="adamas-closure-legacy-52-members-") as temp:
            root = Path(temp)
            requires = "".join(f'require "./f{index}"\n' for index in range(51))
            files = {"src/adamas_v2.cr": requires.encode()}
            files.update({f"src/f{index}.cr": b"# leaf\n" for index in range(51)})
            self.make_root(root, files)
            with GitMetadataPatch(), self.assertRaisesRegex(harness.ClosureError, "50 member denominator"):
                harness.enumerate_closure(root)

        with tempfile.TemporaryDirectory(prefix="adamas-closure-byte-cap-") as temp:
            root = Path(temp)
            requires = "".join(f'require "./f{index}"\n' for index in range(8))
            files = {"src/adamas_v2.cr": requires.encode()}
            files.update({f"src/f{index}.cr": b"#" + b"x" * 65535 for index in range(8)})
            self.make_root(root, files)
            with GitMetadataPatch(), self.assertRaisesRegex(harness.ClosureError, "closure exceeds"):
                harness.enumerate_closure(root, enforce_inventory=False)

    def test_legacy_profile_keeps_its_schema1_shape_and_caps(self):
        with tempfile.TemporaryDirectory(prefix="adamas-closure-legacy-profile-") as temp:
            root = Path(temp)
            local = [f'require "./f{index}"\n' for index in range(49)]
            local.extend(['require "./f0"\n'] * 5)
            names = ["digest/sha256", "file_utils", "json", "set", "sync/mutex"]
            external = [f'require "{name}"\n' for name in names]
            external.extend([f'require "{names[0]}"\n', f'require "{names[1]}"\n'])
            files = {"src/adamas_v2.cr": "".join(local + external).encode()}
            files.update({f"src/f{index}.cr": b"# leaf\n" for index in range(49)})
            self.make_root(root, files)
            with GitMetadataPatch():
                manifest = harness.enumerate_closure(root)
            harness.validate_manifest_document(manifest)

        counts = manifest["closure"]["counts"]
        self.assertEqual(manifest["schema"], 1)
        self.assertNotIn("profile", manifest)
        self.assertEqual(
            (counts["members"], counts["local_edges"], counts["external_edges"], counts["external_names"]),
            (50, 54, 7, 5),
        )
        self.assertEqual(manifest["limits"]["members"], 50)
        self.assertEqual(manifest["limits"]["source_bytes_total"], 512 * 1024)

    def test_case_profile_is_explicit_and_keeps_legacy_default_fail_closed(self):
        profile = harness.CASE_WHEN_PROFILE
        self.assertEqual(profile, "case-when-v1")
        self.assertEqual(
            harness.SOURCE_CLOSURE_PROFILES[profile],
            {
                "schema": 2,
                "members": 52,
                "local_edges": 56,
                "external_edges": 7,
                "external_names": 5,
                "max_closure_bytes": 557_056,
                "ready": True,
            },
        )
        self.assertEqual(harness.DEFAULT_PROFILE, "source-closure-v1")
        # The current live source set is captured only by the nominal-constant
        # profile; these historical profiles must fail closed on its growth.
        with self.assertRaisesRegex(harness.ClosureError, "source closure exceeds 524288 byte total cap"):
            harness.enumerate_closure(ROOT)
        with self.assertRaisesRegex(
            harness.ClosureError,
            r"source closure exceeds (?:557056 byte total cap|immutable 52 member denominator)",
        ):
            harness.enumerate_closure(ROOT, profile=profile)

        with tempfile.TemporaryDirectory(prefix="adamas-closure-case-profile-") as temp:
            root = Path(temp)
            local = [f'require "./f{index}"\n' for index in range(51)]
            local.extend(['require "./f0"\n'] * 5)
            names = ["digest/sha256", "file_utils", "json", "set", "sync/mutex"]
            external = [f'require "{name}"\n' for name in names]
            external.extend([f'require "{names[0]}"\n', f'require "{names[1]}"\n'])
            files = {"src/adamas_v2.cr": "".join(local + external).encode()}
            files.update({f"src/f{index}.cr": b"# leaf\n" for index in range(51)})
            self.make_root(root, files)
            with GitMetadataPatch():
                manifest = harness.enumerate_closure(root, profile=profile)
        harness.validate_manifest_document(manifest, profile=profile)
        counts = manifest["closure"]["counts"]
        self.assertEqual(
            (counts["members"], counts["local_edges"], counts["external_edges"], counts["external_names"]),
            (52, 56, 7, 5),
        )
        member_bytes = [member["bytes"] for member in manifest["closure"]["members"]]
        self.assertEqual(counts["source_bytes"], sum(member_bytes))
        self.assertTrue(all(0 <= size <= 65_536 for size in member_bytes))
        self.assertLessEqual(counts["source_bytes"], 557_056)
        self.assertEqual(manifest["schema"], 2)
        self.assertEqual(manifest["profile"], profile)
        self.assertEqual(manifest["limits"]["members"], 52)
        self.assertEqual(manifest["limits"]["source_bytes_total"], 557_056)
        with self.assertRaisesRegex(harness.ClosureError, "unsupported source-closure manifest schema"):
            harness.validate_manifest_document(manifest)

        wrong_profile = dict(manifest)
        wrong_profile["profile"] = harness.DEFAULT_PROFILE
        with self.assertRaisesRegex(harness.ClosureError, "profile does not match"):
            harness.validate_manifest_document(wrong_profile, profile=profile)

    def test_property_profile_is_explicit_schema2_with_its_own_source_envelope(self):
        profile = harness.PROPERTY_NOMINAL_PROFILE
        self.assertEqual(profile, "property-nominal-54-source-v1")
        self.assertEqual(
            harness.SOURCE_CLOSURE_PROFILES[profile],
            {
                "schema": 2,
                "members": 54,
                "local_edges": 58,
                "external_edges": 7,
                "external_names": 5,
                "max_closure_bytes": 589_824,
                "ready": True,
            },
        )
        self.assertEqual(harness.MAX_MEMBERS, 50)
        self.assertEqual(harness.DEFAULT_PROFILE, "source-closure-v1")
        self.assertEqual(harness.CASE_WHEN_PROFILE, "case-when-v1")

        # Preserve the historical 54-source contract on a synthetic graph.
        # The live tree has since grown to 56 members and must use its own
        # isolated profile rather than being treated as this old denominator.
        with tempfile.TemporaryDirectory(prefix="adamas-property-closure-historical-54-") as temp:
            root = Path(temp)
            local = [f'require "./f{index}"\n' for index in range(53)]
            local.extend(['require "./f0"\n'] * 5)
            names = ["digest/sha256", "file_utils", "json", "set", "sync/mutex"]
            external = [f'require "{name}"\n' for name in names]
            external.extend([f'require "{names[0]}"\n', f'require "{names[1]}"\n'])
            files = {"src/adamas_v2.cr": "".join(local + external).encode()}
            files.update({f"src/f{index}.cr": b"# historical source\n" for index in range(53)})
            self.make_root(root, files)
            with GitMetadataPatch():
                manifest = harness.enumerate_closure(root, profile=profile)

        harness.validate_manifest_document(manifest, profile=profile)
        counts = manifest["closure"]["counts"]
        self.assertEqual(
            (counts["members"], counts["local_edges"], counts["external_edges"], counts["external_names"]),
            (54, 58, 7, 5),
        )
        member_sizes = [member["bytes"] for member in manifest["closure"]["members"]]
        self.assertEqual(counts["source_bytes"], sum(member_sizes))
        self.assertLessEqual(max(member_sizes), 65_536)
        self.assertLessEqual(counts["source_bytes"], 589_824)
        self.assertEqual(manifest["schema"], 2)
        self.assertEqual(manifest["profile"], profile)
        self.assertEqual(manifest["limits"]["members"], 54)
        self.assertEqual(manifest["limits"]["source_bytes_total"], 589_824)
        with self.assertRaisesRegex(harness.ClosureError, "profile does not match"):
            harness.validate_manifest_document(manifest, profile=harness.CASE_WHEN_PROFILE)

    def test_nominal_constant_profile_accepts_the_reviewed_56_source_contract(self):
        profile = harness.NOMINAL_CONSTANT_PROFILE
        self.assertEqual(profile, "nominal-constant-56-source-v1")
        self.assertEqual(
            harness.SOURCE_CLOSURE_PROFILES[profile],
            {
                "schema": 2,
                "members": 56,
                "local_edges": 60,
                "external_edges": 7,
                "external_names": 5,
                "max_closure_bytes": 614_400,
                "ready": True,
            },
        )
        self.assertEqual(harness.MAX_SOURCE_BYTES, 65_536)
        self.assertEqual(harness.NOMINAL_CONSTANT_MAX_CLOSURE_BYTES, 614_400)

        with tempfile.TemporaryDirectory(prefix="adamas-nominal-constant-closure-56-") as temp:
            root = Path(temp)
            local = [f'require "./f{index}"\n' for index in range(55)]
            local.extend(['require "./f0"\n'] * 5)
            names = ["digest/sha256", "file_utils", "json", "set", "sync/mutex"]
            external = [f'require "{name}"\n' for name in names]
            external.extend([f'require "{names[0]}"\n', f'require "{names[1]}"\n'])
            files = {"src/adamas_v2.cr": "".join(local + external).encode()}
            files.update({f"src/f{index}.cr": b"# current source\n" for index in range(55)})
            self.make_root(root, files)
            with GitMetadataPatch():
                manifest = harness.enumerate_closure(root, profile=profile)

            root_file = root / "src/adamas_v2.cr"
            root_file.write_bytes(root_file.read_bytes() + b'require "./f55"\n')
            (root / "src/f55.cr").write_bytes(b"# outside denominator\n")
            with GitMetadataPatch(), self.assertRaisesRegex(
                harness.ClosureError, "immutable 56 member denominator"
            ):
                harness.enumerate_closure(root, profile=profile, enforce_inventory=False)

        harness.validate_manifest_document(manifest, profile=profile)
        counts = manifest["closure"]["counts"]
        self.assertEqual(
            (counts["members"], counts["local_edges"], counts["external_edges"], counts["external_names"]),
            (56, 60, 7, 5),
        )
        member_sizes = [member["bytes"] for member in manifest["closure"]["members"]]
        self.assertEqual(counts["source_bytes"], sum(member_sizes))
        self.assertLessEqual(max(member_sizes), 65_536)
        self.assertLessEqual(counts["source_bytes"], 614_400)
        self.assertEqual(manifest["schema"], 2)
        self.assertEqual(manifest["profile"], profile)
        self.assertEqual(manifest["limits"]["members"], 56)
        self.assertEqual(manifest["limits"]["source_bytes_each"], 65_536)
        self.assertEqual(manifest["limits"]["source_bytes_total"], 614_400)

    def test_nominal_constant_profile_enforces_aggregate_byte_cap(self):
        profile = harness.NOMINAL_CONSTANT_PROFILE
        with tempfile.TemporaryDirectory(prefix="adamas-nominal-constant-closure-byte-cap-") as temp:
            root = Path(temp)
            local = [f'require "./f{index}"\n' for index in range(55)]
            local.extend(['require "./f0"\n'] * 5)
            files = {"src/adamas_v2.cr": "".join(local).encode()}
            files.update({f"src/f{index}.cr": b"#" + b"x" * 11_999 for index in range(55)})
            self.make_root(root, files)
            with GitMetadataPatch(), self.assertRaisesRegex(
                harness.ClosureError, "source closure exceeds 614400 byte total cap"
            ):
                harness.enumerate_closure(root, profile=profile, enforce_inventory=False)

    def test_nominal_constant_profile_is_independent_and_preserves_historical_profiles(self):
        def contract(profile):
            config = harness.SOURCE_CLOSURE_PROFILES[profile]
            return (
                config["schema"], config["members"], config["local_edges"],
                config["external_edges"], config["external_names"],
                config["max_closure_bytes"], config["ready"],
            )

        self.assertEqual(contract(harness.DEFAULT_PROFILE), (1, 50, 54, 7, 5, 524_288, True))
        self.assertEqual(contract(harness.CASE_WHEN_PROFILE), (2, 52, 56, 7, 5, 557_056, True))
        self.assertEqual(contract(harness.PROPERTY_NOMINAL_PROFILE), (2, 54, 58, 7, 5, 589_824, True))
        self.assertEqual(contract(harness.NOMINAL_CONSTANT_PROFILE), (2, 56, 60, 7, 5, 614_400, True))

        self.assertEqual(harness.MAX_MEMBERS, 50)
        self.assertEqual(harness.DEFAULT_PROFILE, "source-closure-v1")

    def test_union_type_profile_has_its_own_ready_schema2_contract(self):
        profile = harness.UNION_TYPE_PROFILE
        self.assertEqual(profile, "union-type-57-source-v1")
        config = harness.SOURCE_CLOSURE_PROFILES[profile]
        self.assertEqual(
            {key: value for key, value in config.items() if key != "ready"},
            {
                "schema": 2,
                "members": 57,
                "local_edges": 61,
                "external_edges": 7,
                "external_names": 5,
                "max_closure_bytes": 655_360,
            },
        )
        self.assertTrue(config["ready"])
        self.assertEqual(harness.MAX_MEMBERS, 50)
        self.assertEqual(harness.MAX_SOURCE_BYTES, 65_536)
        self.assertEqual(harness.MAX_CAPTURE_BYTES, 1024 * 1024)
        self.assertEqual(harness.ADAPTER_TIMEOUT_SECONDS, 120)
        self.assertEqual(harness.NOMINAL_CONSTANT_PROFILE, "nominal-constant-56-source-v1")
        self.assertEqual(
            harness.SOURCE_CLOSURE_PROFILES[harness.NOMINAL_CONSTANT_PROFILE]["max_closure_bytes"],
            614_400,
        )

        # Exercise the reviewed graph contract for the isolated union profile.
        with tempfile.TemporaryDirectory(prefix="adamas-union-closure-contract-57-") as temp:
            root = Path(temp)
            local = [f'require "./f{index}"\n' for index in range(56)]
            local.extend(['require "./f0"\n'] * 5)
            names = ["digest/sha256", "file_utils", "json", "set", "sync/mutex"]
            external = [f'require "{name}"\n' for name in names]
            external.extend([f'require "{names[0]}"\n', f'require "{names[1]}"\n'])
            files = {"src/adamas_v2.cr": "".join(local + external).encode()}
            files.update({f"src/f{index}.cr": b"# union type source\n" for index in range(56)})
            self.make_root(root, files)
            with GitMetadataPatch():
                manifest = harness.enumerate_closure(root, profile=profile)
                harness.validate_manifest_document(manifest, profile=profile)
        counts = manifest["closure"]["counts"]
        self.assertEqual(
            (counts["members"], counts["local_edges"], counts["external_edges"], counts["external_names"]),
            (57, 61, 7, 5),
        )
        self.assertEqual(counts["source_bytes"], sum(row["bytes"] for row in manifest["closure"]["members"]))
        self.assertEqual(manifest["limits"]["source_bytes_each"], 65_536)
        self.assertEqual(manifest["limits"]["source_bytes_total"], 655_360)
        self.assertEqual(manifest["profile"], profile)

    def test_union_type_profile_output_root_is_isolated_and_ready(self):
        profile = harness.UNION_TYPE_PROFILE
        with tempfile.TemporaryDirectory(prefix="adamas-union-closure-roots-") as temp:
            root = Path(temp)
            union_root = (
                root / ".cache/oracle/verification/union-type-design/preparation/source-closure"
            ).resolve()
            nominal_root = (
                root / ".cache/oracle/verification/nominal-constant-design/preparation/source-closure"
            ).resolve()
            self.assertTrue(harness.SOURCE_CLOSURE_PROFILES[profile]["ready"])
            self.assertEqual(harness._allowed_output_roots(root, profile), (union_root,))
            self.assertNotEqual(harness._allowed_output_roots(root, profile), (nominal_root,))

            enumerate_closure = Mock(side_effect=AssertionError("enumeration must not run"))
            atomic_write = Mock(side_effect=AssertionError("output must not be written"))
            stderr = io.StringIO()
            with (
                patch.object(harness, "repository_root", return_value=root),
                patch.object(harness, "enumerate_closure", enumerate_closure),
                patch.object(harness, "_atomic_write", atomic_write),
                redirect_stderr(stderr),
            ):
                status = harness.main([
                    "--profile", profile,
                    "--manifest-only", "--output", str(nominal_root / "manifest.json"),
                ])
            self.assertEqual(status, 2)
            self.assertIn("manifest output must remain", stderr.getvalue())
            enumerate_closure.assert_not_called()
            atomic_write.assert_not_called()
            self.assertFalse((nominal_root / "manifest.json").exists())

    def test_union_type_profile_enforces_its_aggregate_cap(self):
        profile = harness.UNION_TYPE_PROFILE
        with tempfile.TemporaryDirectory(prefix="adamas-union-closure-byte-cap-") as temp:
            root = Path(temp)
            local = [f'require "./f{index}"\n' for index in range(56)]
            local.extend(['require "./f0"\n'] * 5)
            files = {"src/adamas_v2.cr": "".join(local).encode()}
            files.update({f"src/f{index}.cr": b"#" + b"x" * 11_999 for index in range(56)})
            self.make_root(root, files)
            with patch.dict(harness.SOURCE_CLOSURE_PROFILES[profile], {"ready": True}), GitMetadataPatch(), self.assertRaisesRegex(
                harness.ClosureError, "source closure exceeds 655360 byte total cap"
            ):
                harness.enumerate_closure(root, profile=profile, enforce_inventory=False)

    def test_visibility_receiver_method_profile_isolated_schema2_contract(self):
        profile = harness.VISIBILITY_RECEIVER_METHOD_PROFILE
        self.assertEqual(profile, "visibility-receiver-method-source-v1")
        self.assertEqual(
            harness.SOURCE_CLOSURE_PROFILES[profile],
            {
                "schema": 2,
                "members": 58,
                "local_edges": 62,
                "external_edges": 7,
                "external_names": 5,
                "max_closure_bytes": 692_224,
                "ready": True,
            },
        )
        self.assertEqual(harness.DEFAULT_PROFILE, "source-closure-v1")
        self.assertEqual(harness.POSTFIX_INDEX_READ_PROFILE, "postfix-index-read-source-v1")
        self.assertEqual(harness.SOURCE_CLOSURE_PROFILES[harness.POSTFIX_INDEX_READ_PROFILE]["members"], 58)

        with tempfile.TemporaryDirectory(prefix="adamas-visibility-receiver-closure-58-") as temp:
            root = Path(temp)
            local = [f'require "./f{index}"\n' for index in range(57)]
            local.extend(['require "./f0"\n'] * 5)
            names = ["digest/sha256", "file_utils", "json", "set", "sync/mutex"]
            external = [f'require "{name}"\n' for name in names]
            external.extend([f'require "{names[0]}"\n', f'require "{names[1]}"\n'])
            files = {"src/adamas_v2.cr": "".join(local + external).encode()}
            files.update({f"src/f{index}.cr": b"# visibility receiver source\n" for index in range(57)})
            self.make_root(root, files)
            with GitMetadataPatch():
                manifest = harness.enumerate_closure(root, profile=profile)

        harness.validate_manifest_document(manifest, profile=profile)
        counts = manifest["closure"]["counts"]
        self.assertEqual(
            (counts["members"], counts["local_edges"], counts["external_edges"], counts["external_names"]),
            (58, 62, 7, 5),
        )
        self.assertLessEqual(counts["source_bytes"], 692_224)
        self.assertEqual(manifest["schema"], 2)
        self.assertEqual(manifest["profile"], profile)

    def test_visibility_receiver_class_variable_profile_is_a_separate_59_member_contract(self):
        profile = harness.VISIBILITY_RECEIVER_CLASS_VARIABLE_PROFILE
        self.assertEqual(profile, "visibility-receiver-class-variable-source-v1")
        self.assertEqual(
            harness.SOURCE_CLOSURE_PROFILES[profile],
            {
                "schema": 2,
                "members": 59,
                "local_edges": 63,
                "external_edges": 7,
                "external_names": 5,
                "max_closure_bytes": 692_224,
                "ready": True,
            },
        )
        self.assertEqual(harness.SOURCE_CLOSURE_PROFILES[harness.VISIBILITY_RECEIVER_METHOD_PROFILE]["members"], 58)
        self.assertEqual(harness.SOURCE_CLOSURE_PROFILES[harness.VISIBILITY_RECEIVER_METHOD_PROFILE]["local_edges"], 62)
        self.assertEqual(harness.SOURCE_CLOSURE_PROFILES[harness.POSTFIX_INDEX_READ_PROFILE]["members"], 58)
        self.assertEqual(harness.MAX_MEMBERS, 50)

        with tempfile.TemporaryDirectory(prefix="adamas-visibility-classvar-closure-59-") as temp:
            root = Path(temp)
            local = [f'require "./f{index}"\n' for index in range(58)]
            local.extend(['require "./f0"\n'] * 5)
            names = ["digest/sha256", "file_utils", "json", "set", "sync/mutex"]
            external = [f'require "{name}"\n' for name in names]
            external.extend([f'require "{names[0]}"\n', f'require "{names[1]}"\n'])
            files = {"src/adamas_v2.cr": "".join(local + external).encode()}
            files.update({f"src/f{index}.cr": b"# visibility receiver class-variable source\n" for index in range(58)})
            self.make_root(root, files)
            with GitMetadataPatch():
                manifest = harness.enumerate_closure(root, profile=profile)

        harness.validate_manifest_document(manifest, profile=profile)
        counts = manifest["closure"]["counts"]
        self.assertEqual(
            (counts["members"], counts["local_edges"], counts["external_edges"], counts["external_names"]),
            (59, 63, 7, 5),
        )
        self.assertLessEqual(counts["source_bytes"], 692_224)
        self.assertEqual(manifest["schema"], 2)
        self.assertEqual(manifest["profile"], profile)
        with self.assertRaisesRegex(harness.ClosureError, "profile does not match"):
            harness.validate_manifest_document(manifest, profile=harness.VISIBILITY_RECEIVER_METHOD_PROFILE)

    def test_visibility_receiver_class_variable_profile_keeps_actual_adapter_inputs(self):
        with tempfile.TemporaryDirectory(prefix="adamas-visibility-classvar-inputs-") as temp:
            root = Path(temp)
            for relative in harness.BASELINE_INPUT_PATHS:
                path = root / relative
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(b"input\n")
            for pattern in harness.BASELINE_INPUT_GLOBS:
                path = root / pattern.replace("*", "sample")
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(b"fixture\n")
            legacy = harness._baseline_input_identity(root)
            selected = harness._baseline_input_identity(
                root, profile=harness.VISIBILITY_RECEIVER_CLASS_VARIABLE_PROFILE
            )
        self.assertEqual(selected, legacy)

    def test_visibility_receiver_class_variable_profile_output_root_is_isolated(self):
        profile = harness.VISIBILITY_RECEIVER_CLASS_VARIABLE_PROFILE
        with tempfile.TemporaryDirectory(prefix="adamas-visibility-classvar-closure-roots-") as temp:
            root = Path(temp)
            new_root = (
                root / ".cache/oracle/verification/visibility-receiver-class-variable-design/preparation/source-closure"
            ).resolve()
            legacy_root = (
                root / ".cache/oracle/verification/visibility-receiver-method-design/preparation/source-closure"
            ).resolve()
            self.assertEqual(harness._allowed_output_roots(root, profile), (new_root,))
            self.assertNotEqual(harness._allowed_output_roots(root, profile), (legacy_root,))

    def test_receiver_shorthand_profile_has_an_independent_exact_61_member_contract(self):
        profile = harness.RECEIVER_SHORTHAND_SOURCE_PROFILE
        self.assertEqual(profile, "receiver-shorthand-source-v1")
        self.assertEqual(
            harness.SOURCE_CLOSURE_PROFILES[profile],
            {
                "schema": 2,
                "members": 61,
                "local_edges": 65,
                "external_edges": 7,
                "external_names": 5,
                "max_closure_bytes": 692_224,
                "ready": True,
            },
        )
        # Adding a new profile must not repin the existing class-variable
        # profile or any earlier member denominator.
        self.assertEqual(
            harness.SOURCE_CLOSURE_PROFILES[harness.VISIBILITY_RECEIVER_CLASS_VARIABLE_PROFILE],
            {
                "schema": 2,
                "members": 59,
                "local_edges": 63,
                "external_edges": 7,
                "external_names": 5,
                "max_closure_bytes": 692_224,
                "ready": True,
            },
        )
        self.assertEqual(harness.SOURCE_CLOSURE_PROFILES[harness.VISIBILITY_RECEIVER_METHOD_PROFILE]["members"], 58)
        self.assertEqual(harness.SOURCE_CLOSURE_PROFILES[harness.POSTFIX_INDEX_READ_PROFILE]["members"], 58)

        with tempfile.TemporaryDirectory(prefix="adamas-receiver-shorthand-closure-61-") as temp:
            root = Path(temp)
            local = [f'require "./f{index}"\n' for index in range(60)]
            local.extend(['require "./f0"\n'] * 5)
            names = ["digest/sha256", "file_utils", "json", "set", "sync/mutex"]
            external = [f'require "{name}"\n' for name in names]
            external.extend([f'require "{names[0]}"\n', f'require "{names[1]}"\n'])
            files = {"src/adamas_v2.cr": "".join(local + external).encode()}
            files.update({f"src/f{index}.cr": b"# receiver shorthand source\n" for index in range(60)})
            self.make_root(root, files)
            with GitMetadataPatch():
                manifest = harness.enumerate_closure(root, profile=profile)

        harness.validate_manifest_document(manifest, profile=profile)
        counts = manifest["closure"]["counts"]
        self.assertEqual(
            (counts["members"], counts["local_edges"], counts["external_edges"], counts["external_names"]),
            (61, 65, 7, 5),
        )
        self.assertLessEqual(counts["source_bytes"], 692_224)
        self.assertEqual(manifest["schema"], 2)
        self.assertEqual(manifest["profile"], profile)
        with self.assertRaisesRegex(harness.ClosureError, "profile does not match"):
            harness.validate_manifest_document(
                manifest,
                profile=harness.VISIBILITY_RECEIVER_CLASS_VARIABLE_PROFILE,
            )

    def test_receiver_shorthand_profile_output_root_is_its_own_preparation_directory(self):
        profile = harness.RECEIVER_SHORTHAND_SOURCE_PROFILE
        with tempfile.TemporaryDirectory(prefix="adamas-receiver-shorthand-closure-roots-") as temp:
            root = Path(temp)
            expected = (
                root / ".cache/oracle/verification/visibility-receiver-class-variable-design/preparation/receiver-shorthand-source-closure-green"
            ).resolve()
            historical = (
                root / ".cache/oracle/verification/visibility-receiver-class-variable-design/preparation/source-closure"
            ).resolve()
            self.assertEqual(harness._allowed_output_roots(root, profile), (expected,))
            self.assertNotEqual(harness._allowed_output_roots(root, profile), (historical,))

    def test_visibility_receiver_method_profile_output_root_is_isolated(self):
        profile = harness.VISIBILITY_RECEIVER_METHOD_PROFILE
        with tempfile.TemporaryDirectory(prefix="adamas-visibility-receiver-closure-roots-") as temp:
            root = Path(temp)
            visibility_root = (
                root / ".cache/oracle/verification/visibility-receiver-method-design/preparation/source-closure"
            ).resolve()
            postfix_root = (
                root / ".cache/oracle/verification/postfix-index-read-design/preparation/source-closure"
            ).resolve()
            self.assertEqual(harness._allowed_output_roots(root, profile), (visibility_root,))
            self.assertNotEqual(harness._allowed_output_roots(root, profile), (postfix_root,))
            self.assertTrue((visibility_root / "runs" / "fresh").resolve().is_relative_to(visibility_root))
            self.assertFalse((postfix_root / "runs" / "old").resolve().is_relative_to(visibility_root))

    def test_property_profile_output_root_is_isolated_and_resolves_symlinks(self):
        with tempfile.TemporaryDirectory(prefix="adamas-property-closure-roots-") as temp:
            root = Path(temp)
            property_root = (
                root / ".cache/oracle/verification/property-nominal-member-design/preparation/source-closure"
            ).resolve()
            case_root = (root / ".cache/oracle/verification/case-when-design/closure").resolve()
            default_roots = tuple((root / relative).resolve() for relative in (
                ".cache/oracle/verification/bootstrap-source-inventory",
                ".cache/oracle/verification/nil-predicate-integration",
                ".cache/oracle/verification/nilable-cast-integration",
                ".cache/oracle/verification/class-variable-call-block-implementation/closure",
            ))
            self.assertEqual(harness._allowed_output_roots(root, harness.PROPERTY_NOMINAL_PROFILE), (property_root,))
            self.assertEqual(harness._allowed_output_roots(root, harness.CASE_WHEN_PROFILE), (case_root,))
            self.assertEqual(harness._allowed_output_roots(root, harness.DEFAULT_PROFILE), default_roots)

            def admitted(path: Path, allowed: tuple[Path, ...]) -> bool:
                resolved = path.resolve()
                return any(resolved == base or base in resolved.parents for base in allowed)

            self.assertTrue(admitted(property_root / "runs" / "fresh", (property_root,)))
            self.assertFalse(admitted(case_root / "runs" / "old", (property_root,)))
            self.assertFalse(admitted(default_roots[0] / "old", (property_root,)))

            outside = root / "outside"
            outside.mkdir()
            property_root.mkdir(parents=True)
            escaped = property_root / "escaped"
            try:
                escaped.symlink_to(outside, target_is_directory=True)
            except (OSError, NotImplementedError):
                self.skipTest("symlink creation is unavailable")
            self.assertFalse(admitted(escaped / "manifest.json", (property_root,)))

            enumerate_closure = Mock(side_effect=AssertionError("enumeration must not run"))
            atomic_write = Mock(side_effect=AssertionError("output must not be written"))
            stderr = io.StringIO()
            with (
                patch.object(harness, "repository_root", return_value=root),
                patch.object(harness, "enumerate_closure", enumerate_closure),
                patch.object(harness, "_atomic_write", atomic_write),
                redirect_stderr(stderr),
            ):
                status = harness.main([
                    "--profile", harness.PROPERTY_NOMINAL_PROFILE,
                    "--manifest-only", "--output", str(escaped / "manifest.json"),
                ])
            self.assertEqual(status, 2)
            self.assertIn("manifest output must remain", stderr.getvalue())
            enumerate_closure.assert_not_called()
            atomic_write.assert_not_called()
            self.assertFalse((escaped / "manifest.json").exists())

    def test_nominal_constant_profile_output_root_is_isolated_and_resolves_symlinks(self):
        with tempfile.TemporaryDirectory(prefix="adamas-nominal-constant-closure-roots-") as temp:
            root = Path(temp)
            nominal_root = (
                root / ".cache/oracle/verification/nominal-constant-design/preparation/source-closure"
            ).resolve()
            property_root = (
                root / ".cache/oracle/verification/property-nominal-member-design/preparation/source-closure"
            ).resolve()
            case_root = (root / ".cache/oracle/verification/case-when-design/closure").resolve()
            default_root = (root / ".cache/oracle/verification/bootstrap-source-inventory").resolve()
            self.assertEqual(
                harness._allowed_output_roots(root, harness.NOMINAL_CONSTANT_PROFILE),
                (nominal_root,),
            )

            def admitted(path: Path) -> bool:
                resolved = path.resolve()
                return resolved == nominal_root or nominal_root in resolved.parents

            self.assertTrue(admitted(nominal_root / "runs" / "fresh" / "manifest.json"))
            self.assertFalse(admitted(property_root / "runs" / "old" / "manifest.json"))
            self.assertFalse(admitted(case_root / "runs" / "old" / "manifest.json"))
            self.assertFalse(admitted(default_root / "old" / "manifest.json"))

            outside = root / "outside"
            outside.mkdir()
            nominal_root.mkdir(parents=True)
            escaped = nominal_root / "escaped"
            try:
                escaped.symlink_to(outside, target_is_directory=True)
            except (OSError, NotImplementedError):
                self.skipTest("symlink creation is unavailable")
            self.assertFalse(admitted(escaped / "manifest.json"))

            enumerate_closure = Mock(side_effect=AssertionError("enumeration must not run"))
            atomic_write = Mock(side_effect=AssertionError("output must not be written"))
            stderr = io.StringIO()
            with (
                patch.object(harness, "repository_root", return_value=root),
                patch.object(harness, "enumerate_closure", enumerate_closure),
                patch.object(harness, "_atomic_write", atomic_write),
                redirect_stderr(stderr),
            ):
                status = harness.main([
                    "--profile", harness.NOMINAL_CONSTANT_PROFILE,
                    "--manifest-only", "--output", str(escaped / "manifest.json"),
                ])
            self.assertEqual(status, 2)
            self.assertIn("manifest output must remain", stderr.getvalue())
            enumerate_closure.assert_not_called()
            atomic_write.assert_not_called()
            self.assertFalse((escaped / "manifest.json").exists())

    def test_git_metadata_preserves_first_unstaged_path_and_later_dirty_paths(self):
        status = " M src/adamas_v2.cr\n?? src/lex_scan_candidate.cr\n"
        members = [{"path": "src/adamas_v2.cr"}, {"path": "src/lex_scan_candidate.cr"}]
        with tempfile.TemporaryDirectory(prefix="adamas-closure-git-metadata-") as temp:
            with GitMetadataPatch(status_output=status):
                metadata = harness._git_metadata(Path(temp), members)
        self.assertEqual(
            metadata["dirty_source_paths"],
            ["src/adamas_v2.cr", "src/lex_scan_candidate.cr"],
        )


class AdapterDocumentTests(unittest.TestCase):
    def setUp(self):
        self.manifest = {
            "manifest_sha256": "m" * 64,
            "closure": {"members": [{"path": "src/a.cr", "bytes": 5, "sha256": "a" * 64}]},
        }

    def test_candidate_complete_and_parser_rejection_documents_validate(self):
        complete = {"schema": 1, "manifest_sha256": "m" * 64, "members": [candidate_row()]}
        harness.validate_candidate_document(self.manifest, complete)
        unsupported = candidate_row(status="Unsupported", phase="parser")
        rejected = {"schema": 1, "manifest_sha256": "m" * 64, "members": [unsupported]}
        harness.validate_candidate_document(self.manifest, rejected)

    def test_candidate_rejects_hidden_phase_null_range_negative_and_false_kind_claims(self):
        attacks = []
        row = candidate_row(status="Unsupported", phase="complete")
        attacks.append(row)
        row = candidate_row(status="Unsupported", phase="parser")
        row["diagnostic"]["range"] = None
        attacks.append(row)
        row = candidate_row(status="Unsupported", phase="parser")
        row["node_kinds"]["node_count"] = -7
        attacks.append(row)
        row = candidate_row(status="Unsupported", phase="parser")
        row["node_kinds"] = {"node_count": 1, "counts": {"Nop": 1}, "ordered_sample": ["Nop"], "sample_truncated": False}
        attacks.append(row)
        row = candidate_row()
        row["node_kinds"] = {"node_count": 0, "counts": {}, "ordered_sample": [], "sample_truncated": False}
        attacks.append(row)
        for attacked in attacks:
            document = {"schema": 1, "manifest_sha256": "m" * 64, "members": [attacked]}
            with self.subTest(row=attacked), self.assertRaises(harness.ClosureError):
                harness.validate_candidate_document(self.manifest, document)

    def test_candidate_requires_selected_eager_gate_diagnostics_and_complete_parser_gate(self):
        attacks = []
        row = candidate_row()
        row["lexical_gate"]["selected"] = "lex_error"
        attacks.append(row)
        row = candidate_row()
        row["lexical_gate"]["selected"] = "lex_error"
        row["lexical_gate"]["first_error"] = {
            "code": "LexicalError", "message": "bad token", "range": None,
        }
        attacks.append(row)
        row = candidate_row()
        row["lexical_gate"]["selected"] = "invalid_encoding"
        attacks.append(row)
        row = candidate_row(status="Unsupported", phase="eager_lexer")
        row["lexical_gate"]["selected"] = "lex_unsupported"
        row["lexical_gate"]["first_error"] = {
            "code": "LexicalError", "message": "unexpected lexical error", "range": {"start_byte": 0, "end_byte": 1},
        }
        attacks.append(row)
        for attacked in attacks:
            document = {"schema": 1, "manifest_sha256": "m" * 64, "members": [attacked]}
            with self.subTest(row=attacked), self.assertRaises(harness.ClosureError):
                harness.validate_candidate_document(self.manifest, document)

        valid = candidate_row(status="Unsupported", phase="eager_lexer")
        valid["lexical_gate"]["selected"] = "lex_unsupported"
        valid["lexical_gate"]["first_unsupported"] = {
            "code": "UnsupportedToken", "message": "unsupported", "range": {"start_byte": 0, "end_byte": 1},
        }
        document = {"schema": 1, "manifest_sha256": "m" * 64, "members": [valid]}
        harness.validate_candidate_document(self.manifest, document)

    def test_candidate_preserves_lower_priority_unsupported_after_lex_error(self):
        # The lossless lexer can retain both observations; Parser selects the
        # first lexical error while still exposing the later unsupported item.
        row = candidate_row(status="Rejected", phase="eager_lexer")
        row["diagnostic"] = {
            "code": "InvalidNumber",
            "message": "invalid numeric literal",
            "range": {"start_byte": 0, "end_byte": 2},
        }
        row["lexical_gate"] = {
            "selected": "lex_error",
            "invalid_encoding": None,
            "first_error": {
                "kind": "LexError",
                "code": "InvalidNumber",
                "message": "invalid numeric literal",
                "range": {"start_byte": 0, "end_byte": 2},
            },
            "first_unsupported": {
                "kind": "LexUnsupported",
                "code": "ArrayLiteral",
                "message": "unsupported lexical item",
                "range": {"start_byte": 3, "end_byte": 5},
            },
        }
        document = {"schema": 1, "manifest_sha256": "m" * 64, "members": [row]}
        harness.validate_candidate_document(self.manifest, document)

    def test_candidate_requires_one_to_one_source_hash_and_prefix_false(self):
        document = {"schema": 1, "manifest_sha256": "m" * 64, "members": [candidate_row()]}
        document["members"].append(candidate_row())
        with self.assertRaisesRegex(harness.ClosureError, "duplicate"):
            harness.validate_candidate_document(self.manifest, document)
        document["members"] = [candidate_row()]
        document["members"][0]["source_sha256"] = "b" * 64
        with self.assertRaisesRegex(harness.ClosureError, "hash mismatch"):
            harness.validate_candidate_document(self.manifest, document)
        document["members"][0] = candidate_row()
        document["members"][0]["prefix_acceptance_inferred"] = True
        with self.assertRaisesRegex(harness.ClosureError, "inferred prefix"):
            harness.validate_candidate_document(self.manifest, document)

    def test_pin_acceptance_and_rejection_are_separate_from_projection(self):
        accepted = {"schema": 1, "pin": harness.PIN, "manifest_sha256": "m" * 64, "members": [pin_row()]}
        harness.validate_pin_document(self.manifest, accepted)
        rejected = {"schema": 1, "pin": harness.PIN, "manifest_sha256": "m" * 64, "members": [pin_row(status="rejected")]}
        harness.validate_pin_document(self.manifest, rejected)
        for attack in ("unsupported_projection", "rejected"):
            row = pin_row()
            row["parse_status"] = attack
            bad = {"schema": 1, "pin": harness.PIN, "manifest_sha256": "m" * 64, "members": [row]}
            if attack == "unsupported_projection":
                with self.assertRaises(harness.ClosureError):
                    harness.validate_pin_document(self.manifest, bad)
            else:
                row["diagnostic"] = None
                with self.assertRaises(harness.ClosureError):
                    harness.validate_pin_document(self.manifest, bad)

    def test_pin_status_requires_consistent_diagnostic_and_inventory(self):
        attacks = []
        row = pin_row()
        row["diagnostic"] = pin_row(status="rejected")["diagnostic"]
        attacks.append(row)
        row = pin_row(status="rejected")
        row["node_kinds"] = pin_row()["node_kinds"]
        attacks.append(row)
        row = pin_row(status="rejected")
        row["diagnostic"]["line"] = None
        attacks.append(row)
        row = pin_row()
        row["node_kinds"]["node_count"] = -1
        attacks.append(row)
        for attacked in attacks:
            document = {"schema": 1, "pin": harness.PIN, "manifest_sha256": "m" * 64, "members": [attacked]}
            with self.subTest(row=attacked), self.assertRaises(harness.ClosureError):
                harness.validate_pin_document(self.manifest, document)

    def test_nonzero_adapter_exit_preserves_logs_and_run_record(self):
        fake = types.ModuleType("compare_native_slice")
        fake.run_bounded = lambda *args, **kwargs: subprocess.CompletedProcess(
            ["fake"], 17, "{}", "intentional adapter failure"
        )
        with tempfile.TemporaryDirectory(prefix="adamas-closure-adapter-") as temp:
            output_dir = Path(temp)
            with patch.dict(sys.modules, {"compare_native_slice": fake}):
                with self.assertRaisesRegex(harness.ClosureError, "exited 17"):
                    harness._run_adapter(
                        ["fake"], cwd=ROOT, env={}, label="falsifier adapter",
                        output_dir=output_dir, stem="fake",
                    )
            self.assertEqual((output_dir / "fake.stdout.json").read_text(), "{}")
            self.assertEqual((output_dir / "fake.stderr.log").read_text(), "intentional adapter failure")
            record = json.loads((output_dir / "fake.run.json").read_text())
            self.assertEqual(record["exit_code"], 17)
            self.assertEqual(record["argv"], ["fake"])

    def test_zero_exit_invalid_json_preserves_logs_and_run_record(self):
        fake = types.ModuleType("compare_native_slice")
        fake.run_bounded = lambda *args, **kwargs: subprocess.CompletedProcess(
            ["fake"], 0, "not-json", "adapter warning"
        )
        with tempfile.TemporaryDirectory(prefix="adamas-closure-invalid-json-") as temp:
            output_dir = Path(temp)
            with patch.dict(sys.modules, {"compare_native_slice": fake}):
                with self.assertRaisesRegex(harness.ClosureError, "invalid JSON"):
                    harness._run_adapter(
                        ["fake"], cwd=ROOT, env={}, label="invalid JSON adapter",
                        output_dir=output_dir, stem="malformed",
                    )
            self.assertEqual((output_dir / "malformed.stdout.json").read_text(), "not-json")
            self.assertEqual((output_dir / "malformed.stderr.log").read_text(), "adapter warning")
            record = json.loads((output_dir / "malformed.run.json").read_text())
            self.assertEqual(record["exit_code"], 0)
            self.assertEqual(record["argv"], ["fake"])


class SchemaTwoAdapterDocumentTests(unittest.TestCase):
    parser_witness = b')\n"unterminated'

    def validate(self, source: bytes, row: dict) -> None:
        manifest, document = schema2_document(source, row)
        harness.validate_candidate_document(manifest, document)

    def invalid_encoding_row(self) -> tuple[bytes, dict]:
        source = b"\xff"
        row = schema2_candidate_row(source)
        row["status"] = "Rejected"
        row["phase"] = "invalid_encoding"
        row["diagnostic"] = {
            "code": "InvalidEncoding",
            "message": "invalid UTF-8 byte sequence",
            "range": {"start_byte": 0, "end_byte": 1},
        }
        row["eager_lexer_inventory"] = {
            "invalid_encoding": {
                "code": "InvalidEncoding",
                "message": "invalid UTF-8 byte sequence",
                "range": {"start_byte": 0, "end_byte": 1},
            },
            "first_error": None,
            "first_unsupported": None,
        }
        return source, row

    def complete_row(self) -> tuple[bytes, dict]:
        source = b"1"
        row = schema2_candidate_row(source)
        row["status"] = "Complete"
        row["phase"] = "complete"
        row["diagnostic"] = None
        row["tree_present"] = True
        row["root_present"] = True
        row["eager_lexer_inventory"] = {
            "invalid_encoding": None,
            "first_error": None,
            "first_unsupported": None,
        }
        row["node_kinds"] = {
            "node_count": 1,
            "counts": {"IntegerLiteral": 1},
            "ordered_sample": ["IntegerLiteral"],
            "sample_truncated": False,
        }
        return source, row

    def test_parser_witness_keeps_parser_result_separate_from_eager_error(self):
        source = self.parser_witness
        row = schema2_candidate_row(source)
        self.assertEqual(len(source), 15)
        self.assertEqual(row["diagnostic"]["code"], "UnexpectedToken")
        self.assertEqual(row["diagnostic"]["range"], {"start_byte": 0, "end_byte": 1})
        self.assertEqual(
            row["eager_lexer_inventory"]["first_error"]["range"],
            {"start_byte": 2, "end_byte": 3},
        )
        self.validate(source, row)

    def test_complete_and_invalid_encoding_rows_use_distinct_valid_shapes(self):
        complete_source, complete = self.complete_row()
        self.validate(complete_source, complete)
        invalid_source, invalid = self.invalid_encoding_row()
        self.validate(invalid_source, invalid)

    def test_invalid_encoding_requires_matching_parser_status_code_and_exclusive_inventory(self):
        source, _valid = self.invalid_encoding_row()

        attacks = []
        row = self.invalid_encoding_row()[1]
        row["diagnostic"]["code"] = "UnexpectedToken"
        attacks.append(row)
        row = self.invalid_encoding_row()[1]
        row["status"] = "Unsupported"
        attacks.append(row)
        row = self.invalid_encoding_row()[1]
        row["eager_lexer_inventory"]["first_error"] = {
            "kind": "LexError", "code": "MalformedInteger", "message": "malformed integer",
            "range": {"start_byte": 0, "end_byte": 1},
        }
        attacks.append(row)
        row = self.invalid_encoding_row()[1]
        row["eager_lexer_inventory"]["first_unsupported"] = {
            "kind": "LexUnsupported", "code": "Syntax", "message": "unsupported",
            "range": {"start_byte": 0, "end_byte": 1},
        }
        attacks.append(row)

        reasons = (
            "invalid_encoding phase disagrees",
            "invalid_encoding phase disagrees",
            "invalid_encoding inventory is not exclusive",
            "invalid_encoding inventory is not exclusive",
        )
        for attacked, reason in zip(attacks, reasons):
            with self.subTest(row=attacked), self.assertRaisesRegex(harness.ClosureError, reason):
                self.validate(source, attacked)

        # A Parser result labeled parser_result cannot hide global UTF-8
        # priority in its observational eager inventory either.
        row = self.invalid_encoding_row()[1]
        row["phase"] = "parser_result"
        with self.assertRaisesRegex(harness.ClosureError, "hides global invalid-encoding priority"):
            self.validate(source, row)

    def test_complete_rows_allow_undemanded_eager_unsupported_inventory(self):
        source, valid = self.complete_row()
        self.validate(source, valid)
        unsupported = {
            "kind": "LexUnsupported", "code": "Syntax", "message": "unsupported",
            "range": {"start_byte": 0, "end_byte": 1},
        }
        row = self.complete_row()[1]
        row["eager_lexer_inventory"]["first_unsupported"] = unsupported
        self.validate(source, row)

        for key, value in (
            ("invalid_encoding", {"code": "InvalidEncoding", "message": "bad bytes", "range": {"start_byte": 0, "end_byte": 1}}),
            ("first_error", {"kind": "LexError", "code": "MalformedInteger", "message": "malformed integer", "range": {"start_byte": 0, "end_byte": 1}}),
        ):
            row = self.complete_row()[1]
            row["eager_lexer_inventory"][key] = value
            with self.subTest(key=key), self.assertRaisesRegex(harness.ClosureError, "complete candidate row has an eager terminal inventory"):
                self.validate(source, row)

    def test_schema2_rejects_legacy_phases_and_selected_gate_fields(self):
        source = self.parser_witness
        attacks = []
        row = schema2_candidate_row(source)
        row["phase"] = "eager_lexer"
        attacks.append(row)
        row = schema2_candidate_row(source)
        row["phase"] = "parser"
        attacks.append(row)
        row = schema2_candidate_row(source)
        row["lexical_gate"] = {"selected": "lex_error"}
        attacks.append(row)
        row = schema2_candidate_row(source)
        row["eager_lexer_inventory"]["selected"] = "lex_error"
        attacks.append(row)
        row = schema2_candidate_row(source)
        row["eager_lexer_inventory"]["first_error"]["selected"] = "lex_error"
        attacks.append(row)
        reasons = (
            "schema-2 phase is invalid",
            "schema-2 phase is invalid",
            "legacy lexical_gate",
            "legacy selected field",
            "legacy selected field",
        )
        for attacked, reason in zip(attacks, reasons):
            with self.subTest(row=attacked), self.assertRaisesRegex(harness.ClosureError, reason):
                self.validate(source, attacked)

    def test_eager_error_and_unsupported_observations_may_coexist(self):
        source = b")\n01\n["
        row = schema2_candidate_row(source)
        row["eager_lexer_inventory"] = {
            "invalid_encoding": None,
            "first_error": {
                "kind": "LexError",
                "code": "LeadingZeroInteger",
                "message": "octal constants should be prefixed with 0o",
                "range": {"start_byte": 2, "end_byte": 3},
            },
            "first_unsupported": {
                "kind": "LexUnsupported",
                "code": "Syntax",
                "message": "unsupported lexical item",
                "range": {"start_byte": 5, "end_byte": 6},
            },
        }
        self.validate(source, row)

    def test_eager_observation_counts_are_nonexclusive(self):
        mixed = schema2_candidate_row(b")\n01\n[")
        mixed["eager_lexer_inventory"] = {
            "invalid_encoding": None,
            "first_error": {
                "kind": "LexError", "code": "LeadingZeroInteger",
                "message": "octal constants should be prefixed with 0o",
                "range": {"start_byte": 2, "end_byte": 3},
            },
            "first_unsupported": {
                "kind": "LexUnsupported", "code": "Syntax",
                "message": "unsupported lexical item",
                "range": {"start_byte": 5, "end_byte": 6},
            },
        }
        invalid = self.invalid_encoding_row()[1]
        self.assertEqual(
            harness.candidate_eager_lexer_observation_counts([mixed, invalid]),
            {"invalid_encoding": 1, "lex_error_observed": 1, "lex_unsupported_observed": 1},
        )

    def test_invalid_encoding_cannot_be_misreported_as_a_lex_error(self):
        source = self.parser_witness
        row = schema2_candidate_row(source)
        row["eager_lexer_inventory"]["first_error"]["code"] = "InvalidEncoding"
        with self.assertRaisesRegex(harness.ClosureError, "eager first_error code is invalid"):
            self.validate(source, row)


if __name__ == "__main__":
    unittest.main(verbosity=2)
