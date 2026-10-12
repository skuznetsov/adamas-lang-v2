#!/usr/bin/env python3
"""Strictly replay one caller-bound current-v4 candidate run directory."""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import stat
import sys
import types
from typing import Any


MODULES = {
    "manifest": ("tools/candidate/source_closure_manifest.py", 1024 * 1024),
    "schema": ("tools/candidate/source_closure_candidate_schema.py", 256 * 1024),
    "wire": ("tools/candidate/source_closure_candidate_tree/wire.py", 1024 * 1024),
}
SCHEMA_MAP = "tools/candidate/source_closure_candidate_schema_v4.json"
PIN_KEYS = ("version", "commit", "tree")


class ReplayError(ValueError):
    """Bounded current-v4 replay was refused."""


def _open_absolute_directory(path: Path, label: str) -> int:
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    directory = getattr(os, "O_DIRECTORY", 0)
    if not (nofollow and directory):
        raise ReplayError("platform lacks no-follow directory opens")
    if not path.is_absolute() or Path(os.path.normpath(str(path))) != path:
        raise ReplayError(f"{label} directory must be canonical and absolute")
    fd = -1
    try:
        fd = os.open("/", os.O_RDONLY | directory | nofollow | getattr(os, "O_CLOEXEC", 0))
        for component in path.parts[1:]:
            if component in ("", ".", ".."):
                raise ReplayError(f"{label} directory contains an unsafe component")
            next_fd = os.open(
                component,
                os.O_RDONLY | directory | nofollow | getattr(os, "O_CLOEXEC", 0),
                dir_fd=fd,
            )
            os.close(fd)
            fd = next_fd
        return fd
    except ReplayError:
        if fd >= 0:
            os.close(fd)
        raise
    except OSError as exc:
        if fd >= 0:
            os.close(fd)
        raise ReplayError(f"cannot open nonsymlink {label} directory: {exc}") from exc


def _read_regular(path: Path, cap: int, label: str) -> bytes:
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    nonblocking = getattr(os, "O_NONBLOCK", 0)
    if not (nofollow and nonblocking) or type(cap) is not int or cap <= 0 or not path.is_absolute():
        raise ReplayError(f"{label} read needs a bounded cap and absolute path")
    parent_fd = file_fd = -1
    try:
        parent_fd = _open_absolute_directory(path.parent, f"{label} parent")
        file_fd = os.open(
            path.name,
            os.O_RDONLY | nofollow | nonblocking | getattr(os, "O_CLOEXEC", 0),
            dir_fd=parent_fd,
        )
        before = os.fstat(file_fd)
        if not stat.S_ISREG(before.st_mode) or before.st_size < 0 or before.st_size > cap:
            raise ReplayError(f"{label} is not a bounded regular file")
        chunks: list[bytes] = []
        size = 0
        while True:
            chunk = os.read(file_fd, min(65536, cap + 1 - size))
            if not chunk:
                break
            size += len(chunk)
            if size > cap:
                raise ReplayError(f"{label} exceeded its byte cap while being read")
            chunks.append(chunk)
        after = os.fstat(file_fd)
        before_key = (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns, before.st_ctime_ns)
        after_key = (after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns, after.st_ctime_ns)
        if before_key != after_key or size != before.st_size:
            raise ReplayError(f"{label} changed while being read")
        return b"".join(chunks)
    except ReplayError:
        raise
    except OSError as exc:
        raise ReplayError(f"cannot read bounded regular {label}: {exc}") from exc
    finally:
        if file_fd >= 0:
            os.close(file_fd)
        if parent_fd >= 0:
            os.close(parent_fd)


def _load_module(root: Path, role: str) -> types.ModuleType:
    relative, cap = MODULES[role]
    path = root / relative
    raw = _read_regular(path, cap, f"{role} module")
    try:
        source = raw.decode("utf-8", "strict")
    except UnicodeDecodeError as exc:
        raise ReplayError(f"{relative} is not UTF-8") from exc
    name = f"_adamas_candidate_run_v4_{role}"
    module = types.ModuleType(name)
    module.__file__ = str(path)
    module.__package__ = ""
    sys.modules[name] = module
    try:
        exec(compile(source, str(path), "exec", dont_inherit=True), module.__dict__)
    except BaseException:
        sys.modules.pop(name, None)
        raise
    if _read_regular(path, cap, f"{role} module after load") != raw:
        raise ReplayError(f"{relative} changed while loading")
    return module


def load_modules(repo_root: Path) -> types.SimpleNamespace:
    """Load the three fixed repo modules without importing ambient packages."""
    root = repo_root.resolve(strict=True)
    if root != repo_root or not root.is_dir():
        raise ReplayError("repository root must be canonical and absolute")
    manifest = _load_module(root, "manifest")
    schema = _load_module(root, "schema")
    wire = _load_module(root, "wire")
    return types.SimpleNamespace(manifest=manifest, schema=schema, wire=wire)


def _parse_arguments(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo-root", type=Path, required=True)
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--manifest-sha256", required=True)
    parser.add_argument("--closure-sha256", required=True)
    parser.add_argument("--head", required=True)
    parser.add_argument("--pin-version", required=True)
    parser.add_argument("--pin-commit", required=True)
    parser.add_argument("--pin-tree", required=True)
    parser.add_argument("--schema-map", type=Path, required=True)
    parser.add_argument("--schema-sha256", required=True)
    parser.add_argument("--verified-view", type=Path, required=True)
    parser.add_argument("--view-sha256", required=True)
    parser.add_argument("--run-dir", type=Path, required=True)
    parser.add_argument("--index-sha256", required=True)
    return parser.parse_args(argv)


def _validate_fixed_paths(repo_root: Path, schema_path: Path) -> None:
    if not repo_root.is_absolute() or Path(os.path.normpath(str(repo_root))) != repo_root:
        raise ReplayError("repository root must be canonical and absolute")
    expected_schema = repo_root / SCHEMA_MAP
    if not schema_path.is_absolute() or Path(os.path.normpath(str(schema_path))) != schema_path:
        raise ReplayError("schema-map path must be canonical and absolute")
    if schema_path != expected_schema:
        raise ReplayError("schema-map path is not the fixed current-v4 map")


def _status_counts(rows: list[dict[str, Any]], field: str) -> dict[str, int]:
    counts: dict[str, int] = {}
    for row in rows:
        value = row.get(field)
        if value is not None:
            counts[value] = counts.get(value, 0) + 1
    return dict(sorted(counts.items()))


def replay_bound_inputs(
    *,
    modules: types.SimpleNamespace,
    repo_root: Path,
    manifest: Any,
    manifest_sha256: str,
    closure_sha256: str,
    head: str,
    pin: dict[str, str],
    schema: dict[str, Any],
    schema_sha256: str,
    verified_view_path: Path,
    view_sha256: str,
    run_dir: Path,
    index_sha256: str,
) -> dict[str, Any]:
    """Apply the production trust composition after strict inputs are loaded."""
    wire = modules.wire
    if type(pin) is not dict or set(pin) != set(PIN_KEYS):
        raise ReplayError("Pin tuple is not the fixed version/commit/tree object")
    if type(schema) is not dict:
        raise ReplayError("loaded current-v4 schema is not an object")
    view_raw = _read_regular(verified_view_path, wire.MAX_VIEW_BYTES, "verified source view")
    verified_view = wire.validate_verified_view(
        view_raw,
        expected_sha256=view_sha256,
        expected_manifest_sha256=manifest_sha256,
        expected_closure_sha256=closure_sha256,
        expected_head=head,
        expected_pin=pin,
        expected_schema_sha256=schema_sha256,
    )
    if verified_view["view"] != manifest.verified_view():
        raise ReplayError("verified view payload differs from the strictly verified manifest")
    index = wire.validate_run_directory(
        run_dir,
        expected_index_sha256=index_sha256,
        verified_view=verified_view,
        schema=schema,
        repo_root=repo_root,
        verified_schema_sha256=schema_sha256,
    )
    rows = index["members"]
    published = sum(row["capture_status"] == "Published" for row in rows)
    return {
        "schema": "adamas-v2-candidate-run-replay-summary/v1",
        "run_status": index["status"],
        "complete": index["status"] == "Complete",
        "member_count": len(rows),
        "published_count": published,
        "parse_status_counts": _status_counts(rows, "parse_status"),
        "projection_status_counts": _status_counts(rows, "projection_status"),
        "manifest_sha256": manifest_sha256,
        "closure_sha256": closure_sha256,
        "head": head,
        "schema_sha256": schema_sha256,
        "verified_view_sha256": view_sha256,
        "run_index_sha256": index_sha256,
    }


def run(args: argparse.Namespace) -> dict[str, Any]:
    _validate_fixed_paths(args.repo_root, args.schema_map)
    modules = load_modules(args.repo_root)
    verified_manifest = modules.manifest.load_verified_manifest(
        args.manifest,
        args.repo_root,
        expected_manifest_sha256=args.manifest_sha256,
        expected_closure_sha256=args.closure_sha256,
        expected_head=args.head,
        expected_pin=(args.pin_version, args.pin_commit, args.pin_tree),
    )
    schema, observed_schema_sha256 = modules.schema.load_verified_schema_binding(args.repo_root, args.schema_map)
    if observed_schema_sha256 != args.schema_sha256:
        raise ReplayError("current-v4 schema-map bytes differ from caller-bound digest")
    pin = {"version": args.pin_version, "commit": args.pin_commit, "tree": args.pin_tree}
    return replay_bound_inputs(
        modules=modules,
        repo_root=args.repo_root,
        manifest=verified_manifest,
        manifest_sha256=args.manifest_sha256,
        closure_sha256=args.closure_sha256,
        head=args.head,
        pin=pin,
        schema=schema,
        schema_sha256=observed_schema_sha256,
        verified_view_path=args.verified_view,
        view_sha256=args.view_sha256,
        run_dir=args.run_dir,
        index_sha256=args.index_sha256,
    )


def main(argv: list[str] | None = None) -> int:
    try:
        summary = run(_parse_arguments(argv))
    except (ReplayError, ValueError, OSError, UnicodeError, ImportError) as exc:
        print(f"candidate-v4 run replay refused: {exc}", file=sys.stderr)
        return 2
    print(json.dumps(summary, sort_keys=True, separators=(",", ":"), ensure_ascii=False))
    return 0 if summary["complete"] else 3


if __name__ == "__main__":
    raise SystemExit(main())
