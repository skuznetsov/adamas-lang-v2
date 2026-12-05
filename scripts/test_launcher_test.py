from __future__ import annotations

import json
import importlib.util
import io
import os
import platform
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from contextlib import redirect_stderr
from unittest import mock
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
LAUNCHER = ROOT / "scripts" / "test.py"
_configured_test_root = os.environ.get("ADAMAS_TEST_ROOT")
_test_root_candidate = (
    Path(_configured_test_root).expanduser()
    if _configured_test_root
    else ROOT / ".cache" / "test-launcher-tests"
)
_test_root_candidate.mkdir(parents=True, exist_ok=True)
EXTERNAL_TEST_ROOT = _test_root_candidate.resolve(strict=True)
if not EXTERNAL_TEST_ROOT.is_dir():
    raise RuntimeError(f"test scratch root is not a directory: {EXTERNAL_TEST_ROOT}")
_LAUNCHER_SPEC = importlib.util.spec_from_file_location("adamas_test_launcher", LAUNCHER)
assert _LAUNCHER_SPEC is not None and _LAUNCHER_SPEC.loader is not None
LAUNCHER_MODULE = importlib.util.module_from_spec(_LAUNCHER_SPEC)
_LAUNCHER_SPEC.loader.exec_module(LAUNCHER_MODULE)


class TestLauncherTest(unittest.TestCase):
    def setUp(self) -> None:
        self.test_root = Path(
            tempfile.mkdtemp(prefix="launcher-test-", dir=EXTERNAL_TEST_ROOT)
        ).resolve()

    def tearDown(self) -> None:
        if self.test_root.exists():
            import shutil

            shutil.rmtree(self.test_root)

    def fake_crystal(self, *, version: str = "Crystal 1.21.1") -> tuple[Path, Path]:
        binary = self.test_root / "fake-crystal"
        log = self.test_root / "invocations.jsonl"
        source = f"""#!{sys.executable}
import json
import os
import shutil
import sys
import time
import signal

arguments = sys.argv[1:]
entry = {{
    "argv": arguments,
    "executable": os.path.realpath(sys.argv[0]),
    "env": {{name: os.environ.get(name) for name in (
        "HOME", "TMPDIR", "TMP", "TEMP", "CRYSTAL_CACHE_DIR",
        "XDG_CACHE_HOME", "CRYSTAL_PATH", "LAUNCHER_TEST_SENTINEL",
        "ADAMAS_TEST_TOOLCHAIN_MANIFEST",
    )}},
}}
with open(os.environ["FAKE_CRYSTAL_LOG"], "a", encoding="utf-8") as stream:
    stream.write(json.dumps(entry) + "\\n")

if arguments == ["--version"]:
    print(os.environ.get("FAKE_CRYSTAL_VERSION", {version!r}))
    raise SystemExit(0)

if arguments and arguments[0] == "spec":
    if os.environ.get("FAKE_CRYSTAL_MODE") == "block":
        with open(os.environ["FAKE_CRYSTAL_PID"], "w", encoding="ascii") as stream:
            stream.write(str(os.getpid()))
        while True:
            time.sleep(1)
    if os.environ.get("FAKE_CRYSTAL_MODE") == "ignore-term":
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        with open(os.environ["FAKE_CRYSTAL_PID"], "w", encoding="ascii") as stream:
            stream.write(str(os.getpid()))
        while True:
            time.sleep(1)
    if os.environ.get("FAKE_CRYSTAL_MODE") == "leader-exits-descendant-ignores-term":
        with open(os.environ["FAKE_CRYSTAL_LEADER_PID"], "w", encoding="ascii") as stream:
            stream.write(str(os.getpid()))
        if os.fork() == 0:
            signal.signal(signal.SIGTERM, signal.SIG_IGN)
            with open(os.environ["FAKE_CRYSTAL_PID"], "w", encoding="ascii") as stream:
                stream.write(str(os.getpid()))
            while True:
                time.sleep(1)
        while not os.path.exists(os.environ["FAKE_CRYSTAL_PID"]):
            time.sleep(0.01)
        while True:
            time.sleep(1)
    if os.environ.get("FAKE_CRYSTAL_MODE") == "cleanup-swap":
        run_root = os.path.dirname(os.environ["HOME"])
        shutil.rmtree(run_root)
        os.symlink(os.environ["FAKE_CRYSTAL_TARGET"], run_root)
        raise SystemExit(0)
    raise SystemExit(int(os.environ.get("FAKE_CRYSTAL_EXIT", "0")))

if arguments and arguments[0] == "build":
    with open(arguments[arguments.index("-o") + 1], "w", encoding="utf-8") as stream:
        stream.write("built by fake Crystal")
    raise SystemExit(0)

raise SystemExit(91)
"""
        binary.write_text(source, encoding="utf-8")
        binary.chmod(0o700)
        return binary, log

    def command(
        self,
        binary: Path,
        temp_root: Path,
        *spec_args: str,
        version: str = "Crystal 1.21.1",
        toolchain_manifest: Path | None = None,
    ) -> tuple[list[str], dict[str, str]]:
        env = os.environ.copy()
        env.update(
            {
                "FAKE_CRYSTAL_LOG": str(self.test_root / "invocations.jsonl"),
                "FAKE_CRYSTAL_VERSION": version,
                "LAUNCHER_TEST_SENTINEL": "preserve-this-value",
            }
        )
        args = [
            sys.executable,
            "-I",
            "-B",
            "-S",
            str(LAUNCHER),
            "--crystal",
            str(binary),
            "--temp-root",
            str(temp_root),
        ]
        if toolchain_manifest is not None:
            args.extend(("--toolchain-manifest", str(toolchain_manifest)))
        if spec_args:
            args.extend(("--", *spec_args))
        return args, env

    def entries(self, log: Path) -> list[dict[str, object]]:
        return [json.loads(line) for line in log.read_text(encoding="utf-8").splitlines()]

    def launch(self, args: list[str], env: dict[str, str]) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            args,
            cwd=ROOT,
            env=env,
            check=False,
            capture_output=True,
            text=True,
            timeout=15,
        )

    def launch_full(self, args: list[str], env: dict[str, str]) -> tuple[int, str]:
        repo = self.test_root / "repo"
        control = repo / "scripts" / "run_hosted_native_frame_control.py"
        control.parent.mkdir(parents=True)
        (control.parent / "native_crash_report_test.py").write_text(
            'import os\nraise SystemExit(int(os.environ.get("FAKE_CRASH_REPORT_TEST_EXIT", "0")))\n',
            encoding="utf-8",
        )
        control.write_text(
            """import argparse
import os
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("--adamas", type=Path, required=True)
parser.add_argument("--toolchain-manifest", type=Path, required=True)
parser.add_argument("--temp-root", type=Path, required=True)
args = parser.parse_args()
assert args.adamas.read_text() == "built by fake Crystal"
assert args.adamas.is_relative_to(args.temp_root)
assert args.temp_root == Path(os.environ["TMPDIR"]).parent
assert args.toolchain_manifest == Path(os.environ["ADAMAS_TEST_TOOLCHAIN_MANIFEST"])
raise SystemExit(int(os.environ.get("FAKE_FRAME_CONTROL_EXIT", "0")))
""",
            encoding="utf-8",
        )
        stderr = io.StringIO()
        with (
            mock.patch.object(LAUNCHER_MODULE, "ROOT", repo),
            mock.patch.object(platform, "system", return_value="Darwin"),
            mock.patch.object(platform, "machine", return_value="arm64"),
            mock.patch.dict(os.environ, env),
            redirect_stderr(stderr),
        ):
            status = LAUNCHER_MODULE.main(args[args.index(str(LAUNCHER)) + 1 :])
        return status, stderr.getvalue()

    def kill_owned_process_group(self, pgid: int | None) -> None:
        if os.name != "posix" or pgid is None:
            return
        try:
            os.killpg(pgid, signal.SIGKILL)
        except ProcessLookupError:
            return

    def process_is_absent(self, pid: int) -> bool:
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return True
        return False

    def test_rejects_wrong_version_before_spec(self) -> None:
        binary, log = self.fake_crystal()
        temp_root = self.test_root / "runs"
        args, env = self.command(binary, temp_root, "spec/frontend/source_closure_candidate_tree_io_spec.cr", version="Crystal 1.22.0")

        result = self.launch(args, env)

        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn("expected Crystal 1.21.1", result.stderr)
        self.assertEqual([entry["argv"] for entry in self.entries(log)], [["--version"]])

    def test_rejects_near_match_version_before_spec(self) -> None:
        binary, log = self.fake_crystal()
        args, env = self.command(
            binary,
            self.test_root / "runs",
            "spec/frontend/source_closure_candidate_tree_io_spec.cr",
            version="Crystal 1.21.10",
        )

        result = self.launch(args, env)

        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertEqual([entry["argv"] for entry in self.entries(log)], [["--version"]])

    def test_full_run_builds_and_passes_the_frame_control(self) -> None:
        binary, log = self.fake_crystal()
        parent_env = os.environ.get("LAUNCHER_TEST_SENTINEL")
        temp_root = self.test_root / "runs"
        args, env = self.command(
            binary, temp_root, toolchain_manifest=LAUNCHER_MODULE.DEFAULT_TOOLCHAIN_MANIFEST
        )

        status, stderr = self.launch_full(args, env)

        self.assertEqual(status, 0, stderr)
        entries = self.entries(log)
        self.assertEqual(
            [entry["argv"][:2] for entry in entries],
            [["--version"], ["spec"], ["build", "bin/adamas-v2.cr"]],
        )
        self.assertEqual(len({entry["executable"] for entry in entries}), 1)
        self.assertEqual(os.environ.get("LAUNCHER_TEST_SENTINEL"), parent_env)
        self.assertIn("Command: ", stderr)
        self.assertIn(" spec\n", stderr)
        self.assertIn("Crystal binary SHA-256: ", stderr)
        self.assertIn("Hosted native frame C/C++ control: passed", stderr)
        env_seen = entries[1]["env"]
        self.assertEqual(env_seen["LAUNCHER_TEST_SENTINEL"], "preserve-this-value")
        self.assertEqual(list(temp_root.iterdir()), [])

    @unittest.skipUnless(os.name == "posix", "requires POSIX file ownership")
    def test_full_run_propagates_crash_report_test_failure_and_cleans_scratch(self) -> None:
        binary, log = self.fake_crystal()
        temp_root = self.test_root / "runs"
        args, env = self.command(
            binary, temp_root, toolchain_manifest=LAUNCHER_MODULE.DEFAULT_TOOLCHAIN_MANIFEST
        )
        env["FAKE_CRASH_REPORT_TEST_EXIT"] = "23"

        status, stderr = self.launch_full(args, env)

        self.assertEqual(status, 23, stderr)
        self.assertIn("native_crash_report_test.py", stderr)
        self.assertEqual([entry["argv"] for entry in self.entries(log)], [["--version"]])
        self.assertEqual(list(temp_root.iterdir()), [])

    def test_full_run_propagates_frame_control_failure_and_cleans_scratch(self) -> None:
        binary, _ = self.fake_crystal()
        temp_root = self.test_root / "runs"
        args, env = self.command(
            binary, temp_root, toolchain_manifest=LAUNCHER_MODULE.DEFAULT_TOOLCHAIN_MANIFEST
        )
        env["FAKE_FRAME_CONTROL_EXIT"] = "19"

        status, stderr = self.launch_full(args, env)

        self.assertEqual(status, 19, stderr)
        self.assertIn("Hosted native frame C/C++ control: failed (exit 19)", stderr)
        self.assertEqual(list(temp_root.iterdir()), [])

    def test_toolchain_manifest_cli_override_is_reported_and_forwarded(self) -> None:
        binary, log = self.fake_crystal()
        manifest = self.test_root / "external" / "toolchain-manifest.json"
        manifest.parent.mkdir()
        manifest.write_text('{"test":"cli override"}\n', encoding="utf-8")
        env_manifest = self.test_root / "environment-manifest.json"
        env_manifest.write_text('{"test":"environment override"}\n', encoding="utf-8")
        args, env = self.command(
            binary,
            self.test_root / "runs",
            "native/example_spec.cr",
            toolchain_manifest=manifest,
        )
        env["ADAMAS_TEST_TOOLCHAIN_MANIFEST"] = str(env_manifest)

        result = self.launch(args, env)

        canonical_manifest = manifest.resolve(strict=True)
        manifest_sha256 = LAUNCHER_MODULE.sha256_file(canonical_manifest)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"Toolchain manifest: {canonical_manifest}", result.stderr)
        self.assertIn(f"Toolchain manifest SHA-256: {manifest_sha256}", result.stderr)
        self.assertEqual(self.entries(log)[-1]["argv"], ["spec", "native/example_spec.cr"])
        self.assertEqual(
            self.entries(log)[-1]["env"]["ADAMAS_TEST_TOOLCHAIN_MANIFEST"],
            str(canonical_manifest),
        )

    def test_toolchain_manifest_environment_override_resolves_from_repository(self) -> None:
        binary, log = self.fake_crystal()
        args, env = self.command(binary, self.test_root / "runs", "native/example_spec.cr")
        env["ADAMAS_TEST_TOOLCHAIN_MANIFEST"] = "tools/native/toolchain-manifest.json"

        result = self.launch(args, env)

        canonical_manifest = (ROOT / "tools/native/toolchain-manifest.json").resolve(strict=True)
        manifest_sha256 = LAUNCHER_MODULE.sha256_file(canonical_manifest)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"Toolchain manifest: {canonical_manifest}", result.stderr)
        self.assertIn(f"Toolchain manifest SHA-256: {manifest_sha256}", result.stderr)
        self.assertEqual(
            self.entries(log)[-1]["env"]["ADAMAS_TEST_TOOLCHAIN_MANIFEST"],
            str(canonical_manifest),
        )

    def test_default_toolchain_manifest_stays_pinned(self) -> None:
        binary, log = self.fake_crystal()
        args, env = self.command(binary, self.test_root / "runs", "native/example_spec.cr")
        env.pop("ADAMAS_TEST_TOOLCHAIN_MANIFEST", None)

        result = self.launch(args, env)

        canonical_manifest = (ROOT / "tools/native/toolchain-manifest.json").resolve(strict=True)
        manifest_sha256 = LAUNCHER_MODULE.sha256_file(canonical_manifest)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"Toolchain manifest: {canonical_manifest}", result.stderr)
        self.assertIn(f"Toolchain manifest SHA-256: {manifest_sha256}", result.stderr)
        self.assertEqual(
            self.entries(log)[-1]["env"]["ADAMAS_TEST_TOOLCHAIN_MANIFEST"],
            str(canonical_manifest),
        )

    def test_rejects_non_file_toolchain_manifest_before_spec(self) -> None:
        binary, log = self.fake_crystal()
        directory = self.test_root / "manifest-directory"
        directory.mkdir()
        args, env = self.command(
            binary,
            self.test_root / "runs",
            toolchain_manifest=directory,
        )

        result = self.launch(args, env)

        self.assertEqual(result.returncode, 2)
        self.assertIn("toolchain manifest is not a readable file", result.stderr)
        self.assertFalse(any(entry["argv"][:1] == ["spec"] for entry in self.entries(log)))

    def test_rejects_unreadable_toolchain_manifest_before_spec(self) -> None:
        binary, log = self.fake_crystal()
        manifest = self.test_root / "unreadable-toolchain-manifest.json"
        manifest.write_text('{"test":"unreadable"}\n', encoding="utf-8")
        manifest.chmod(0)
        args, env = self.command(
            binary,
            self.test_root / "runs",
            toolchain_manifest=manifest,
        )

        result = self.launch(args, env)

        self.assertEqual(result.returncode, 2)
        self.assertIn("toolchain manifest is not a readable file", result.stderr)
        self.assertFalse(any(entry["argv"][:1] == ["spec"] for entry in self.entries(log)))

    def test_rejects_missing_toolchain_manifest_before_spec(self) -> None:
        binary, log = self.fake_crystal()
        missing = self.test_root / "missing-toolchain-manifest.json"
        args, env = self.command(
            binary,
            self.test_root / "runs",
            toolchain_manifest=missing,
        )

        result = self.launch(args, env)

        self.assertEqual(result.returncode, 2)
        self.assertIn("toolchain manifest does not exist", result.stderr)
        self.assertFalse(any(entry["argv"][:1] == ["spec"] for entry in self.entries(log)))

    def test_source_built_override_uses_physical_source_root(self) -> None:
        source = self.test_root / "crystal-source"
        build = source / ".build"
        (source / "lib").mkdir(parents=True)
        (source / "src").mkdir()
        build.mkdir()
        fake, log = self.fake_crystal()
        binary = build / "crystal"
        binary.write_bytes(fake.read_bytes())
        binary.chmod(0o700)
        alias_root = self.test_root / "source-alias"
        alias_root.symlink_to(source, target_is_directory=True)
        args, env = self.command(binary, self.test_root / "runs", "native/example_spec.cr")
        args[args.index(str(binary))] = str(alias_root / ".build" / "crystal")

        result = self.launch(args, env)

        self.assertEqual(result.returncode, 0, result.stderr)
        spec_env = self.entries(log)[-1]["env"]
        self.assertEqual(spec_env["CRYSTAL_PATH"], os.pathsep.join((str(source / "lib"), str(source / "src"))))
        self.assertNotIn(str(alias_root), spec_env["CRYSTAL_PATH"])

    def test_focused_spec_arguments_pass_through_exactly(self) -> None:
        binary, log = self.fake_crystal()
        args, env = self.command(
            binary,
            self.test_root / "runs",
            "--error-trace",
            "spec/frontend/source_closure_candidate_tree_io_spec.cr",
        )

        result = self.launch(args, env)

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            [entry["argv"] for entry in self.entries(log)],
            [["--version"], ["spec", "--error-trace", "spec/frontend/source_closure_candidate_tree_io_spec.cr"]],
        )
        self.assertIn("spec --error-trace spec/frontend/source_closure_candidate_tree_io_spec.cr", result.stderr)
        self.assertNotIn("native_crash_report_test.py", result.stderr)

    def test_spec_exit_code_is_preserved_and_scratch_is_removed(self) -> None:
        binary, log = self.fake_crystal()
        temp_root = self.test_root / "runs"
        temp_root.mkdir()
        sentinel = temp_root / "sibling-sentinel"
        sentinel.write_text("keep", encoding="utf-8")
        args, env = self.command(binary, temp_root, "spec/frontend/source_closure_candidate_tree_io_spec.cr")
        env["FAKE_CRYSTAL_EXIT"] = "37"

        result = self.launch(args, env)

        self.assertEqual(result.returncode, 37, result.stderr)
        self.assertTrue(sentinel.exists())
        spec_env = self.entries(log)[-1]["env"]
        run_root = Path(spec_env["HOME"]).parent
        self.assertFalse(run_root.exists())

    def test_partial_environment_setup_is_removed(self) -> None:
        temp_root = self.test_root / "partial-runs"
        temp_root.mkdir()

        with mock.patch.object(LAUNCHER_MODULE.os, "chmod", side_effect=OSError("injected chmod failure")):
            with self.assertRaisesRegex(LAUNCHER_MODULE.LauncherError, "injected chmod failure"):
                LAUNCHER_MODULE.make_owned_environment(temp_root)

        self.assertEqual(list(temp_root.iterdir()), [])

    def test_cleanup_failure_makes_green_suite_nonzero_and_keeps_sibling(self) -> None:
        binary, log = self.fake_crystal()
        temp_root = self.test_root / "runs"
        temp_root.mkdir()
        target = self.test_root / "protected-target"
        target.mkdir()
        sentinel = target / "keep"
        sentinel.write_text("keep", encoding="utf-8")
        args, env = self.command(binary, temp_root, "spec/frontend/source_closure_candidate_tree_io_spec.cr")
        env["FAKE_CRYSTAL_MODE"] = "cleanup-swap"
        env["FAKE_CRYSTAL_TARGET"] = str(target)

        result = self.launch(args, env)

        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn("cleanup failed", result.stderr)
        self.assertEqual(sentinel.read_text(encoding="utf-8"), "keep")
        run_root = temp_root / next(path.name for path in temp_root.iterdir())
        self.assertTrue(run_root.is_symlink())

    def test_symlink_temp_root_is_canonicalized_and_owned_run_is_cleaned(self) -> None:
        binary, log = self.fake_crystal()
        physical_root = self.test_root / "physical-runs"
        physical_root.mkdir()
        alias = self.test_root / "runs-alias"
        alias.symlink_to(physical_root, target_is_directory=True)
        sentinel = physical_root / "sibling-sentinel"
        sentinel.write_text("keep", encoding="utf-8")
        args, env = self.command(binary, alias, "spec/frontend/source_closure_candidate_tree_io_spec.cr")

        result = self.launch(args, env)

        self.assertEqual(result.returncode, 0, result.stderr)
        observed = self.entries(log)[-1]["env"]
        owned_paths = [
            observed[name]
            for name in ("HOME", "TMPDIR", "TMP", "TEMP", "CRYSTAL_CACHE_DIR", "XDG_CACHE_HOME")
        ]
        self.assertTrue(all(str(physical_root) in path for path in owned_paths), owned_paths)
        self.assertTrue(all(str(alias) not in path for path in owned_paths), owned_paths)
        self.assertTrue(sentinel.exists())
        self.assertEqual(list(physical_root.iterdir()), [sentinel])

    @unittest.skipUnless(os.name == "posix", "process-group signal forwarding is POSIX-specific")
    def test_term_reaps_child_and_cleans_only_owned_run(self) -> None:
        binary, log = self.fake_crystal()
        temp_root = self.test_root / "runs"
        temp_root.mkdir()
        sentinel = temp_root / "sibling-sentinel"
        sentinel.write_text("keep", encoding="utf-8")
        pid_file = self.test_root / "child.pid"
        args, env = self.command(binary, temp_root, "spec/frontend/blocking_spec.cr")
        env["FAKE_CRYSTAL_MODE"] = "block"
        env["FAKE_CRYSTAL_PID"] = str(pid_file)
        process = subprocess.Popen(
            args,
            cwd=ROOT,
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        child_pid: int | None = None
        child_absent_after_launcher: bool | None = None
        try:
            deadline = time.monotonic() + 8
            while time.monotonic() < deadline and not pid_file.exists():
                if process.poll() is not None:
                    break
                time.sleep(0.05)
            self.assertTrue(pid_file.exists(), "fake Crystal child did not start")
            child_pid = int(pid_file.read_text(encoding="ascii"))
            os.kill(process.pid, signal.SIGTERM)
            stdout, stderr = process.communicate(timeout=10)
            child_absent_after_launcher = self.process_is_absent(child_pid)
        finally:
            self.kill_owned_process_group(child_pid)
            if process.poll() is None:
                process.kill()
                process.communicate(timeout=5)

        self.assertEqual(process.returncode, 128 + signal.SIGTERM, stderr)
        self.assertIn("Command: ", stderr)
        self.assertTrue(sentinel.exists())
        spec_env = self.entries(log)[-1]["env"]
        self.assertFalse(Path(spec_env["HOME"]).parent.exists())
        self.assertIsNotNone(child_pid)
        self.assertTrue(child_absent_after_launcher, "child was only absent after fallback cleanup")

    @unittest.skipUnless(os.name == "posix", "process-group signal forwarding is POSIX-specific")
    def test_term_escalates_for_child_that_ignores_signal_without_deadlock(self) -> None:
        binary, _log = self.fake_crystal()
        temp_root = self.test_root / "runs"
        temp_root.mkdir()
        pid_file = self.test_root / "child.pid"
        args, env = self.command(binary, temp_root, "spec/frontend/blocking_spec.cr")
        env["FAKE_CRYSTAL_MODE"] = "ignore-term"
        env["FAKE_CRYSTAL_PID"] = str(pid_file)
        process = subprocess.Popen(
            args,
            cwd=ROOT,
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        child_pid: int | None = None
        child_absent_after_launcher: bool | None = None
        try:
            deadline = time.monotonic() + 8
            while time.monotonic() < deadline and not pid_file.exists():
                if process.poll() is not None:
                    break
                time.sleep(0.05)
            self.assertTrue(pid_file.exists(), "fake Crystal child did not start")
            child_pid = int(pid_file.read_text(encoding="ascii"))
            os.kill(process.pid, signal.SIGTERM)
            _stdout, stderr = process.communicate(timeout=8)
            child_absent_after_launcher = self.process_is_absent(child_pid)
        finally:
            self.kill_owned_process_group(child_pid)
            if process.poll() is None:
                process.kill()
                process.communicate(timeout=5)

        self.assertEqual(process.returncode, 128 + signal.SIGTERM, stderr)
        self.assertEqual(list(temp_root.iterdir()), [])
        self.assertTrue(child_absent_after_launcher, "child was only absent after fallback cleanup")

    @unittest.skipUnless(os.name == "posix", "process-group signal forwarding is POSIX-specific")
    def test_term_kills_descendant_after_cooperative_leader_exits(self) -> None:
        binary, _log = self.fake_crystal()
        temp_root = self.test_root / "runs"
        temp_root.mkdir()
        pid_file = self.test_root / "descendant.pid"
        leader_pid_file = self.test_root / "leader.pid"
        args, env = self.command(binary, temp_root, "spec/frontend/blocking_spec.cr")
        env["FAKE_CRYSTAL_MODE"] = "leader-exits-descendant-ignores-term"
        env["FAKE_CRYSTAL_PID"] = str(pid_file)
        env["FAKE_CRYSTAL_LEADER_PID"] = str(leader_pid_file)
        process = subprocess.Popen(
            args,
            cwd=ROOT,
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        descendant_pid: int | None = None
        descendant_absent_after_launcher: bool | None = None
        try:
            deadline = time.monotonic() + 8
            while time.monotonic() < deadline and not pid_file.exists():
                if process.poll() is not None:
                    break
                time.sleep(0.05)
            self.assertTrue(pid_file.exists(), "fake Crystal descendant did not start")
            descendant_pid = int(pid_file.read_text(encoding="ascii"))
            os.kill(process.pid, signal.SIGTERM)
            _stdout, stderr = process.communicate(timeout=8)
            deadline = time.monotonic() + 3
            while time.monotonic() < deadline:
                if self.process_is_absent(descendant_pid):
                    descendant_absent_after_launcher = True
                    break
                time.sleep(0.05)
            if descendant_absent_after_launcher is None:
                descendant_absent_after_launcher = self.process_is_absent(descendant_pid)
        finally:
            self.kill_owned_process_group(
                int(leader_pid_file.read_text(encoding="ascii")) if leader_pid_file.exists() else None
            )
            if process.poll() is None:
                process.kill()
                process.communicate(timeout=5)

        self.assertEqual(process.returncode, 128 + signal.SIGTERM, stderr)
        self.assertEqual(list(temp_root.iterdir()), [])
        self.assertIsNotNone(descendant_pid)
        self.assertTrue(
            descendant_absent_after_launcher,
            "descendant was only absent after fallback cleanup",
        )


if __name__ == "__main__":
    unittest.main()
