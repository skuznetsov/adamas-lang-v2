#!/opt/homebrew/Caskroom/miniconda/base/bin/python3.12
"""Check that candidate tooling allocates temporary files under TMPDIR."""
from __future__ import annotations

import importlib.util
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from contextlib import contextmanager
from types import ModuleType, SimpleNamespace


REPO = Path(__file__).resolve().parents[2]
TMP_ROOT = Path(tempfile.gettempdir()).resolve(strict=True)


def load_module(name: str, path: Path) -> ModuleType:
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"could not load {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


def check_source_span_allocation() -> None:
    fixture = REPO / "spec/frontend/fixtures/parser_source_span_full_file/named_call_arguments_direct.json"
    comparator_path = REPO / "tools/candidate/compare_parser_slice.py"
    runner_path = REPO / "tools/candidate/compare_native_slice.py"
    allocations: list[Path] = []
    captured: dict[str, str] = {}
    real_temporary_directory = tempfile.TemporaryDirectory
    real_spec_from_file_location = importlib.util.spec_from_file_location
    real_popen = subprocess.Popen
    runner_called = False

    @contextmanager
    def tracked_temporary_directory(*args, **kwargs):
        requested_dir = kwargs.get("dir")
        if requested_dir is not None:
            raise AssertionError(f"caller overrode TMPDIR with {requested_dir!r}")
        with real_temporary_directory(*args, **kwargs) as allocated:
            allocations.append(Path(allocated).resolve(strict=True))
            yield allocated

    def bounded_probe(command, *, cwd, env, timeout, label):
        nonlocal runner_called
        runner_called = True
        captured.update({key: env[key] for key in ("TMPDIR", "CRYSTAL_CACHE_DIR")})
        return SimpleNamespace(returncode=17, stdout="stopped before compiler", stderr="")

    def reject_popen(*args, **kwargs):
        raise AssertionError("the temp-root check must stop before starting a compiler")

    class RunnerLoader:
        def __init__(self, wrapped):
            self.wrapped = wrapped

        def create_module(self, spec):
            return None

        def exec_module(self, module):
            self.wrapped.exec_module(module)
            module.run_bounded = bounded_probe

    def guarded_spec(name, location, *args, **kwargs):
        spec = real_spec_from_file_location(name, location, *args, **kwargs)
        if Path(location).resolve() == runner_path:
            if name != "source_span_bounded_runner" or spec is None or spec.loader is None:
                raise RuntimeError("source-span bounded runner load identity changed")
            spec.loader = RunnerLoader(spec.loader)
        return spec

    tempfile.TemporaryDirectory = tracked_temporary_directory
    importlib.util.spec_from_file_location = guarded_spec
    subprocess.Popen = reject_popen
    try:
        comparator = load_module("candidate_temp_root_comparator", comparator_path)
        try:
            comparator.compare_source_span_fixture(
                fixture_path=fixture,
                candidate_path=REPO / "not-run.cr",
                crystal=REPO / "not-run-crystal",
                repository=REPO,
                env={},
                def_field_schema="call-block-full-ast-v1",
                ast_field_schema="generic-types-v2",
            )
        except RuntimeError as error:
            if "source-span candidate serializer failed (17)" not in str(error):
                raise
        else:
            raise AssertionError("the bounded-runner stop point was not reached")
    finally:
        tempfile.TemporaryDirectory = real_temporary_directory
        importlib.util.spec_from_file_location = real_spec_from_file_location
        subprocess.Popen = real_popen

    if not runner_called or not allocations:
        raise AssertionError("the probe did not reach the source-span allocation and stop point")
    if any(not path.is_relative_to(TMP_ROOT) for path in allocations):
        raise AssertionError(f"source-span allocation escaped TMPDIR: {allocations!r}")
    if any(not Path(value).is_relative_to(TMP_ROOT) for value in captured.values()):
        raise AssertionError(f"source-span child temp/cache escaped TMPDIR: {captured!r}")

    named_args = load_module(
        "candidate_temp_root_named_arguments",
        REPO / "spec/frontend/check_source_span_full_file_pin_named_arguments.py",
    )
    result_parent = named_args.result_path_from_args([]).parent.resolve(strict=True)
    if result_parent != TMP_ROOT:
        raise AssertionError("named-arguments result default did not use TMPDIR")


def check_profile_namespace() -> None:
    profile = load_module(
        "candidate_temp_root_profile_capacity",
        REPO / "spec/frontend/check_current_static_profile_v2_capacity.py",
    )
    first = profile.choose_fresh_namespace()
    prefix = "current-v4-capacity-profile-v2-real-integration-20261009-"
    if first.parent.resolve(strict=True) != TMP_ROOT or not first.name.startswith(prefix):
        raise AssertionError("profile-v2 namespace did not use TMPDIR and the fixed dated prefix")
    match = re.fullmatch(re.escape(prefix) + r"(\d{2})", first.name)
    if match is None or first.exists() or first.is_symlink():
        raise AssertionError("profile-v2 returned a malformed or occupied namespace")
    first_index = int(match.group(1))
    if first_index >= 99:
        raise AssertionError("no following profile-v2 namespace is available for the no-clobber check")

    occupied: Path | None = None
    symlink: Path | None = None
    try:
        first.mkdir(mode=0o700)
        occupied = first
        for index in range(first_index + 1, 100):
            candidate = TMP_ROOT / f"{prefix}{index:02d}"
            if not candidate.exists() and not candidate.is_symlink():
                candidate.symlink_to(first, target_is_directory=True)
                symlink = candidate
                break
        if symlink is None:
            raise AssertionError("no free profile-v2 namespace for the symlink guard check")
        selected = profile.choose_fresh_namespace()
        selected_match = re.fullmatch(re.escape(prefix) + r"(\d{2})", selected.name)
        if (
            selected.parent.resolve(strict=True) != TMP_ROOT
            or selected_match is None
            or int(selected_match.group(1)) <= int(symlink.name[-2:])
            or selected.exists()
            or selected.is_symlink()
        ):
            raise AssertionError("profile-v2 did not skip occupied and symlinked namespace candidates")
    finally:
        if symlink is not None and symlink.is_symlink():
            symlink.unlink()
        if occupied is not None and occupied.is_dir() and not occupied.is_symlink():
            occupied.rmdir()


def main() -> int:
    if sys.version_info[:2] != (3, 12):
        raise RuntimeError(f"expected pinned Python 3.12, got {sys.version.split()[0]}")
    check_source_span_allocation()
    check_profile_namespace()
    print("candidate temp-root controls passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
