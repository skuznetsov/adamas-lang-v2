#!/usr/bin/env python3
"""Gate-backed fault controls for the fixed current-v4 operations.

These controls use temporary files and bounded Python stub children. They
exercise the installed owner-static gate's preflight, no-clobber, persistence,
and post-child stability paths; they do not run the current-source census or a
candidate compiler capture.
"""
from __future__ import annotations

import hashlib
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
from types import ModuleType, SimpleNamespace
from typing import Any, Callable
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
GATE_PATH = ROOT / "tools/candidate/owner_static_method_gate.py"
EXPECTED_MODES = (
    "candidate-v4-view",
    "candidate-v4-full-capture",
    "candidate-v4-run-replay",
)
HEAD = "8d" * 20


class ProbeFailure(AssertionError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ProbeFailure(message)


def load_module(path: Path, name: str) -> ModuleType:
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise ProbeFailure(f"cannot load fixed module: {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


def strict_json(path: Path) -> dict[str, Any]:
    value = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(value, dict):
        raise ProbeFailure(f"expected JSON object at {path}")
    return value


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _child_argv(python: str, marker: Path) -> list[str]:
    script = (
        "from pathlib import Path; import sys; "
        "Path(sys.argv[1]).write_bytes(b'launched\\n'); "
        "sys.stdout.buffer.write(b'stub-stdout\\n'); "
        "sys.stderr.buffer.write(b'stub-stderr\\n')"
    )
    return [python, "-I", "-B", "-S", "-c", script, str(marker)]


class GateFixture:
    """Temporary gate state whose only launched process is a tiny Python stub."""

    def __init__(self, gate: ModuleType, mode: str = "candidate-v4-run-replay"):
        self.gate = gate
        self.temp = tempfile.TemporaryDirectory(prefix="current-v4-gate-", dir="/private/tmp")
        self.root = Path(self.temp.name).resolve(strict=True)
        self.run_root = self.root / "runs"
        self.input_path = self.root / "bound-input.json"
        self.input_path.write_bytes(b"stable synthetic gate input\n")
        self.marker = self.root / "child-launched"
        self.mode = mode
        require(self.mode in EXPECTED_MODES, "helper mode roster does not contain run replay")
        self.label_counter = 0
        self.base_state = {
            "stage": self.mode,
            "head": HEAD,
            "manifest_sha256": "a" * 64,
            "closure_sha256": "b" * 64,
            "schema_sha256": "c" * 64,
            "verified_view_sha256": "d" * 64,
            "run_index_sha256": "e" * 64,
        }
        self.saved_snapshot = gate.snapshot

    def close(self) -> None:
        self.temp.cleanup()

    def next_label(self) -> str:
        self.label_counter += 1
        return f"owner-static-{self.mode}-20261009-{self.label_counter:02d}"

    def environment(self, _base: dict[str, str], _manifest: dict[str, Any], cache: Path) -> dict[str, str]:
        run_dir = cache.parent
        values = {
            "PATH": "/usr/bin:/bin",
            "HOME": str(run_dir / "home"),
            "TMPDIR": str(run_dir / "tmp"),
            "TMP": str(run_dir / "tmp"),
            "TEMP": str(run_dir / "tmp"),
            "CRYSTAL_CACHE_DIR": str(cache),
            "CRYSTAL_PATH": str(self.root / "pin-src"),
            "LC_ALL": "C.UTF-8",
            "SDKROOT": str(self.root / "sdk"),
            "DEVELOPER_DIR": str(self.root / "developer"),
            "LLVM_CONFIG": str(self.root / "llvm-config"),
        }
        require(set(values) == self.gate.PRIVATE_ENV_KEYS, "test env differs from gate's fixed key roster")
        return values

    def current_state(self, outcomes: list[Any] | None = None) -> Callable[..., dict[str, Any]]:
        planned = list(outcomes or [dict(self.base_state)] * 3)
        cursor = {"index": 0}

        def require_state(_mode: str, _label: str, _repo: Path) -> dict[str, Any]:
            index = cursor["index"]
            cursor["index"] += 1
            if index >= len(planned):
                raise ProbeFailure("gate requested more current-state observations than expected")
            outcome = planned[index]
            if isinstance(outcome, BaseException):
                raise outcome
            return dict(outcome)

        return require_state

    def fixed_patches(
        self,
        *,
        state_outcomes: list[Any] | None = None,
        snapshots: list[Any] | None = None,
        heads: list[Any] | None = None,
        output_rows: Callable[..., Any] | None = None,
        patch_helper_state: bool = True,
    ) -> list[Any]:
        gate = self.gate
        selected = ("spec/frontend/synthetic_current_v4_spec.cr",)
        selected_files = (self.input_path,)
        closure = (self.input_path,)
        expected = ("synthetic-output.json",)
        argv = _child_argv(sys.executable, self.marker)
        stack = [
            patch.object(gate, "REPO", self.root),
            patch.object(gate, "RUN_ROOT", self.run_root),
            patch.object(gate, "selected_inputs", return_value=(selected, selected_files)),
            patch.object(gate, "verify_fixed_toolchain", return_value={"manifest": {}, "toolchain_paths": ()}),
            patch.object(gate, "input_closure", return_value=closure),
            patch.object(gate.native, "fixed_environment", side_effect=self.environment),
            patch.object(gate, "git_head", side_effect=heads or [HEAD] * 3),
            patch.object(gate, "command_for", return_value=argv),
            patch.object(gate, "operation_expected_outputs", return_value=list(expected)),
            patch.object(gate, "assert_operation_outputs_absent", return_value=None),
            patch.object(gate.character_operations, "output_rows", side_effect=output_rows or (lambda *_args: [])),
        ]
        if patch_helper_state:
            stack.extend([
                patch.object(
                    gate.current_v4_operations,
                    "require_current_state",
                    side_effect=self.current_state(state_outcomes),
                ),
                patch.object(
                    gate.current_v4_operations,
                    "observe_current_state",
                    return_value=dict(self.base_state),
                ),
            ])
        if snapshots is None:
            stack.append(patch.object(gate, "snapshot", side_effect=lambda paths: self.saved_snapshot(paths)))
        else:
            snapshot_cursor = {"index": 0}

            def snapshot_side_effect(paths: tuple[Path, ...]) -> list[dict[str, Any]]:
                index = snapshot_cursor["index"]
                snapshot_cursor["index"] += 1
                if index >= len(snapshots):
                    return self.saved_snapshot(paths)
                outcome = snapshots[index]
                if isinstance(outcome, BaseException):
                    raise outcome
                if callable(outcome):
                    return outcome(paths)
                return outcome

            stack.append(patch.object(gate, "snapshot", side_effect=snapshot_side_effect))
        return stack

    def run_main(self, action: str, *, state_outcomes: list[Any] | None = None,
                 snapshots: list[Any] | None = None, heads: list[Any] | None = None,
                 output_rows: Callable[..., Any] | None = None,
                 patch_helper_state: bool = True,
                 label: str | None = None) -> tuple[int, Path, list[Any]]:
        gate = self.gate
        label = label or self.next_label()
        run_dir = self.run_root / label
        patches = self.fixed_patches(
            state_outcomes=state_outcomes,
            snapshots=snapshots,
            heads=heads,
            output_rows=output_rows,
            patch_helper_state=patch_helper_state,
        )
        with __import__("contextlib").ExitStack() as stack:
            for item in patches:
                stack.enter_context(item)
            stack.enter_context(patch.object(gate.sys, "argv", [str(GATE_PATH), "--mode", self.mode, action, "--label", label]))
            gate.ACTIVE.clear()
            code = gate.main()
        return code, run_dir, patches


class RealStateFixture(GateFixture):
    """A clean temporary Git checkout for calls through the real policy API."""

    def __init__(self, gate: ModuleType, mode: str = "candidate-v4-view"):
        super().__init__(gate, mode)
        self.run_root = self.root / ".cache/oracle/verification/owner-static-method/test-gate/runs"
        self.context_root = self.run_root.parent / "contexts"
        (self.root / ".gitignore").write_text(".cache/\n", encoding="utf-8")
        self._git("init", "--quiet")
        self._git("config", "user.name", "Synthetic Current V4 Test")
        self._git("config", "user.email", "current-v4-test@example.invalid")
        self._git("add", ".gitignore", self.input_path.name)
        self._git("commit", "--quiet", "-m", "synthetic current-v4 state fixture")
        self.head = self._git("rev-parse", "HEAD").strip()
        require(len(self.head) == 40, "temporary Git fixture did not produce a full commit id")

    def _git(self, *args: str) -> str:
        result = subprocess.run(
            ["/opt/homebrew/bin/git", *args],
            cwd=self.root,
            check=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=10,
            env={"PATH": "/opt/homebrew/bin:/usr/bin:/bin", "HOME": str(self.root)},
        )
        return result.stdout.decode("utf-8", "strict")

    def context_document(
        self,
        helper: ModuleType,
        stage_name: str,
        label: str,
        *,
        context_head: str | None = None,
        member_count: int = 1,
    ) -> dict[str, Any]:
        """Build only the closed identity envelope needed by state tests.

        This fixture intentionally does not claim that its census or operation
        predecessors were produced successfully. It tests the helper's clean
        HEAD/status and context-identity boundary only.
        """
        date, attempt = label.rsplit("-", 2)[1:]
        stage = helper.Stage[stage_name]
        expected_label = helper.stage_label(stage, date, int(attempt))
        require(label == expected_label, "synthetic context label is not stage-derived")
        bound_head = context_head or self.head
        package, plan, record, _stdout, _stderr, manifest = helper._fixed_census_paths(bound_head, 1)
        run_dir = helper._run_dir(self.root, label)
        context_path = helper._context_path(self.root, label)
        mode = stage.value
        return {
            "schema": helper.CONTEXT_SCHEMA,
            "status": "PREPARED_ONLY",
            "stage": stage.name,
            "mode": mode,
            "label": label,
            "run_date": date,
            "operation_attempt": int(attempt),
            "head": bound_head,
            "census_attempt": 1,
            "census_package": str(package),
            "plan_path": str(plan),
            "plan_sha256": "a" * 64,
            "record_path": str(record),
            "record_sha256": "b" * 64,
            "manifest_path": str(manifest),
            "manifest_sha256": "c" * 64,
            "closure_sha256": "d" * 64,
            "member_count": member_count,
            "pin": {
                "version": helper.PIN_VERSION,
                "commit": helper.PIN_COMMIT,
                "tree": helper.PIN_TREE,
            },
            "schema_path": str(self.root / helper.SCHEMA_RELATIVE),
            "schema_sha256": "e" * 64,
            "context_path": str(context_path),
            "run_dir": str(run_dir),
            "expected_outputs": [
                str(path) for path in helper.expected_outputs(mode, label, run_dir, self.root)
            ],
            "predecessors": {},
        }

    def write_context(self, helper: ModuleType, stage_name: str, label: str, *,
                      context_head: str | None = None, member_count: int = 1) -> Path:
        self.context_root.mkdir(parents=True, exist_ok=True)
        path = self.context_root / f"{label}.json"
        raw = (json.dumps(
            self.context_document(helper, stage_name, label,
                                  context_head=context_head, member_count=member_count),
            sort_keys=True, indent=2,
        ) + "\n").encode("utf-8")
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        try:
            with os.fdopen(fd, "wb") as stream:
                stream.write(raw)
                stream.flush()
                os.fsync(stream.fileno())
        except BaseException:
            try:
                path.unlink()
            except OSError:
                pass
            raise
        return path

    def replace_context(self, path: Path, document: dict[str, Any]) -> None:
        raw = (json.dumps(document, sort_keys=True, indent=2) + "\n").encode("utf-8")
        fd = os.open(path, os.O_WRONLY | os.O_TRUNC | getattr(os, "O_NOFOLLOW", 0))
        try:
            with os.fdopen(fd, "wb") as stream:
                stream.write(raw)
                stream.flush()
                os.fsync(stream.fileno())
        except BaseException:
            raise

    def install_context(self, helper: ModuleType, *, context_head: str | None = None,
                        member_count: int = 1) -> tuple[str, Path]:
        label = helper.stage_label(helper.Stage.VIEW, "20261009", 1)
        path = self.write_context(helper, "VIEW", label, context_head=context_head,
                                  member_count=member_count)
        return label, path

    def run_with_real_policy(self, helper: ModuleType, label: str, *,
                             before_require: Callable[[int], None] | None = None) -> tuple[int, Path]:
        """Run the actual gate against actual temp-Git policy checks.

        The gate's compiler command/input scan stays a bounded stub; only the
        context and clean-Git state API is real. This isolates the authority
        boundary under test without constructing census predecessors.
        """
        gate = self.gate
        real_require = helper.require_current_state
        calls = {"count": 0}

        def observed_require(mode: str, selected_label: str, repo: Path) -> dict[str, Any]:
            result = real_require(mode, selected_label, repo)
            calls["count"] += 1
            if before_require is not None:
                before_require(calls["count"])
            return result

        fixed = self.fixed_patches(
            heads=[self.head] * 3,
            patch_helper_state=False,
        )
        with __import__("contextlib").ExitStack() as stack:
            for item in fixed:
                stack.enter_context(item)
            stack.enter_context(patch.object(gate, "command_for", return_value=_child_argv(sys.executable, self.marker)))
            stack.enter_context(patch.object(helper, "require_current_state", side_effect=observed_require))
            stack.enter_context(patch.object(gate.sys, "argv", [
                str(GATE_PATH), "--mode", "candidate-v4-view", "--run", "--label", label,
            ]))
            gate.ACTIVE.clear()
            code = gate.main()
        return code, self.run_root / label


def _load_gate() -> ModuleType:
    if str(ROOT) not in sys.path:
        sys.path.insert(0, str(ROOT))
    return load_module(GATE_PATH, "synthetic_owner_static_gate")


def _test_gate_clean_child(gate: ModuleType) -> None:
    fixture = GateFixture(gate)
    try:
        code, run_dir, _ = fixture.run_main("--run")
        record = strict_json(run_dir / "record.json")
        stdout = (run_dir / "stdout.raw").read_bytes()
        stderr = (run_dir / "stderr.raw").read_bytes()
        require(code == 0, f"clean stub run returned {code}")
        require(fixture.marker.read_bytes() == b"launched\n", "clean run did not launch exactly the stub child")
        require(record["result"]["exit_code"] == 0 and record["inputs_stable"], "clean run record is not successful and stable")
        require(stdout == b"stub-stdout\n" and stderr == b"stub-stderr\n", "clean raw streams differ from stub bytes")
        require(record["stdout_sha256"] == digest(stdout) and record["stderr_sha256"] == digest(stderr), "clean raw hashes do not match persisted streams")
        require(record["private_env_keys"] == sorted(gate.PRIVATE_ENV_KEYS), "gate did not retain the fixed private environment roster")
        require(record["child_timeout_max_seconds"] == 115 and record["whole_run_timeout_seconds"] == 120
                and record["post_reserve_seconds"] == 5 and record["combined_raw_output_cap_bytes"] == 1024 * 1024,
                "gate bounds changed in the synthetic clean run")
    finally:
        fixture.close()


def _test_preflight_refusal_and_prelaunch_zero_child(gate: ModuleType) -> None:
    # A helper refusal at preflight is retained without launching a child.
    # This is a gate persistence control, not a claim about context/H policy.
    first = GateFixture(gate)
    try:
        code, run_dir, _ = first.run_main("--run", state_outcomes=[RuntimeError("context H differs from live H")])
        record = strict_json(run_dir / "record.json")
        require(code == 2, "preflight helper refusal was not retained")
        require(not first.marker.exists(), "preflight refusal launched the child")
        require(record["profile"] == "owner-static-native-prelaunch-failure-v1" and not record["child_launched"],
                "preflight refusal did not persist a no-child receipt")
        require("context H" in record["current_state_preflight_error"], "preflight receipt lost the context-H refusal")
    finally:
        first.close()

    second = GateFixture(gate)
    try:
        state = dict(second.base_state)
        code, run_dir, _ = second.run_main(
            "--run",
            state_outcomes=[state, RuntimeError("repository changed immediately before launch")],
        )
        record = strict_json(run_dir / "record.json")
        require(code == 2, "immediate-prelaunch drift was not refused")
        require(not second.marker.exists(), "immediate-prelaunch refusal launched the child")
        require(record["profile"] == "owner-static-native-prelaunch-failure-v1" and record["child_launched"] is False,
                "immediate-prelaunch failure did not retain a no-child record")
        require("current_state_prelaunch_error" in record and record["stdout_bytes"] == 0 and record["stderr_bytes"] == 0,
                "immediate-prelaunch failure receipt lacks error or zero-stream evidence")
    finally:
        second.close()


def _test_post_child_failures_keep_raw_receipts(gate: ModuleType) -> None:
    # The state sequence is preflight, immediate prelaunch, then after-child.
    fixture = GateFixture(gate)
    try:
        states = [dict(fixture.base_state), dict(fixture.base_state), dict(fixture.base_state, head="ee" * 20)]
        code, run_dir, _ = fixture.run_main("--run", state_outcomes=states)
        record = strict_json(run_dir / "record.json")
        require(code == 2 and fixture.marker.exists(), "post-child context drift did not invalidate an executed child")
        require(not record["inputs_stable"], "post-child context drift was reported stable")
        require(record["current_state_after_child"] == states[2], "post-child drift observation was not retained")
        require((run_dir / "stdout.raw").read_bytes() == b"stub-stdout\n", "post-child drift lost stdout")
        require((run_dir / "stderr.raw").read_bytes() == b"stub-stderr\n", "post-child drift lost stderr")
    finally:
        fixture.close()

    for failure_kind in ("snapshot", "head"):
        fixture = GateFixture(gate)
        try:
            if failure_kind == "snapshot":
                snapshots: list[Any] = [
                    lambda paths: fixture.saved_snapshot(paths),
                    lambda paths: fixture.saved_snapshot(paths),
                    OSError("synthetic post-child snapshot failure"),
                ]
                heads: list[Any] | None = None
            else:
                snapshots = None
                heads = [HEAD, HEAD, OSError("synthetic post-child HEAD failure")]
            code, run_dir, _ = fixture.run_main("--run", snapshots=snapshots, heads=heads)
            record = strict_json(run_dir / "record.json")
            require(code == 2 and fixture.marker.exists(), f"post-child {failure_kind} failure did not retain an executed receipt")
            require((run_dir / "stdout.raw").read_bytes() == b"stub-stdout\n", f"post-child {failure_kind} failure lost stdout")
            require((run_dir / "stderr.raw").read_bytes() == b"stub-stderr\n", f"post-child {failure_kind} failure lost stderr")
            expected_key = "post_input_snapshot_error" if failure_kind == "snapshot" else "post_head_error"
            require(expected_key in record["result"], f"post-child {failure_kind} failure was not recorded")
            require(not record["inputs_stable"], f"post-child {failure_kind} failure was reported stable")
        finally:
            fixture.close()


def _test_output_collection_failure_and_no_clobber(gate: ModuleType) -> None:
    fixture = GateFixture(gate)
    try:
        def fail_output_rows(*_args: Any) -> Any:
            raise RuntimeError("synthetic current-v4 output collection failure")

        code, run_dir, _ = fixture.run_main("--run", output_rows=fail_output_rows)
        record = strict_json(run_dir / "record.json")
        require(code == 2 and fixture.marker.exists(), "output collection error did not fail after child execution")
        require(record["result"].get("output_collection_error") == "RuntimeError: synthetic current-v4 output collection failure",
                "output collection failure was not sealed in the result")
        stdout = (run_dir / "stdout.raw").read_bytes()
        stderr = (run_dir / "stderr.raw").read_bytes()
        require(stdout == b"stub-stdout\n" and stderr == b"stub-stderr\n", "output collection failure lost raw streams")
        require(record["stdout_sha256"] == digest(stdout) and record["stderr_sha256"] == digest(stderr),
                "output collection failure receipt hashes do not match raw files")
    finally:
        fixture.close()

    fixture = GateFixture(gate)
    try:
        label = fixture.next_label()
        existing = fixture.run_root / label
        existing.mkdir(parents=True)
        sentinel = existing / "sentinel"
        sentinel.write_bytes(b"keep this existing run")
        argv = _child_argv(sys.executable, fixture.marker)
        args = SimpleNamespace(mode=fixture.mode, label=label)
        gate.ACTIVE.clear()
        with patch.object(gate, "RUN_ROOT", fixture.run_root):
            try:
                gate.run_mode(args, ("fixed",), (fixture.input_path,), (fixture.input_path,), {"manifest": {}})
            except gate.GateError as exc:
                require("no-clobber" in str(exc), f"existing run failed for wrong reason: {exc}")
            else:
                raise ProbeFailure("existing run directory was reused")
        require(sentinel.read_bytes() == b"keep this existing run", "no-clobber changed an existing output")
        require(not fixture.marker.exists(), "no-clobber refusal launched the child")
        require(not (existing / "record.json").exists(), "no-clobber refusal wrote into an existing run")
        require(argv[0] == sys.executable, "stub executable changed unexpectedly")
    finally:
        fixture.close()


def _test_fixed_helper_surface(gate: ModuleType) -> None:
    helper = gate.current_v4_operations
    modes = tuple(helper.MODES)
    require(modes == EXPECTED_MODES, f"fixed current-v4 mode roster changed: {modes}")
    required = ("command", "extra_inputs", "expected_outputs", "output_rows", "require_current_state", "observe_current_state", "create_context")
    missing = [name for name in required if not callable(getattr(helper, name, None))]
    require(not missing, f"current-v4 helper is missing fixed APIs: {missing}")
    operations = gate.character_operations
    for mode in modes:
        fixed_paths = operations.selected_paths(mode)
        require(fixed_paths, f"fixed operation has no selected path: {mode}")
        require(all(isinstance(path, str) and not Path(path).is_absolute() and ".." not in Path(path).parts for path in fixed_paths),
                f"operation contains an unsafe selected path: {mode}")
    # Exercise the pure closed selector/label layer here. Fixed argv templates
    # are checked against a synthetic identity envelope without asserting that
    # its census or predecessor files exist.
    stage = helper.Stage.CAPTURE
    selectors = helper.validate_selectors(helper.StageSelectors(
        stage=stage,
        census_attempt=1,
        operation_attempt=2,
        run_date="20261009",
        view_attempt=1,
        view_run_date="20261008",
    ))
    require(selectors.stage is stage, "valid CAPTURE selector was not preserved")
    label = helper.stage_label(stage, selectors.run_date, selectors.operation_attempt)
    require(label == "owner-static-candidate-v4-full-capture-20261009-02", "capture label differs from the fixed template")
    invalid = (
        helper.StageSelectors(stage, True, 2, "20261009", 1, "20261008"),
        helper.StageSelectors(stage, 1, 2, "20260230", 1, "20261008"),
        helper.StageSelectors(stage, 1, 2, "20261009"),
    )
    for malformed in invalid:
        try:
            helper.validate_selectors(malformed)
        except helper.PolicyError:
            continue
        raise ProbeFailure(f"invalid fixed stage selectors were accepted: {malformed}")


def _test_fixed_command_templates(gate: ModuleType) -> None:
    helper = gate.current_v4_operations
    fixture = RealStateFixture(gate)
    try:
        view_label = helper.stage_label(helper.Stage.VIEW, "20261009", 1)
        view_run = helper._run_dir(fixture.root, view_label)
        view_doc = fixture.context_document(helper, "VIEW", view_label)
        view_argv = helper._build_command(helper.Stage.VIEW.value, view_label, view_run, fixture.root, view_doc)
        require(view_argv[:4] == [str(helper.PYTHON), "-I", "-B", "-S"],
                "VIEW command lost its fixed isolated Python invocation")
        require(view_argv[4] == helper.VIEW_SCRIPT and "--output" in view_argv,
                "VIEW command differs from its fixed script/output contract")

        capture_label = helper.stage_label(helper.Stage.CAPTURE, "20261009", 1)
        capture_run = helper._run_dir(fixture.root, capture_label)
        capture_doc = fixture.context_document(helper, "CAPTURE", capture_label)
        capture_doc["predecessors"] = {"view": {
            "primary_output_path": str(view_run / "verified-view.json"),
            "primary_output_sha256": "a" * 64,
        }}
        capture_argv = helper._build_command(
            helper.Stage.CAPTURE.value, capture_label, capture_run, fixture.root, capture_doc,
        )
        require(capture_argv[0] == str(fixture.root / helper.CRYSTAL_RELATIVE)
                and capture_argv[1] == helper.CAPTURE_SCRIPT,
                "CAPTURE command differs from its fixed compiler/script contract")
        require("--output-dir" in capture_argv and "--schema-sha256" in capture_argv,
                "CAPTURE command omitted fixed output/schema bindings")

        replay_label = helper.stage_label(helper.Stage.REPLAY, "20261009", 1)
        replay_run = helper._run_dir(fixture.root, replay_label)
        replay_doc = fixture.context_document(helper, "REPLAY", replay_label)
        replay_doc["predecessors"] = {
            "view": {
                "primary_output_path": str(view_run / "verified-view.json"),
                "primary_output_sha256": "a" * 64,
            },
            "capture": {
                "label": capture_label,
                "primary_output_sha256": "f" * 64,
            },
        }
        replay_argv = helper._build_command(
            helper.Stage.REPLAY.value, replay_label, replay_run, fixture.root, replay_doc,
        )
        require(replay_argv[:4] == [str(helper.PYTHON), "-I", "-B", "-S"]
                and replay_argv[4] == helper.REPLAY_SCRIPT,
                "REPLAY command differs from its fixed isolated Python/script contract")
        require("--index-sha256" in replay_argv and "--schema-sha256" in replay_argv,
                "REPLAY command omitted fixed index/schema bindings")
        for name, argv in (("VIEW", view_argv), ("CAPTURE", capture_argv), ("REPLAY", replay_argv)):
            require("--member-order" not in argv, f"{name} command widened to a fixed member order")
    finally:
        fixture.close()


def _test_real_context_and_git_boundaries(gate: ModuleType) -> None:
    helper = gate.current_v4_operations

    clean = RealStateFixture(gate)
    try:
        label, context_path = clean.install_context(helper)
        state = helper.require_current_state(helper.Stage.VIEW.value, label, clean.root)
        require(set(state) == {"head", "git_status_bytes", "git_status_sha256", "context_sha256"},
                "live state API returned an unexpected result shape")
        require(state["head"] == clean.head and state["git_status_bytes"] == 0
                and state["git_status_sha256"] == helper.EMPTY_SHA256,
                "clean temporary Git context was not accepted with an empty status")
        require(state["context_sha256"] == digest(context_path.read_bytes()),
                "live state did not bind the exact context bytes")
        observed = helper.observe_current_state(clean.root)
        require(observed["head"] == clean.head and observed["git_status_bytes"] == 0
                and observed["context_sha256"] is None,
                "unlabelled live Git observation differs from the clean repository")
    finally:
        clean.close()

    wrong_head = RealStateFixture(gate)
    try:
        wrong_label, _ = wrong_head.install_context(helper, context_head="ee" * 20)
        code, run_dir = wrong_head.run_with_real_policy(helper, wrong_label)
        record = strict_json(run_dir / "record.json")
        require(code == 2 and not wrong_head.marker.exists(),
                "wrong context-bound HEAD did not fail before child launch")
        require("live Git HEAD differs" in record.get("current_state_preflight_error", ""),
                "wrong HEAD receipt does not identify the context-bound mismatch")
        require(record["current_state_preflight"]["head"] == wrong_head.head
                and record["current_state_preflight"]["git_status_bytes"] == 0,
                "wrong HEAD failure did not retain the observed clean live state")
    finally:
        wrong_head.close()

    dirty = RealStateFixture(gate)
    try:
        dirty_label, _ = dirty.install_context(helper)
        dirty.input_path.write_bytes(b"modified after the synthetic commit\n")
        code, run_dir = dirty.run_with_real_policy(helper, dirty_label)
        record = strict_json(run_dir / "record.json")
        require(code == 2 and not dirty.marker.exists(),
                "dirty preflight repository launched a child")
        require("live Git status is not empty" in record.get("current_state_preflight_error", ""),
                "dirty preflight receipt does not name the Git-status refusal")
        require(record["current_state_preflight"]["git_status_bytes"] > 0,
                "dirty preflight failure lost observed status bytes")
    finally:
        dirty.close()

    prelaunch_dirty = RealStateFixture(gate)
    try:
        label, _ = prelaunch_dirty.install_context(helper)

        def dirty_after_preflight(call: int) -> None:
            if call == 1:
                prelaunch_dirty.input_path.write_bytes(b"changed after first state check\n")

        code, run_dir = prelaunch_dirty.run_with_real_policy(
            helper, label, before_require=dirty_after_preflight,
        )
        record = strict_json(run_dir / "record.json")
        require(code == 2 and not prelaunch_dirty.marker.exists(),
                "repository dirtied between preflight and launch reached the child")
        require("current_state_prelaunch_error" in record,
                "immediate-prelaunch Git drift was not retained")
        require(record["current_state_prelaunch"]["git_status_bytes"] > 0,
                "immediate-prelaunch refusal lost the observed dirty status")
    finally:
        prelaunch_dirty.close()

    changed_context = RealStateFixture(gate)
    try:
        label, context_path = changed_context.install_context(helper)

        def drift_context_after_preflight(call: int) -> None:
            if call == 1:
                changed_context.replace_context(
                    context_path,
                    changed_context.context_document(helper, "VIEW", label, member_count=2),
                )

        code, run_dir = changed_context.run_with_real_policy(
            helper, label, before_require=drift_context_after_preflight,
        )
        record = strict_json(run_dir / "record.json")
        require(code == 2 and not changed_context.marker.exists(),
                "context-byte drift between preflight and launch reached the child")
        require("current-v4 repository state changed after preflight"
                in record.get("current_state_prelaunch_error", ""),
                "context-byte drift was not rejected as a state transition")
        require(record["current_state_preflight"]["context_sha256"]
                != record["current_state_prelaunch"]["context_sha256"],
                "context drift receipt did not expose distinct context digests")
    finally:
        changed_context.close()

    changed_census_identity = RealStateFixture(gate)
    try:
        label, context_path = changed_census_identity.install_context(helper)

        def drift_census_digest_after_preflight(call: int) -> None:
            if call == 1:
                document = changed_census_identity.context_document(helper, "VIEW", label)
                # Keep a well-formed SHA while changing the census-plan identity
                # sealed by the context. The gate must notice the changed
                # context bytes before launching its child. This is a gate
                # identity-drift control; census artifact validity is exercised
                # by the separate census-validation tests.
                document["plan_sha256"] = "f" * 64
                changed_census_identity.replace_context(context_path, document)

        code, run_dir = changed_census_identity.run_with_real_policy(
            helper, label, before_require=drift_census_digest_after_preflight,
        )
        record = strict_json(run_dir / "record.json")
        require(code == 2 and not changed_census_identity.marker.exists(),
                "census-plan identity drift between preflight and launch reached the child")
        require("current-v4 repository state changed after preflight"
                in record.get("current_state_prelaunch_error", ""),
                "census-plan identity drift was not rejected as a state transition")
        require(record["current_state_preflight"]["context_sha256"]
                != record["current_state_prelaunch"]["context_sha256"],
                "census-plan identity drift did not change the sealed context digest")
    finally:
        changed_census_identity.close()


def _test_command_recomposes_census_and_schema_bindings(gate: ModuleType) -> None:
    """Exercise the consuming boundary against validator-returned identities.

    The census validator itself has its own artifact-replay controls. Here its
    typed result is stubbed at the narrow seam so this test isolates whether a
    command recomposes the context's sealed census/schema identities instead
    of trusting hashes carried only by context JSON.
    """
    helper = gate.current_v4_operations
    fixture = RealStateFixture(gate)
    try:
        label, _context_path = fixture.install_context(helper)
        doc = fixture.context_document(helper, "VIEW", label)
        package, plan, record, _stdout, _stderr, manifest = helper._fixed_census_paths(
            fixture.head, doc["census_attempt"],
        )
        census = SimpleNamespace(
            package=package,
            plan_path=plan,
            record_path=record,
            manifest_path=manifest,
            head=fixture.head,
            manifest_sha256=doc["manifest_sha256"],
            closure_sha256=doc["closure_sha256"],
            pin=(helper.PIN_VERSION, helper.PIN_COMMIT, helper.PIN_TREE),
            member_count=doc["member_count"],
            plan_sha256=doc["plan_sha256"],
            record_sha256=doc["record_sha256"],
        )
        schema_loader = SimpleNamespace(
            load_verified_schema_binding=lambda _repo, _path: ({}, doc["schema_sha256"]),
        )
        run_dir = helper._run_dir(fixture.root, label)

        with patch.object(helper, "_validate_census_artifact", return_value=census), \
             patch.object(helper, "_load_fixed_module", return_value=schema_loader):
            argv = helper.command(helper.Stage.VIEW.value, label, run_dir, fixture.root)
        require(argv[4] == helper.VIEW_SCRIPT,
                "a validator-consistent context did not produce the fixed VIEW command")

        changed_census = SimpleNamespace(**vars(census))
        changed_census.plan_sha256 = "f" * 64
        with patch.object(helper, "_validate_census_artifact", return_value=changed_census), \
             patch.object(helper, "_load_fixed_module", return_value=schema_loader):
            try:
                helper.command(helper.Stage.VIEW.value, label, run_dir, fixture.root)
            except helper.PolicyError as exc:
                require("plan_sha256" in str(exc),
                        f"changed validator plan digest refused for an unrelated reason: {exc}")
            else:
                raise ProbeFailure("command trusted a census plan digest that differed from its context")

        bad_schema_loader = SimpleNamespace(
            load_verified_schema_binding=lambda _repo, _path: ({}, "f" * 64),
        )
        with patch.object(helper, "_validate_census_artifact", return_value=census), \
             patch.object(helper, "_load_fixed_module", return_value=bad_schema_loader):
            try:
                helper.command(helper.Stage.VIEW.value, label, run_dir, fixture.root)
            except helper.PolicyError as exc:
                require("schema-map bytes" in str(exc),
                        f"changed schema digest refused for an unrelated reason: {exc}")
            else:
                raise ProbeFailure("command trusted a schema digest that differed from its context")
    finally:
        fixture.close()


def main() -> int:
    gate = _load_gate()
    _test_fixed_helper_surface(gate)
    _test_fixed_command_templates(gate)
    _test_real_context_and_git_boundaries(gate)
    _test_command_recomposes_census_and_schema_bindings(gate)
    _test_gate_clean_child(gate)
    _test_preflight_refusal_and_prelaunch_zero_child(gate)
    _test_post_child_failures_keep_raw_receipts(gate)
    _test_output_collection_failure_and_no_clobber(gate)
    print(json.dumps({
        "status": "PASS",
        "scope": "fixed current-v4 helper surface and owner-static gate failure persistence with bounded Python stub children",
        "modes": list(EXPECTED_MODES),
        "current_corpus_capture": False,
        "candidate_semantic_parity": False,
    }, sort_keys=True))
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (ProbeFailure, OSError, ValueError, RuntimeError) as exc:
        print(f"current-v4 gate control failed: {type(exc).__name__}: {exc}", file=sys.stderr)
        raise SystemExit(1)
