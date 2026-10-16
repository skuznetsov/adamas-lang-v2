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
        self.temp = tempfile.TemporaryDirectory(prefix="current-v4-gate-")
        self.root = Path(self.temp.name).resolve(strict=True)
        self.run_root = self.root / "runs"
        self.input_path = self.root / "bound-input.json"
        self.input_path.write_bytes(b"stable synthetic gate input\n")
        self.llvm_config = self.root / "llvm-config"
        self.llvm_config.write_bytes(b"synthetic gate fixture llvm-config\n")
        self.llvm_config.chmod(0o755)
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
            patch.object(gate, "verify_fixed_toolchain", return_value={
                "manifest": {}, "toolchain_paths": (), "llvm_config": self.llvm_config,
            }),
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
        self._git("add", ".gitignore", self.input_path.name, self.llvm_config.name)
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


def _capture_fixture(gate: ModuleType) -> GateFixture:
    fixture = GateFixture(gate, mode="candidate-v4-full-capture")
    fixture.run_root = fixture.root / ".cache/oracle/verification/owner-static-method/test-gate/runs"
    return fixture


def _capture_output_check_command(
    fixture: GateFixture,
    *,
    exit_code: int = 0,
) -> Callable[..., list[str]]:
    def command_for(
        _mode: str,
        _selected: tuple[str, ...],
        *,
        label: str | None = None,
        gate_run_dir: Path | None = None,
    ) -> list[str]:
        require(label is not None and gate_run_dir is not None,
                "CAPTURE gate omitted its fixed label or run directory")
        output_dir = gate_run_dir / "candidate-run"
        script = (
            "from pathlib import Path\n"
            "import sys\n"
            "out = Path(sys.argv[1])\n"
            "marker = Path(sys.argv[2])\n"
            "if not out.is_dir() or out.is_symlink():\n"
            "    sys.stderr.write('CAPTURE_OUTPUT_DIRECTORY_NOT_PREPARED\\n')\n"
            "    raise SystemExit(17)\n"
            "marker.write_bytes(b'prepared\\n')\n"
        )
        if exit_code:
            script += f"raise SystemExit({exit_code})\n"
        return [sys.executable, "-I", "-B", "-S", "-c", script,
                str(output_dir), str(fixture.marker)]

    return command_for


def _run_capture_gate(
    gate: ModuleType,
    fixture: GateFixture,
    command_for: Callable[..., list[str]],
    *,
    prepare_output: Callable[..., Path] | None = None,
    require_state: Callable[..., dict[str, Any]] | None = None,
    monotonic_values: list[float] | None = None,
    popen_error: OSError | None = None,
) -> tuple[int, str, Path]:
    real_expected_outputs = gate.operation_expected_outputs
    real_assert_outputs_absent = gate.assert_operation_outputs_absent
    label = fixture.next_label()
    with __import__("contextlib").ExitStack() as stack:
        if monotonic_values is not None:
            pending_times = list(monotonic_values)
            real_monotonic = time.monotonic

            def controlled_monotonic() -> float:
                if pending_times:
                    return pending_times.pop(0)
                return real_monotonic()

            stack.enter_context(patch.object(
                gate.time, "monotonic", side_effect=controlled_monotonic,
            ))
        if popen_error is not None:
            stack.enter_context(patch.object(
                gate.subprocess, "Popen", side_effect=popen_error,
            ))
        for item in fixture.fixed_patches():
            stack.enter_context(item)
        # These two gate checks retain their actual fixed-path implementation.
        stack.enter_context(patch.object(
            gate, "operation_expected_outputs", side_effect=real_expected_outputs,
        ))
        stack.enter_context(patch.object(
            gate, "assert_operation_outputs_absent", side_effect=real_assert_outputs_absent,
        ))
        stack.enter_context(patch.object(gate, "command_for", side_effect=command_for))
        if prepare_output is not None:
            stack.enter_context(patch.object(
                gate.current_v4_operations,
                "prepare_capture_output_directory",
                side_effect=prepare_output,
            ))
        if require_state is not None:
            stack.enter_context(patch.object(
                gate.current_v4_operations, "require_current_state", side_effect=require_state,
            ))
        stack.enter_context(patch.object(gate.sys, "argv", [
            str(GATE_PATH), "--mode", fixture.mode, "--run", "--label", label,
        ]))
        gate.ACTIVE.clear()
        code = gate.main()
    return code, label, fixture.run_root / label


def _test_capture_child_receives_prepared_output_directory(gate: ModuleType) -> None:
    """Run the real gate lifecycle and require its fixed CAPTURE path at launch.

    The bounded child checks the exact `candidate-run` path derived from the
    gate run directory. It does not mock or create that output directory. This
    is a regression control for the owner-static gate's pre-child claim step;
    post-child candidate receipt validation remains outside this synthetic
    lifecycle test.
    """
    fixture = _capture_fixture(gate)
    try:
        code, label, run_dir = _run_capture_gate(
            gate, fixture, _capture_output_check_command(fixture),
        )
        record = strict_json(run_dir / "record.json")
        expected_output = str((run_dir / "candidate-run").relative_to(fixture.root))
        output_dir = run_dir / "candidate-run"
        require(record["expected_outputs"] == [expected_output],
                "CAPTURE receipt did not preserve the fixed candidate-run output path")
        require(code == 0 and fixture.marker.read_bytes() == b"prepared\n",
                "CAPTURE child did not observe the gate-prepared candidate-run directory; "
                f"exit={record['result'].get('exit_code')}, "
                f"stderr={(run_dir / 'stderr.raw').read_bytes()!r}")
        require(output_dir.stat().st_mode & 0o777 == 0o700,
                "gate-prepared candidate-run directory does not have fixed mode 0700")
    finally:
        fixture.close()


def _test_capture_leaf_collisions_refuse_without_child(gate: ModuleType) -> None:
    helper = gate.current_v4_operations
    for kind in ("file", "empty-directory", "populated-directory", "live-symlink", "dangling-symlink"):
        fixture = _capture_fixture(gate)
        try:
            real_prepare = helper.prepare_capture_output_directory
            symlink_target = fixture.root / "preserved-symlink-target"
            if kind == "live-symlink":
                (symlink_target / "sentinel").parent.mkdir()
                (symlink_target / "sentinel").write_bytes(b"preserve live symlink target\n")

            def prepare_with_collision(
                mode: str,
                label: str,
                gate_run_dir: Path,
                repo: Path,
                *,
                collision_kind: str = kind,
            ) -> Path:
                target = gate_run_dir / "candidate-run"
                if collision_kind == "file":
                    target.write_bytes(b"preserve existing file\n")
                elif collision_kind == "empty-directory":
                    target.mkdir()
                elif collision_kind == "populated-directory":
                    target.mkdir()
                    (target / "sentinel").write_bytes(b"preserve existing directory\n")
                else:
                    target.symlink_to(symlink_target)
                return real_prepare(mode, label, gate_run_dir, repo)

            code, _label, run_dir = _run_capture_gate(
                gate, fixture, _capture_output_check_command(fixture),
                prepare_output=prepare_with_collision,
            )
            target = run_dir / "candidate-run"
            record = strict_json(run_dir / "record.json")
            require(code == 2 and record["profile"] == "owner-static-native-prelaunch-failure-v1"
                    and record["child_launched"] is False,
                    f"CAPTURE {kind} collision was not a no-child refusal")
            require(record["phase"] == "capture-output-preparation"
                    and "capture-output-preparation refused" in record["error"],
                    f"CAPTURE {kind} collision lacks a truthful preparation-phase error")
            require(record.get("current_state_prelaunch_error") is None,
                    f"CAPTURE {kind} collision was mislabeled as a current-state error")
            require(not fixture.marker.exists(), f"CAPTURE {kind} collision launched its child")
            require((run_dir / "stdout.raw").read_bytes() == b""
                    and (run_dir / "stderr.raw").read_bytes() == b"",
                    f"CAPTURE {kind} collision did not retain zero-byte child streams")
            if kind == "file":
                require(target.read_bytes() == b"preserve existing file\n",
                        "CAPTURE file collision was changed")
            elif kind == "empty-directory":
                require(target.is_dir() and list(target.iterdir()) == [],
                        "CAPTURE empty-directory collision was changed")
            elif kind == "populated-directory":
                require((target / "sentinel").read_bytes() == b"preserve existing directory\n",
                        "CAPTURE directory collision was changed")
            elif kind == "live-symlink":
                require(target.is_symlink() and target.readlink() == symlink_target
                        and (symlink_target / "sentinel").read_bytes() == b"preserve live symlink target\n",
                        "CAPTURE live-symlink collision was changed or followed")
            else:
                require(target.is_symlink() and target.readlink() == symlink_target
                        and not symlink_target.exists(),
                        "CAPTURE dangling-symlink collision was changed or followed")
        finally:
            fixture.close()


def _test_capture_output_helper_refuses_open_surface(gate: ModuleType) -> None:
    helper = gate.current_v4_operations
    fixture = _capture_fixture(gate)
    try:
        view_label = "owner-static-candidate-v4-view-20261009-01"
        view_run_dir = helper._run_dir(fixture.root, view_label)
        try:
            helper.prepare_capture_output_directory(
                "candidate-v4-view", view_label, view_run_dir, fixture.root,
            )
        except helper.PolicyError as exc:
            require("CAPTURE-only" in str(exc),
                    f"non-CAPTURE helper refusal used the wrong guard: {exc}")
        else:
            raise ProbeFailure("capture output helper accepted a VIEW operation")

        capture_label = fixture.next_label()
        derived_run_dir = helper._run_dir(fixture.root, capture_label)
        wrong_run_dir = derived_run_dir.parent / f"{derived_run_dir.name}-wrong"
        try:
            helper.prepare_capture_output_directory(
                fixture.mode, capture_label, wrong_run_dir, fixture.root,
            )
        except helper.PolicyError as exc:
            require("not derived" in str(exc),
                    f"wrong gate run directory refusal used the wrong guard: {exc}")
        else:
            raise ProbeFailure("capture output helper accepted a caller-selected gate run directory")
        require(not (derived_run_dir / "candidate-run").exists()
                and not (wrong_run_dir / "candidate-run").exists(),
                "direct helper refusals created an output path")
    finally:
        fixture.close()


def _test_capture_budget_guard_and_later_child_failure(gate: ModuleType) -> None:
    helper = gate.current_v4_operations

    budget = _capture_fixture(gate)
    try:
        calls = {"count": 0}

        def budget_exhausted_after_prelaunch(
            _mode: str,
            _label: str,
            _repo: Path,
        ) -> dict[str, Any]:
            calls["count"] += 1
            if calls["count"] == 2:
                gate.ACTIVE["deadline"] = time.monotonic() + gate.POST_RESERVE_SECONDS - 1
            return dict(budget.base_state)

        code, _label, run_dir = _run_capture_gate(
            gate, budget, _capture_output_check_command(budget),
            require_state=budget_exhausted_after_prelaunch,
        )
        record = strict_json(run_dir / "record.json")
        require(code == 2 and record["profile"] == "owner-static-native-prelaunch-failure-v1"
                and record["child_launched"] is False,
                "known-insufficient CAPTURE budget did not refuse before launch")
        require(record["phase"] == "capture-output-preparation"
                and "budget exhausted" in record["error"],
                "CAPTURE budget refusal lacks a truthful phase/error")
        require(not (run_dir / "candidate-run").exists() and not budget.marker.exists(),
                "CAPTURE budget refusal created output or launched the child")
    finally:
        budget.close()

    launch_race = _capture_fixture(gate)
    try:
        code, _label, run_dir = _run_capture_gate(
            gate, launch_race, _capture_output_check_command(launch_race),
            monotonic_values=[100.0, 100.2, 100.5, 215.1],
        )
        record = strict_json(run_dir / "record.json")
        output_dir = run_dir / "candidate-run"
        require(code == 2 and record["profile"] == "owner-static-native-prelaunch-failure-v1"
                and record["child_launched"] is False,
                "post-preparation launch budget expiry was not sealed as a no-child failure")
        require(record["phase"] == "capture-child-launch"
                and "whole-run postprocessing reserve exhausted before child launch" in record["error"],
                "post-preparation launch skip lost its exact no-child reason")
        require(output_dir.is_dir() and list(output_dir.iterdir()) == []
                and not launch_race.marker.exists(),
                "post-preparation budget expiry removed the claimed directory or launched a child")
    finally:
        launch_race.close()

    launch_error = _capture_fixture(gate)
    try:
        code, _label, run_dir = _run_capture_gate(
            gate, launch_error, _capture_output_check_command(launch_error),
            popen_error=OSError("synthetic Popen refusal"),
        )
        record = strict_json(run_dir / "record.json")
        output_dir = run_dir / "candidate-run"
        require(code == 2 and record["profile"] == "owner-static-native-prelaunch-failure-v1"
                and record["child_launched"] is False,
                "Popen failure after output preparation was not sealed as a no-child failure")
        require(record["phase"] == "capture-child-launch"
                and "OSError: synthetic Popen refusal" in record["error"],
                "Popen no-child failure lost its exact launch reason")
        require(output_dir.is_dir() and list(output_dir.iterdir()) == []
                and not launch_error.marker.exists(),
                "Popen failure removed the claimed directory or launched a child")
    finally:
        launch_error.close()

    fsync_failure = _capture_fixture(gate)
    try:
        helper = gate.current_v4_operations
        real_prepare = helper.prepare_capture_output_directory

        def fail_directory_fsync(
            mode: str,
            label: str,
            gate_run_dir: Path,
            repo: Path,
        ) -> Path:
            with patch.object(helper.os, "fsync", side_effect=OSError("synthetic parent fsync failure")):
                return real_prepare(mode, label, gate_run_dir, repo)

        code, _label, run_dir = _run_capture_gate(
            gate, fsync_failure, _capture_output_check_command(fsync_failure),
            prepare_output=fail_directory_fsync,
        )
        record = strict_json(run_dir / "record.json")
        output_dir = run_dir / "candidate-run"
        require(code == 2 and record["profile"] == "owner-static-native-prelaunch-failure-v1"
                and record["child_launched"] is False,
                "directory fsync failure was not sealed as a no-child preparation refusal")
        require(record["phase"] == "capture-output-preparation"
                and "synthetic parent fsync failure" in record["error"],
                "directory fsync failure lost its preparation-phase cause")
        require(output_dir.is_dir() and list(output_dir.iterdir()) == []
                and not fsync_failure.marker.exists(),
                "directory fsync failure removed the claimed directory or launched a child")
    finally:
        fsync_failure.close()

    child_failure = _capture_fixture(gate)
    try:
        code, _label, run_dir = _run_capture_gate(
            gate, child_failure,
            _capture_output_check_command(child_failure, exit_code=23),
        )
        record = strict_json(run_dir / "record.json")
        output_dir = run_dir / "candidate-run"
        require(code == 23 and record["result"]["exit_code"] == 23
                and child_failure.marker.read_bytes() == b"prepared\n",
                "post-preparation child failure did not retain its executed result")
        require(output_dir.is_dir() and not output_dir.is_symlink()
                and list(output_dir.iterdir()) == [],
                "gate-owned output directory was removed or changed after child failure")
    finally:
        child_failure.close()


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


def _test_manifested_llvm_config_digest_refusal(gate: ModuleType) -> None:
    with tempfile.TemporaryDirectory(prefix="owner-static-llvm-config-") as temporary:
        tool = Path(temporary) / "llvm-config"
        payload = b"synthetic llvm-config executable bytes\n"
        tool.write_bytes(payload)
        tool.chmod(0o755)
        toolchain = {
            "llvm_config": str(tool),
            "llvm_config_sha256": digest(payload),
        }
        accepted = gate.verify_manifested_llvm_config({"toolchain": toolchain})
        require(accepted == tool.resolve(), "gate did not use the oracle-manifest LLVM_CONFIG path")

        wrong_digest = dict(toolchain, llvm_config_sha256="0" * 64)
        try:
            gate.verify_manifested_llvm_config({"toolchain": wrong_digest})
        except gate.GateError as exc:
            require("hash differs from its manifest" in str(exc),
                    f"wrong LLVM_CONFIG digest refused for an unrelated reason: {exc}")
        else:
            raise ProbeFailure("owner-static gate accepted an LLVM_CONFIG with the wrong manifest digest")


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
    _test_manifested_llvm_config_digest_refusal(gate)
    _test_fixed_command_templates(gate)
    _test_real_context_and_git_boundaries(gate)
    _test_command_recomposes_census_and_schema_bindings(gate)
    _test_gate_clean_child(gate)
    _test_preflight_refusal_and_prelaunch_zero_child(gate)
    _test_post_child_failures_keep_raw_receipts(gate)
    _test_output_collection_failure_and_no_clobber(gate)
    _test_capture_child_receives_prepared_output_directory(gate)
    _test_capture_leaf_collisions_refuse_without_child(gate)
    _test_capture_output_helper_refuses_open_surface(gate)
    _test_capture_budget_guard_and_later_child_failure(gate)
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
