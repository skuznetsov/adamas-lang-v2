#!/usr/bin/env python3
"""Synthetic controls for strict current-v4 run-directory replay.

The fixtures are tiny, temporary, and caller-bound. These controls exercise
the existing manifest-view and candidate-wire validators; they do not claim a
current compiler-corpus capture or semantic parity.
"""
from __future__ import annotations

import copy
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import sys
import tempfile
from types import ModuleType, SimpleNamespace
from typing import Any, Callable


ROOT = Path(__file__).resolve().parents[2]
CLI_PATH = ROOT / "tools/candidate/check_source_closure_candidate_run_v4.py"


class ProbeFailure(AssertionError):
    pass


def load_module(path: Path, name: str) -> ModuleType:
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise ProbeFailure(f"cannot load fixed module {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ProbeFailure(message)


def expect_refusal(label: str, action: Callable[[], Any], fragment: str) -> None:
    try:
        action()
    except Exception as exc:
        if fragment not in str(exc):
            raise ProbeFailure(
                f"{label}: wrong refusal ({type(exc).__name__}: {exc}); expected {fragment!r}"
            ) from exc
        return
    raise ProbeFailure(f"{label}: malformed replay was accepted")


def _node(kind: str, slot: int, start: int, end: int, children: list[int] | None = None) -> dict[str, Any]:
    return {
        "ref": {"arena_ref": "a0", "slot": slot},
        "kind": kind,
        "span": {"revision_ref": "r0", "start_byte": start, "end_byte": end},
        "name": None,
        "value": None,
        "call_form": None,
        "name_span": None,
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "visibility": None,
        "end_span": None,
        "integer_literal": None,
        "header_span": None,
        "children": [
            {"arena_ref": "a0", "slot": child} for child in (children or [])
        ],
        "block_parameters": [],
    }


class ManifestStub:
    def __init__(self, view: dict[str, Any]):
        self._view = view

    def verified_view(self) -> dict[str, Any]:
        return self._view


class ReplayFixture:
    """One tiny verified-view-shaped fixture and a fully published run."""

    MANIFEST = "a" * 64
    HEAD = "c" * 40
    PIN = {"version": "1.21.1", "commit": "d" * 40, "tree": "e" * 40}
    SOURCES = (
        ("src/adamas_v2.cr", b"module AdamasV2\n"),
        ("src/adamas_v2/native/stub.cr", b"module NativeStub\n"),
    )

    def __init__(self, cli: ModuleType, modules: SimpleNamespace, schema: dict[str, Any], schema_sha256: str):
        self.cli = cli
        self.modules = modules
        self.wire = modules.wire
        self.schema = schema
        self.schema_sha256 = schema_sha256
        self.temp = tempfile.TemporaryDirectory(prefix="candidate-run-v4-", dir="/private/tmp")
        self.root = Path(self.temp.name).resolve(strict=True)
        self.run_dir = self.root / "run"
        self.run_dir.mkdir(mode=0o700)
        self.view_path = self.root / "verified-view.json"
        self.sources: list[bytes] = []
        self.original_artifacts: list[bytes] = []
        members: list[dict[str, Any]] = []
        for index, (relative, source) in enumerate(self.SOURCES):
            destination = self.root / relative
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.write_bytes(source)
            self.sources.append(source)
            members.append({
                "order": index,
                "path": relative,
                "bytes": len(source),
                "sha256": self.wire.sha256(source),
            })
        counts = {
            "cycle_back_edges": 0,
            "external_edges": 0,
            "external_names": 0,
            "local_edges": 0,
            "members": len(members),
            "source_bytes": sum(member["bytes"] for member in members),
            "unresolved_inputs": 0,
        }
        closure_record = {
            "root": members[0]["path"],
            "members": members,
            "edges": [],
            "counts": counts,
        }
        self.closure = self.wire.sha256(self.wire.canonical_json(closure_record))
        self.view = {
            "schema": "adamas-v2-static-literal-local-require-closure/v1",
            "root": members[0]["path"],
            "head": self.HEAD,
            "pin": dict(self.PIN),
            "members": members,
            "edges": [],
            "counts": counts,
            "closure_sha256": self.closure,
            "manifest_sha256": self.MANIFEST,
        }
        self.wrapper = {
            "schema": self.wire.VIEW_SCHEMA,
            "manifest_sha256": self.MANIFEST,
            "closure_sha256": self.closure,
            "head": self.HEAD,
            "pin": dict(self.PIN),
            "schema_sha256": self.schema_sha256,
            "source_unit_key_policy": {
                "workspace_id": "adamas-v2-source-closure",
                "uri_template": "source-closure://{manifest_sha256}/{member_path}",
                "resolution_root_template": "closure:{closure_sha256}",
                "envelope_fields": ["workspace_id", "uri", "resolution_root_id"],
            },
            "view": self.view,
        }
        self.view_bytes = self.wire.canonical_json(self.wrapper)
        self.view_path.write_bytes(self.view_bytes)
        self.view_sha256 = self.wire.sha256(self.view_bytes)
        self.manifest = ManifestStub(self.view)
        self.capture = {
            "manifest_sha256": self.MANIFEST,
            "closure_sha256": self.closure,
            "head": self.HEAD,
            "pin": dict(self.PIN),
            "schema_sha256": self.schema_sha256,
        }
        rows = []
        for index, member in enumerate(members):
            document = self._complete_document(index, member)
            if index == 1:
                document["parse"] = {
                    "status": "Unsupported",
                    "issue": {
                        "code": "UnsupportedSyntax",
                        "message": "synthetic published unsupported member",
                        "range": {
                            "type": "SourceSpan",
                            "revision_ref": "r0",
                            "start_byte": 0,
                            "end_byte": 0,
                        },
                    },
                }
                document["projection"] = {"status": "NotAttempted", "issue": None}
                document["tree"] = None
            raw = self.wire.canonical_json(document)
            filename = f"member-{index:06d}.json"
            (self.run_dir / filename).write_bytes(raw)
            self.original_artifacts.append(raw)
            rows.append({
                "order": index,
                "path": member["path"],
                "source_sha256": member["sha256"],
                "capture_status": "Published",
                "artifact": filename,
                "artifact_bytes": len(raw),
                "artifact_sha256": self.wire.sha256(raw),
                "parse_status": document["parse"]["status"],
                "projection_status": document["projection"]["status"],
            })
        self.index = {
            "schema": self.wire.RUN_SCHEMA,
            "capture": self.capture,
            "status": "Complete",
            "member_count": len(members),
            "members": rows,
            "stop": None,
        }
        self.index_sha256 = self._write_index(self.index)

    def close(self) -> None:
        self.temp.cleanup()

    def _complete_document(self, index: int, member: dict[str, Any]) -> dict[str, Any]:
        source = self.sources[index]
        return {
            "schema": self.wire.WIRE_SCHEMA,
            "candidate": "AdamasV2",
            "capture": dict(self.capture),
            "member": dict(member),
            "source_unit": {
                "workspace_id": "adamas-v2-source-closure",
                "uri": f"source-closure://{self.MANIFEST}/{member['path']}",
                "resolution_root_id": f"closure:{self.closure}",
            },
            "parse": {"status": "Complete", "issue": None},
            "projection": {"status": "Complete", "issue": None},
            "tree": {
                "revision_ref": "r0",
                "arena_ref": "a0",
                "root": {"arena_ref": "a0", "slot": 2},
                "allocated_node_count": 3,
                "nodes": [
                    _node("Nop", 0, 0, 1),
                    _node("Expressions", 1, 0, 1, [0]),
                    _node("Expressions", 2, 0, len(source), [1]),
                ],
            },
        }

    def _write_index(self, index: dict[str, Any]) -> str:
        raw = self.wire.canonical_json(index)
        (self.run_dir / "run-index.json").write_bytes(raw)
        return self.wire.sha256(raw)

    def rewrite_artifact(self, member_index: int, mutate: Callable[[dict[str, Any]], None]) -> str:
        index = copy.deepcopy(self.index)
        row = index["members"][member_index]
        artifact_path = self.run_dir / row["artifact"]
        # Every refusal is a one-fault discriminator over the same valid base.
        # Do not let a previous mutation make the next guard appear to work.
        document = json.loads(self.original_artifacts[member_index])
        mutate(document)
        raw = self.wire.canonical_json(document)
        artifact_path.write_bytes(raw)
        row["artifact_bytes"] = len(raw)
        row["artifact_sha256"] = self.wire.sha256(raw)
        return self._write_index(index)

    def rewrite_index(self, mutate: Callable[[dict[str, Any]], None]) -> str:
        index = copy.deepcopy(self.index)
        mutate(index)
        return self._write_index(index)

    def replay(
        self,
        *,
        index_sha256: str | None = None,
        manifest: Any | None = None,
        verified_view_path: Path | None = None,
        view_sha256: str | None = None,
    ) -> dict[str, Any]:
        return self.cli.replay_bound_inputs(
            modules=self.modules,
            repo_root=self.root,
            manifest=manifest or self.manifest,
            manifest_sha256=self.MANIFEST,
            closure_sha256=self.closure,
            head=self.HEAD,
            pin=dict(self.PIN),
            schema=self.schema,
            schema_sha256=self.schema_sha256,
            verified_view_path=verified_view_path or self.view_path,
            view_sha256=view_sha256 or self.view_sha256,
            run_dir=self.run_dir,
            index_sha256=index_sha256 or self.index_sha256,
        )


def with_fixture(cli: ModuleType, modules: SimpleNamespace, schema: dict[str, Any], schema_sha256: str,
                 action: Callable[[ReplayFixture], None]) -> None:
    fixture = ReplayFixture(cli, modules, schema, schema_sha256)
    try:
        action(fixture)
    finally:
        fixture.close()


def run_controls() -> dict[str, Any]:
    cli = load_module(CLI_PATH, "candidate_run_v4_cli_under_test")
    modules = cli.load_modules(ROOT)
    schema, schema_sha256 = modules.schema.load_verified_schema_binding(
        ROOT, ROOT / cli.SCHEMA_MAP
    )
    controls: list[str] = []

    def valid_replay(fixture: ReplayFixture) -> None:
        summary = fixture.replay()
        require(summary["run_status"] == "Complete" and summary["complete"] is True,
                "valid published run did not return Complete")
        require(summary["member_count"] == 2 and summary["published_count"] == 2,
                "published counts differ from the verified roster")
        require(summary["parse_status_counts"] == {"Complete": 1, "Unsupported": 1},
                "parse counts did not preserve the published Unsupported member")
        require(summary["projection_status_counts"] == {"Complete": 1, "NotAttempted": 1},
                "projection counts did not preserve NotAttempted")
        controls.append("complete-publication-keeps-parse-and-projection-counts-distinct")

    with_fixture(cli, modules, schema, schema_sha256, valid_replay)

    def wrong_outer_hash(fixture: ReplayFixture) -> None:
        expect_refusal("wrong outer index digest", lambda: fixture.replay(index_sha256="0" * 64),
                       "run-index bytes differ from caller-bound digest")
        controls.append("wrong-caller-index-digest")

    with_fixture(cli, modules, schema, schema_sha256, wrong_outer_hash)

    def index_order_and_roster(fixture: ReplayFixture) -> None:
        digest = fixture.rewrite_index(lambda value: value["members"].reverse())
        expect_refusal("reordered members", lambda: fixture.replay(index_sha256=digest),
                       "run member order/path/source digest differs from verified roster")
        controls.append("reordered-members-with-resealed-index")
        digest = fixture.rewrite_index(lambda value: value["members"].pop())
        expect_refusal("omitted member", lambda: fixture.replay(index_sha256=digest),
                       "run index does not classify every verified member")
        controls.append("omitted-member-with-resealed-index")
        digest = fixture.rewrite_index(lambda value: value["members"].__setitem__(1, copy.deepcopy(value["members"][0])))
        expect_refusal("duplicate member row", lambda: fixture.replay(index_sha256=digest),
                       "run member order/path/source digest differs from verified roster")
        controls.append("duplicate-member-row-with-resealed-index")

    with_fixture(cli, modules, schema, schema_sha256, index_order_and_roster)

    def index_identity_and_status(fixture: ReplayFixture) -> None:
        digest = fixture.rewrite_index(lambda value: value["members"][0].__setitem__("path", "src/other.cr"))
        expect_refusal("forged member source path", lambda: fixture.replay(index_sha256=digest),
                       "run member order/path/source digest differs from verified roster")
        controls.append("forged-source-path-with-resealed-index")
        digest = fixture.rewrite_index(lambda value: value["members"][0].__setitem__("source_sha256", "f" * 64))
        expect_refusal("forged member source digest", lambda: fixture.replay(index_sha256=digest),
                       "run member order/path/source digest differs from verified roster")
        controls.append("forged-source-digest-with-resealed-index")
        digest = fixture.rewrite_index(lambda value: value.__setitem__("member_count", 1))
        expect_refusal("forged index member count", lambda: fixture.replay(index_sha256=digest),
                       "run index member count differs from verified roster")
        controls.append("index-member-count-mismatch-with-resealed-index")
        digest = fixture.rewrite_index(lambda value: value["members"][0].__setitem__("parse_status", "Unsupported"))
        expect_refusal("index status differs from artifact", lambda: fixture.replay(index_sha256=digest),
                       "run index status differs from member artifact")
        controls.append("parse-status-mismatch-with-resealed-index")

    with_fixture(cli, modules, schema, schema_sha256, index_identity_and_status)

    def artifact_mutations(fixture: ReplayFixture) -> None:
        digest = fixture.rewrite_artifact(0, lambda doc: doc.__setitem__("unexpected", True))
        expect_refusal("unknown artifact field", lambda: fixture.replay(index_sha256=digest),
                       "candidate member artifact fields differ")
        controls.append("closed-artifact-object")

        digest = fixture.rewrite_artifact(0, lambda doc: doc.__setitem__("schema", "adamas-v2-candidate-syntax-graph/v3"))
        expect_refusal("historical graph label", lambda: fixture.replay(index_sha256=digest),
                       "candidate wire identity is unsupported")
        controls.append("historical-wire-label-with-resealed-artifact-and-index")

        def wrong_schema_digest(doc: dict[str, Any]) -> None:
            doc["capture"]["schema_sha256"] = "f" * 64
        digest = fixture.rewrite_artifact(0, wrong_schema_digest)
        expect_refusal("artifact schema digest", lambda: fixture.replay(index_sha256=digest),
                       "capture schema-map digest differs from caller-bound input")
        controls.append("wrong-current-map-digest-with-resealed-artifact-and-index")

        def wrong_member(doc: dict[str, Any]) -> None:
            doc["member"]["path"] = "src/adamas_v2/native/other.cr"
        digest = fixture.rewrite_artifact(0, wrong_member)
        expect_refusal("artifact member identity", lambda: fixture.replay(index_sha256=digest),
                       "candidate member identity/order differs from verified source roster")
        controls.append("artifact-member-path-with-resealed-artifact-and-index")

        def wrong_member_size(doc: dict[str, Any]) -> None:
            doc["member"]["bytes"] += 1
        digest = fixture.rewrite_artifact(0, wrong_member_size)
        expect_refusal("artifact member source size", lambda: fixture.replay(index_sha256=digest),
                       "candidate member identity/order differs from verified source roster")
        controls.append("artifact-source-size-with-resealed-artifact-and-index")

        def wrong_source_unit(doc: dict[str, Any]) -> None:
            doc["source_unit"]["uri"] = "source-closure://forged/src/adamas_v2.cr"
        digest = fixture.rewrite_artifact(0, wrong_source_unit)
        expect_refusal("source unit derivation", lambda: fixture.replay(index_sha256=digest),
                       "source unit key is not derived from the verified manifest and member")
        controls.append("source-unit-key-derivation")

    with_fixture(cli, modules, schema, schema_sha256, artifact_mutations)

    def graph_mutations(fixture: ReplayFixture) -> None:
        def foreign_arena(doc: dict[str, Any]) -> None:
            doc["tree"]["nodes"][1]["children"][0]["arena_ref"] = "foreign"
        digest = fixture.rewrite_artifact(0, foreign_arena)
        expect_refusal("foreign child arena", lambda: fixture.replay(index_sha256=digest),
                       "belongs to a foreign arena")
        controls.append("foreign-arena-reference-with-resealed-artifact-and-index")

        def out_of_range(doc: dict[str, Any]) -> None:
            doc["tree"]["nodes"][1]["children"][0]["slot"] = 8
        digest = fixture.rewrite_artifact(0, out_of_range)
        expect_refusal("out-of-range child slot", lambda: fixture.replay(index_sha256=digest),
                       "outside [0, 2]")
        controls.append("out-of-range-reference-with-resealed-artifact-and-index")

        def duplicate_parent(doc: dict[str, Any]) -> None:
            doc["tree"]["nodes"][1]["children"].append({"arena_ref": "a0", "slot": 0})
        digest = fixture.rewrite_artifact(0, duplicate_parent)
        expect_refusal("duplicate parent edge", lambda: fixture.replay(index_sha256=digest),
                       "more than one incoming child edge")
        controls.append("duplicate-parent-edge-with-resealed-artifact-and-index")

        def orphan(doc: dict[str, Any]) -> None:
            doc["tree"]["nodes"][1]["children"] = []
        digest = fixture.rewrite_artifact(0, orphan)
        expect_refusal("orphan allocation", lambda: fixture.replay(index_sha256=digest),
                       "missing parent or orphan node")
        controls.append("orphan-allocation-with-resealed-artifact-and-index")

        def child_outside_parent(doc: dict[str, Any]) -> None:
            doc["tree"]["nodes"][1]["span"]["end_byte"] = 0
        digest = fixture.rewrite_artifact(0, child_outside_parent)
        expect_refusal("child outside parent span", lambda: fixture.replay(index_sha256=digest),
                       "tree child span is outside its parent")
        controls.append("span-containment-with-resealed-artifact-and-index")

    with_fixture(cli, modules, schema, schema_sha256, graph_mutations)

    def filesystem_and_input_guards(fixture: ReplayFixture) -> None:
        extra = fixture.run_dir / "extra.json"
        extra.write_bytes(b"{}")
        expect_refusal("unexpected run file", fixture.replay,
                       "run directory contains missing or unexpected artifacts")
        extra.unlink()
        (fixture.run_dir / "member-000001.json").unlink()
        expect_refusal("missing published artifact", fixture.replay,
                       "cannot read member-000001.json as a regular nonsymlink file")
        controls.append("exact-run-directory-artifact-set")
        (fixture.run_dir / "member-000001.json").write_bytes(fixture.original_artifacts[1])

        source_path = fixture.root / fixture.SOURCES[0][0]
        source_path.write_bytes(b"changed after manifest")
        expect_refusal("changed source bytes", fixture.replay,
                       "authenticated member bytes differ from the verified source roster")
        controls.append("live-source-bytes-remain-roster-bound")

    with_fixture(cli, modules, schema, schema_sha256, filesystem_and_input_guards)

    def manifest_and_incomplete_status(fixture: ReplayFixture) -> None:
        forged_wrapper = copy.deepcopy(fixture.wrapper)
        forged_wrapper["view"]["counts"]["members"] = 77
        forged_view_bytes = fixture.wire.canonical_json(forged_wrapper)
        forged_view_path = fixture.root / "forged-view.json"
        forged_view_path.write_bytes(forged_view_bytes)
        expect_refusal(
            "view member count mismatch",
            lambda: fixture.replay(
                verified_view_path=forged_view_path,
                view_sha256=fixture.wire.sha256(forged_view_bytes),
            ),
            "verified member count disagrees with roster",
        )
        controls.append("view-member-count-mismatch-with-resealed-view")

        changed = copy.deepcopy(fixture.view)
        changed["counts"]["members"] = 77
        expect_refusal("manifest-view mismatch", lambda: fixture.replay(manifest=ManifestStub(changed)),
                       "verified view payload differs from the strictly verified manifest")
        controls.append("view-payload-must-equal-verified-manifest")

        for row in fixture.index["members"]:
            if row["artifact"] is not None:
                (fixture.run_dir / row["artifact"]).unlink()
        incomplete = copy.deepcopy(fixture.index)
        incomplete["status"] = "BudgetExceeded"
        incomplete["members"][0] = {
            "order": 0,
            "path": fixture.view["members"][0]["path"],
            "source_sha256": fixture.view["members"][0]["sha256"],
            "capture_status": "BudgetExceeded",
            "artifact": None,
            "artifact_bytes": None,
            "artifact_sha256": None,
            "parse_status": None,
            "projection_status": None,
        }
        incomplete["members"][1] = {
            "order": 1,
            "path": fixture.view["members"][1]["path"],
            "source_sha256": fixture.view["members"][1]["sha256"],
            "capture_status": "NotAttempted",
            "artifact": None,
            "artifact_bytes": None,
            "artifact_sha256": None,
            "parse_status": None,
            "projection_status": None,
        }
        incomplete["stop"] = {
            "order": 0,
            "path": fixture.view["members"][0]["path"],
            "reason": "synthetic budget boundary",
        }
        digest = fixture._write_index(incomplete)
        summary = fixture.replay(index_sha256=digest)
        require(summary["run_status"] == "BudgetExceeded" and summary["complete"] is False,
                "bounded incomplete run was promoted to Complete")
        require(summary["published_count"] == 0 and summary["member_count"] == 2,
                "incomplete run publication counts are incorrect")
        require(summary["parse_status_counts"] == {} and summary["projection_status_counts"] == {},
                "unattempted members acquired parse or projection status")
        controls.append("incomplete-publication-is-valid-but-never-complete")

    with_fixture(cli, modules, schema, schema_sha256, manifest_and_incomplete_status)

    return {
        "schema": "adamas-v2-candidate-run-v4-synthetic-controls/v1",
        "status": "PASS",
        "controls": controls,
        "control_count": len(controls),
        "scope": "synthetic strict view/index/member/run-directory replay only",
        "limitations": [
            "no current source-closure candidate capture was executed",
            "no Pin AST comparison or runtime execution is established",
            "synthetic manifest stub does not replace the strict loader's own manifest tests",
        ],
    }


if __name__ == "__main__":
    try:
        result = run_controls()
    except Exception as exc:
        print(f"candidate run v4 synthetic controls failed: {type(exc).__name__}: {exc}", file=sys.stderr)
        raise SystemExit(1)
    print(json.dumps(result, sort_keys=True, separators=(",", ":")))
