#!/usr/bin/env python3
"""Synthetic v4/v5 route controls; transport-only, not capture or Pin evidence."""
from __future__ import annotations

import argparse
import copy
from dataclasses import FrozenInstanceError
import hashlib
import importlib.util
import json
import shutil
import sys
import tempfile
from pathlib import Path
from types import ModuleType, SimpleNamespace
from typing import Any, Callable


V4_ID = "adamas-v2-candidate-syntax-graph/v4"
V5_ID = "adamas-v2-candidate-syntax-graph/v5"
PIN_SCHEMA_REL = Path("tools/oracle/pin_full_ast_projection/schema-v1.json")


class ProbeFailure(AssertionError):
    pass


def load_module(path: Path, name: str) -> ModuleType:
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise ProbeFailure(f"cannot load fixed module {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(name, None)
        raise
    return module


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ProbeFailure(message)


def expect_refusal(
    label: str,
    action: Callable[[], Any],
    error_type: type[BaseException],
) -> None:
    try:
        action()
    except error_type:
        return
    except Exception as exc:
        raise ProbeFailure(f"{label}: wrong refusal type {type(exc).__name__}: {exc}") from exc
    raise ProbeFailure(f"{label}: malformed input was accepted")


def node(kind: str, slot: int, start: int, end: int,
         children: list[int] | None = None) -> dict[str, Any]:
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
        "children": [{"arena_ref": "a0", "slot": item} for item in (children or [])],
        "block_parameters": [],
    }


class SyntheticRun:
    """One-member fixture whose source, view roster, and tree share exact bytes."""

    MANIFEST = "a" * 64
    HEAD = "c" * 40
    PIN = {"version": "1.21.1", "commit": "d" * 40, "tree": "e" * 40}
    SOURCE_PATH = "src/adamas_v2.cr"
    SOURCE = b""

    def __init__(self, wire: ModuleType, schema: dict[str, Any], schema_sha256: str,
                 candidate_schema_id: str):
        self.wire = wire
        self.schema = schema
        self.schema_sha256 = schema_sha256
        self.candidate_schema_id = candidate_schema_id
        self.version = 4 if candidate_schema_id == V4_ID else 5
        self.temp = tempfile.TemporaryDirectory(prefix="candidate-schema-route-", dir="/private/tmp")
        self.root = Path(self.temp.name).resolve(strict=True)
        self.run_dir = self.root / "run"
        self.run_dir.mkdir(mode=0o700)
        source = self.root / self.SOURCE_PATH
        source.parent.mkdir(parents=True, exist_ok=True)
        source.write_bytes(self.SOURCE)
        self.member = {
            "order": 0,
            "path": self.SOURCE_PATH,
            "bytes": len(self.SOURCE),
            "sha256": wire.sha256(self.SOURCE),
        }
        closure_record = {
            "root": self.SOURCE_PATH,
            "members": [self.member],
            "edges": [],
            "counts": {
                "cycle_back_edges": 0,
                "external_edges": 0,
                "external_names": 0,
                "local_edges": 0,
                "members": 1,
                "source_bytes": len(self.SOURCE),
                "unresolved_inputs": 0,
            },
        }
        self.closure = wire.sha256(wire.canonical_json(closure_record))
        self.capture = {
            "manifest_sha256": self.MANIFEST,
            "closure_sha256": self.closure,
            "head": self.HEAD,
            "pin": dict(self.PIN),
            "schema_sha256": schema_sha256,
        }
        if candidate_schema_id == V5_ID:
            self.capture.update({
                "candidate_schema_id": candidate_schema_id,
                "candidate_schema_version": self.version,
            })
        self.view = {
            "schema": "adamas-v2-static-literal-local-require-closure/v1",
            "root": self.SOURCE_PATH,
            "head": self.HEAD,
            "pin": dict(self.PIN),
            "members": [dict(self.member)],
            "edges": [],
            "counts": dict(closure_record["counts"]),
            "closure_sha256": self.closure,
            "manifest_sha256": self.MANIFEST,
        }
        wrapper = {
            "schema": wire.VIEW_SCHEMA if candidate_schema_id == V4_ID else wire.VIEW_SCHEMA_V5,
            "manifest_sha256": self.MANIFEST,
            "closure_sha256": self.closure,
            "head": self.HEAD,
            "pin": dict(self.PIN),
            "schema_sha256": schema_sha256,
            "source_unit_key_policy": {
                "workspace_id": "adamas-v2-source-closure",
                "uri_template": "source-closure://{manifest_sha256}/{member_path}",
                "resolution_root_template": "closure:{closure_sha256}",
                "envelope_fields": ["workspace_id", "uri", "resolution_root_id"],
            },
            "view": self.view,
        }
        if candidate_schema_id == V5_ID:
            wrapper["candidate_schema_id"] = candidate_schema_id
            wrapper["candidate_schema_version"] = self.version
        self.view_bytes = wire.canonical_json(wrapper)
        self.verified_view = wire.validate_verified_view(
            self.view_bytes,
            expected_sha256=wire.sha256(self.view_bytes),
            expected_manifest_sha256=self.MANIFEST,
            expected_closure_sha256=self.closure,
            expected_head=self.HEAD,
            expected_pin=dict(self.PIN),
            expected_schema_sha256=schema_sha256,
            candidate_schema_id=candidate_schema_id,
        )
        self.document = self._document()
        self.artifact = wire.canonical_json(self.document)
        artifact_name = "member-000000.json"
        (self.run_dir / artifact_name).write_bytes(self.artifact)
        self.index = {
            "schema": wire.RUN_SCHEMA if candidate_schema_id == V4_ID else wire.RUN_SCHEMA_V5,
            "capture": dict(self.capture),
            "status": "Complete",
            "member_count": 1,
            "members": [{
                "order": 0,
                "path": self.SOURCE_PATH,
                "source_sha256": self.member["sha256"],
                "capture_status": "Published",
                "artifact": artifact_name,
                "artifact_bytes": len(self.artifact),
                "artifact_sha256": wire.sha256(self.artifact),
                "parse_status": "Complete",
                "projection_status": "Complete",
            }],
            "stop": None,
        }
        index_raw = wire.canonical_json(self.index)
        (self.run_dir / "run-index.json").write_bytes(index_raw)
        self.index_sha256 = wire.sha256(index_raw)

    def close(self) -> None:
        self.temp.cleanup()

    def _document(self) -> dict[str, Any]:
        return {
            "schema": self.wire.WIRE_SCHEMA if self.candidate_schema_id == V4_ID else self.wire.WIRE_SCHEMA_V5,
            "candidate": "AdamasV2",
            "capture": dict(self.capture),
            "member": dict(self.member),
            "source_unit": {
                "workspace_id": "adamas-v2-source-closure",
                "uri": f"source-closure://{self.MANIFEST}/{self.SOURCE_PATH}",
                "resolution_root_id": f"closure:{self.closure}",
            },
            "parse": {"status": "Complete", "issue": None},
            "projection": {"status": "Complete", "issue": None},
            "tree": {
                "revision_ref": "r0",
                "arena_ref": "a0",
                "root": {"arena_ref": "a0", "slot": 0},
                "allocated_node_count": 1,
                "nodes": [node("Nop", 0, 0, 0)],
            },
        }

    def replay(
        self,
        candidate_schema_id: str | None,
        *,
        verified_view: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        kwargs: dict[str, Any] = {}
        if candidate_schema_id is not None:
            kwargs["candidate_schema_id"] = candidate_schema_id
        return self.wire.validate_run_directory(
            self.run_dir,
            expected_index_sha256=self.index_sha256,
            verified_view=self.verified_view if verified_view is None else verified_view,
            schema=self.schema,
            repo_root=self.root,
            **kwargs,
        )

    def validate_artifact(self, capture: dict[str, Any], *, candidate_schema_id: str) -> dict[str, Any]:
        return self.wire.validate_artifact_bytes(
            self.artifact,
            expected_sha256=self.wire.sha256(self.artifact),
            expected_member=dict(self.member),
            capture=capture,
            schema=self.schema,
            source_bytes=self.SOURCE,
            candidate_schema_id=candidate_schema_id,
        )


def _load_schemas(repo_root: Path, implementation_root: Path) -> tuple[dict[str, Any], str, dict[str, Any], str]:
    v4_module = load_module(
        repo_root / "tools/candidate/source_closure_candidate_schema.py",
        "candidate_schema_v4_routes_probe",
    )
    v5_module = load_module(
        implementation_root / "tools/candidate/source_closure_candidate_schema_v5.py",
        "candidate_schema_v5_routes_probe",
    )
    v4, v4_sha = v4_module.load_verified_schema_binding(
        repo_root, repo_root / "tools/candidate/source_closure_candidate_schema_v4.json"
    )
    v5, v5_sha = v5_module.load_verified_schema_binding(
        repo_root, implementation_root / "tools/candidate/source_closure_candidate_schema_v5.json"
    )
    return v4, v4_sha, v5, v5_sha


def check_artifact_capture_contract(
    run_v4: SyntheticRun,
    run_v5: SyntheticRun,
    controls: list[str],
) -> None:
    run_v5.validate_artifact(run_v5.capture, candidate_schema_id=V5_ID)
    controls.append("explicit-v5-caller-capture-accepted")
    mutations: list[tuple[str, Callable[[dict[str, Any]], None]]] = [
        ("wrong-id", lambda value: value.__setitem__("candidate_schema_id", V4_ID)),
        ("missing-id", lambda value: value.pop("candidate_schema_id")),
        ("boolean-id", lambda value: value.__setitem__("candidate_schema_id", True)),
        ("wrong-version", lambda value: value.__setitem__("candidate_schema_version", 4)),
        ("boolean-version", lambda value: value.__setitem__("candidate_schema_version", True)),
        ("missing-version", lambda value: value.pop("candidate_schema_version")),
        ("extra-field", lambda value: value.__setitem__("unexpected", "x")),
        ("missing-common-field", lambda value: value.pop("head")),
    ]
    for label, mutate in mutations:
        capture = copy.deepcopy(run_v5.capture)
        mutate(capture)
        expect_refusal(
            f"v5 caller capture {label}",
            lambda capture=capture: run_v5.validate_artifact(capture, candidate_schema_id=V5_ID),
            run_v5.wire.CandidateWireError,
        )
        controls.append(f"v5-caller-capture-{label}-refused")

    v4_capture = copy.deepcopy(run_v4.capture)
    v4_capture["candidate_schema_id"] = V5_ID
    v4_capture["candidate_schema_version"] = 5
    expect_refusal(
        "v4 caller capture with v5 fields",
        lambda: run_v4.validate_artifact(v4_capture, candidate_schema_id=V4_ID),
        run_v4.wire.CandidateWireError,
    )
    controls.append("v4-caller-capture-v5-fields-refused")

    changed_document = copy.deepcopy(run_v5.document)
    changed_document["capture"]["candidate_schema_version"] = 4
    raw = run_v5.wire.canonical_json(changed_document)
    expect_refusal(
        "document capture differs from valid caller capture",
        lambda: run_v5.wire.validate_artifact_bytes(
            raw,
            expected_sha256=run_v5.wire.sha256(raw),
            expected_member=dict(run_v5.member),
            capture=dict(run_v5.capture),
            schema=run_v5.schema,
            source_bytes=run_v5.SOURCE,
            candidate_schema_id=V5_ID,
        ),
        run_v5.wire.CandidateWireError,
    )
    controls.append("document-capture-compared-after-caller-validation")


def _install_runtime_tree(implementation_root: Path, repo_root: Path, temp_root: Path) -> Path:
    source_root = implementation_root / "tools/candidate"
    repo_candidate = repo_root / "tools/candidate"
    runtime_candidate = temp_root / "tools/candidate"
    runtime_comparison = runtime_candidate / "source_closure_ast_comparison"
    runtime_tree = runtime_candidate / "source_closure_candidate_tree"
    runtime_comparison.mkdir(parents=True)
    runtime_tree.mkdir(parents=True)
    for relative in (
        "source_closure_ast_comparison/batch_rows.py",
        "source_closure_ast_comparison/offline_batch.py",
        "source_closure_ast_comparison/normalize.py",
        "source_closure_candidate_tree/wire.py",
    ):
        shutil.copyfile(source_root / relative, runtime_candidate / relative)
    for name in ("compare.py", "candidate_graph.py", "locations.py", "constructor_mapping.py"):
        shutil.copyfile(repo_candidate / "source_closure_ast_comparison" / name, runtime_comparison / name)
    for name in (
        "proc_literal_wire.py",
        "loop_transfer_wire.py",
        "floor_division_validation.py",
        "elsif_chain_validation.py",
        "assignment_rhs_if_validation.py",
        "receiver_brace_control_validation.py",
    ):
        shutil.copyfile(
            repo_candidate / "source_closure_candidate_tree" / name,
            runtime_tree / name,
        )
    return runtime_candidate


def _namespace(name: str, path: Path) -> ModuleType:
    module = ModuleType(name)
    module.__path__ = [str(path)]  # type: ignore[attr-defined]
    sys.modules[name] = module
    return module


def load_offline(runtime_candidate: Path) -> tuple[ModuleType, ModuleType, ModuleType]:
    _namespace("tools", runtime_candidate.parent)
    _namespace("tools.candidate", runtime_candidate)
    comparison_dir = runtime_candidate / "source_closure_ast_comparison"
    package = _namespace("tools.candidate.source_closure_ast_comparison", comparison_dir)
    module_name = "tools.candidate.source_closure_ast_comparison.offline_batch"
    offline = load_module(comparison_dir / "offline_batch.py", module_name)
    rows = sys.modules["_adamas_source_closure_batch_rows"]
    normalizer = sys.modules["tools.candidate.source_closure_ast_comparison.normalize"]
    require(package.batch_rows is rows, "offline route split the authenticated row module identity")
    return offline, rows, normalizer


def _materialized(rows: ModuleType, run: SyntheticRun,
                  candidate_schema_id: str | None) -> tuple[Any, Any]:
    source_hash = hashlib.sha256(run.SOURCE).hexdigest()
    artifact_hash = hashlib.sha256(run.artifact).hexdigest()
    pair = SimpleNamespace(
        key=SimpleNamespace(source_bytes=len(run.SOURCE), source_sha256=source_hash),
        candidate=SimpleNamespace(
            artifact_bytes=len(run.artifact),
            artifact_sha256=artifact_hash,
            expected_member=dict(run.member),
            parse_status="Complete",
            projection_status="Complete",
        ),
        pin=SimpleNamespace(tree_available=False),
    )
    pair.candidate.expected_member = dict(run.member)
    identity_kwargs: dict[str, Any] = {}
    if candidate_schema_id is not None:
        identity_kwargs["candidate_schema_id"] = candidate_schema_id
    materialized = rows.MaterializedPair(
        pair=pair,
        source_bytes=run.SOURCE,
        candidate_artifact_bytes=run.artifact,
        candidate_capture=copy.deepcopy(run.capture),
        candidate_expected_member=dict(run.member),
        candidate_schema=copy.deepcopy(run.schema),
        pin_schema={},
        pin_tree=None,
        **identity_kwargs,
    )
    return pair, materialized


def check_materialized_metadata(
    rows: ModuleType,
    offline: ModuleType,
    run_v4: SyntheticRun,
    run_v5: SyntheticRun,
    controls: list[str],
) -> None:
    pair4, materialized4 = _materialized(rows, run_v4, None)
    require(materialized4.candidate_schema_id == V4_ID, "MaterializedPair default/explicit v4 identity drifted")
    offline._authenticated_materialized_pair(pair4, materialized4)
    controls.append("v4-materialized-default-route-accepted")

    pair5, materialized5 = _materialized(rows, run_v5, V5_ID)
    offline._authenticated_materialized_pair(pair5, materialized5)
    controls.append("v5-materialized-explicit-route-accepted")
    expect_refusal(
        "MaterializedPair selected identity immutability",
        lambda: setattr(materialized5, "candidate_schema_id", V4_ID),
        FrozenInstanceError,
    )
    controls.append("materialized-selected-id-frozen")

    mutations: list[tuple[str, Callable[[Any], None]]] = [
        ("schema-id", lambda item: item.candidate_schema.__setitem__("schema_id", V4_ID)),
        ("schema-version", lambda item: item.candidate_schema.__setitem__("version", 4)),
        ("capture-id", lambda item: item.candidate_capture.__setitem__("candidate_schema_id", V4_ID)),
        ("capture-version", lambda item: item.candidate_capture.__setitem__("candidate_schema_version", True)),
    ]
    for label, mutate in mutations:
        pair, materialized = _materialized(rows, run_v5, V5_ID)
        mutate(materialized)
        called: list[str] = []

        def normalizer_spy(*args: Any, **kwargs: Any) -> Any:
            called.append("called")
            raise ProbeFailure("normalizer ran before mutable materialized identity was rechecked")

        inputs = SimpleNamespace(materialize_pair=lambda _pair, item=materialized: item)
        expect_refusal(
            f"post-construction materialized {label}",
            lambda: offline._process_pair(inputs, pair, normalizer_spy, lambda *_: None),
            rows.BatchError,
        )
        require(not called, f"normalizer spy ran for post-construction {label}")
        controls.append(f"post-construction-{label}-refused-before-normalizer")


def check_normalizer_selector(
    normalizer: ModuleType,
    run_v4: SyntheticRun,
    run_v5: SyntheticRun,
    pin_schema: dict[str, Any],
    controls: list[str],
) -> None:
    for run, selector, label in ((run_v4, None, "v4-default"), (run_v5, V5_ID, "v5-explicit")):
        kwargs: dict[str, Any] = {}
        if selector is not None:
            kwargs["candidate_schema_id"] = selector
        result = normalizer.normalize_member(
            run.artifact,
            expected_artifact_sha256=run.wire.sha256(run.artifact),
            expected_member=dict(run.member),
            capture=copy.deepcopy(run.capture),
            candidate_schema=copy.deepcopy(run.schema),
            source_bytes=run.SOURCE,
            pin_schema=pin_schema,
            **kwargs,
        )
        require(result.candidate_parse_status == "Complete", f"{label} normalizer did not validate its route")
        require(result.normalization_status != "Rejected", f"{label} normalizer rejected authenticated transport")
        controls.append(f"normalize-member-{label}-accepted")

    implicit_v5 = normalizer.normalize_member(
        run_v5.artifact,
        expected_artifact_sha256=run_v5.wire.sha256(run_v5.artifact),
        expected_member=dict(run_v5.member),
        capture=copy.deepcopy(run_v5.capture),
        candidate_schema=copy.deepcopy(run_v5.schema),
        source_bytes=run_v5.SOURCE,
        pin_schema=pin_schema,
    )
    require(implicit_v5.normalization_status == "Rejected", "v5 was inferred without an explicit selector")
    controls.append("normalize-member-v5-without-selector-refused")


def run_controls(repo_root: Path, implementation_root: Path) -> dict[str, Any]:
    controls: list[str] = []
    with tempfile.TemporaryDirectory(prefix="candidate-route-python-", dir="/private/tmp") as runtime_dir:
        runtime_candidate = _install_runtime_tree(
            implementation_root, repo_root, Path(runtime_dir)
        )
        runtime_wire_path = runtime_candidate / "source_closure_candidate_tree/wire.py"
        wire = load_module(runtime_wire_path, "candidate_wire_v5_routes_probe")
        schema4, schema4_sha, schema5, schema5_sha = _load_schemas(repo_root, implementation_root)
        run4 = SyntheticRun(wire, schema4, schema4_sha, V4_ID)
        run5 = SyntheticRun(wire, schema5, schema5_sha, V5_ID)
        try:
            require(run4.replay(None)["status"] == "Complete", "default v4 run replay failed")
            controls.append("v4-run-index-default-route-accepted")
            require(run5.replay(V5_ID)["status"] == "Complete", "explicit v5 run replay failed")
            controls.append("v5-run-index-explicit-route-accepted")
            legacy_v4_view = copy.deepcopy(run4.verified_view)
            legacy_v4_view.pop("schema", None)
            require(
                run4.replay(None, verified_view=legacy_v4_view)["status"] == "Complete",
                "legacy v4 run replay without a wrapper schema failed",
            )
            controls.append("v4-run-reader-legacy-missing-wrapper-schema-accepted")

            wrong_v4_view_schema = copy.deepcopy(run4.verified_view)
            wrong_v4_view_schema["schema"] = wire.VIEW_SCHEMA_V5
            expect_refusal(
                "v4 run with explicit v5 wrapper schema",
                lambda: run4.replay(None, verified_view=wrong_v4_view_schema),
                wire.CandidateWireError,
            )
            controls.append("v4-run-reader-explicit-wrong-wrapper-schema-refused")

            missing_v5_view_schema = copy.deepcopy(run5.verified_view)
            missing_v5_view_schema.pop("schema", None)
            expect_refusal(
                "v5 run without required wrapper schema",
                lambda: run5.replay(V5_ID, verified_view=missing_v5_view_schema),
                wire.CandidateWireError,
            )
            controls.append("v5-run-reader-missing-wrapper-schema-refused")

            expect_refusal("v5 run with default v4 selector", lambda: run5.replay(None), wire.CandidateWireError)
            expect_refusal("v5 run with v4 selector", lambda: run5.replay(V4_ID), wire.CandidateWireError)
            expect_refusal("v4 run with v5 selector", lambda: run4.replay(V5_ID), wire.CandidateWireError)
            controls.extend(("v5-default-v4-crossselector-refused", "v5-explicit-v4-crossselector-refused", "v4-v5-crossselector-refused"))
            check_artifact_capture_contract(run4, run5, controls)

            offline, rows, normalizer = load_offline(runtime_candidate)
            check_materialized_metadata(rows, offline, run4, run5, controls)
            pin_schema_path = repo_root / PIN_SCHEMA_REL
            pin_schema = json.loads(pin_schema_path.read_text(encoding="utf-8"))
            check_normalizer_selector(normalizer, run4, run5, pin_schema, controls)
        finally:
            run4.close()
            run5.close()
    return {
        "schema": "adamas-v2-candidate-schema-v5-route-synthetic-controls/v1",
        "status": "PASS",
        "control_count": len(controls),
        "controls": controls,
        "scope": "synthetic transport, selected-route, and materialized-metadata checks only",
        "limitations": [
            "the v4-shaped source/tree bytes were resealed synthetically as v5",
            "no production v5 capture, compiler behavior, parser admission, or Pin parity is established",
        ],
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--repo-root", required=True, type=Path)
    parser.add_argument(
        "--implementation-root",
        type=Path,
        default=Path(__file__).resolve().parents[2],
    )
    args = parser.parse_args()
    try:
        result = run_controls(args.repo_root.resolve(strict=True), args.implementation_root.resolve(strict=True))
    except Exception as exc:
        print(f"candidate schema v5 route controls failed: {type(exc).__name__}: {exc}", file=sys.stderr)
        return 1
    print(json.dumps(result, sort_keys=True, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
