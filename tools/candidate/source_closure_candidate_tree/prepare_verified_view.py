#!/usr/bin/env python3
"""Prepare a caller-bound, verified closure view for the Crystal tree adapter."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import stat
import sys
import types
from typing import Any


MODULES = {
    "manifest": ("tools/candidate/source_closure_manifest.py", 1024 * 1024),
    "schema_v4": ("tools/candidate/source_closure_candidate_schema.py", 256 * 1024),
    "schema_v5": ("tools/candidate/source_closure_candidate_schema_v5.py", 256 * 1024),
    "schema_route": ("tools/candidate/source_closure_candidate_schema_route.py", 64 * 1024),
    "wire": ("tools/candidate/source_closure_candidate_tree/wire.py", 1024 * 1024),
}

CANDIDATE_SCHEMA_ID_V4 = "adamas-v2-candidate-syntax-graph/v4"
CANDIDATE_SCHEMA_ID_V5 = "adamas-v2-candidate-syntax-graph/v5"


class PreparationError(ValueError):
    """Bound manifest/schema preparation failed closed."""


def _open_absolute_directory(path: Path, label: str) -> int:
    """Open every absolute directory component without following symlinks."""
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    directory = getattr(os, "O_DIRECTORY", 0)
    if not (nofollow and directory):
        raise PreparationError("platform lacks no-follow directory opens")
    if not path.is_absolute() or Path(os.path.normpath(str(path))) != path:
        raise PreparationError(f"{label} directory path must be canonical and absolute")
    fd = -1
    try:
        fd = os.open("/", os.O_RDONLY | directory | nofollow | getattr(os, "O_CLOEXEC", 0))
        for component in path.parts[1:]:
            if component in ("", ".", ".."):
                raise PreparationError(f"{label} directory path has an unsafe component")
            next_fd = os.open(
                component,
                os.O_RDONLY | directory | nofollow | getattr(os, "O_CLOEXEC", 0),
                dir_fd=fd,
            )
            os.close(fd)
            fd = next_fd
        return fd
    except PreparationError:
        if fd >= 0:
            os.close(fd)
        raise
    except OSError as exc:
        if fd >= 0:
            os.close(fd)
        raise PreparationError(f"cannot open nonsymlink {label} directory: {exc}") from exc


def read_regular(path: Path, cap: int) -> bytes:
    if type(cap) is not int or cap <= 0 or not path.is_absolute():
        raise PreparationError("module read needs an absolute path and positive integer cap")
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    nonblocking = getattr(os, "O_NONBLOCK", 0)
    directory = getattr(os, "O_DIRECTORY", 0)
    if not nofollow or not nonblocking or not directory:
        raise PreparationError("platform lacks no-follow/nonblocking module reads")
    parent_fd = file_fd = -1
    try:
        parent_fd = _open_absolute_directory(path.parent, "module input parent")
        file_fd = os.open(path.name, os.O_RDONLY | nofollow | nonblocking | getattr(os, "O_CLOEXEC", 0), dir_fd=parent_fd)
        before = os.fstat(file_fd)
        if not stat.S_ISREG(before.st_mode) or before.st_size < 0 or before.st_size > cap:
            raise PreparationError("module input is not a bounded regular file")
        chunks: list[bytes] = []
        size = 0
        while True:
            chunk = os.read(file_fd, min(65536, cap + 1 - size))
            if not chunk:
                break
            size += len(chunk)
            if size > cap:
                raise PreparationError("module input exceeded its cap while reading")
            chunks.append(chunk)
        after = os.fstat(file_fd)
        before_key = (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns, before.st_ctime_ns)
        after_key = (after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns, after.st_ctime_ns)
        if before_key != after_key or size != before.st_size:
            raise PreparationError("module input changed while being read")
        return b"".join(chunks)
    except PreparationError:
        raise
    except OSError as exc:
        raise PreparationError(f"cannot read bounded regular input: {exc}") from exc
    finally:
        if file_fd >= 0:
            os.close(file_fd)
        if parent_fd >= 0:
            os.close(parent_fd)


def load_module(root: Path, role: str, module_name: str) -> types.ModuleType:
    relative, cap = MODULES[role]
    path = root / relative
    raw = read_regular(path, cap)
    source = raw.decode("utf-8", "strict")
    module = types.ModuleType(module_name)
    module.__file__ = str(path)
    module.__package__ = ""
    sys.modules[module_name] = module
    try:
        exec(compile(source, str(path), "exec", dont_inherit=True), module.__dict__)
    except BaseException:
        sys.modules.pop(module_name, None)
        raise
    if hashlib.sha256(raw).hexdigest() != hashlib.sha256(read_regular(path, cap)).hexdigest():
        raise PreparationError(f"{relative} changed while loading")
    return module


def write_exclusive(path: Path, raw: bytes, cap: int) -> None:
    if type(raw) is not bytes or type(cap) is not int or cap <= 0 or len(raw) > cap:
        raise PreparationError("verified view output exceeds its exact integer byte cap")
    if not path.is_absolute() or Path(os.path.normpath(str(path))) != path:
        raise PreparationError("verified view output path must be canonical and absolute")
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    if not nofollow:
        raise PreparationError("platform lacks no-follow output creation")
    parent_fd = output_fd = -1
    try:
        parent_fd = _open_absolute_directory(path.parent, "verified view output parent")
        output_fd = os.open(
            path.name,
            os.O_WRONLY | os.O_CREAT | os.O_EXCL | nofollow | getattr(os, "O_CLOEXEC", 0),
            0o600,
            dir_fd=parent_fd,
        )
        before = os.fstat(output_fd)
        if not stat.S_ISREG(before.st_mode):
            raise PreparationError("verified view output is not a regular file")
        offset = 0
        while offset < len(raw):
            offset += os.write(output_fd, raw[offset:])
        os.fsync(output_fd)
        after = os.fstat(output_fd)
        if (before.st_dev, before.st_ino) != (after.st_dev, after.st_ino) or after.st_size != len(raw):
            raise PreparationError("verified view output changed during publication")
        os.fsync(parent_fd)
    except PreparationError:
        raise
    except OSError as exc:
        raise PreparationError(f"cannot publish verified view without clobbering: {exc}") from exc
    finally:
        if output_fd >= 0:
            os.close(output_fd)
        if parent_fd >= 0:
            os.close(parent_fd)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo-root", required=True, type=Path)
    parser.add_argument("--manifest", required=True, type=Path)
    parser.add_argument("--manifest-sha256", required=True)
    parser.add_argument("--closure-sha256", required=True)
    parser.add_argument("--head", required=True)
    parser.add_argument("--pin-version", required=True)
    parser.add_argument("--pin-commit", required=True)
    parser.add_argument("--pin-tree", required=True)
    parser.add_argument("--schema-map", type=Path)
    parser.add_argument(
        "--candidate-schema-id",
        choices=(CANDIDATE_SCHEMA_ID_V4, CANDIDATE_SCHEMA_ID_V5),
        default=CANDIDATE_SCHEMA_ID_V4,
    )
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()

    root = args.repo_root.resolve(strict=True)
    if root != args.repo_root or not root.is_dir():
        raise PreparationError("repository root must be canonical and absolute")
    manifest = load_module(root, "manifest", "_candidate_tree_manifest")
    route_module = load_module(root, "schema_route", "_candidate_tree_schema_route")
    route = route_module.select_candidate_schema(args.candidate_schema_id)
    schema_role = "schema_v4" if args.candidate_schema_id == CANDIDATE_SCHEMA_ID_V4 else "schema_v5"
    schema_module = load_module(root, schema_role, "_candidate_tree_schema")
    wire = load_module(root, "wire", "_candidate_tree_wire")
    verified = manifest.load_verified_manifest(
        args.manifest,
        root,
        expected_manifest_sha256=args.manifest_sha256,
        expected_closure_sha256=args.closure_sha256,
        expected_head=args.head,
        expected_pin=(args.pin_version, args.pin_commit, args.pin_tree),
    )
    schema_path = args.schema_map if args.schema_map is not None else root / route.map_path
    schema, schema_sha256 = route_module.load_verified_schema_binding(
        root,
        candidate_schema_id=args.candidate_schema_id,
        schema_path=schema_path,
        schema_module=schema_module,
    )
    view = verified.verified_view()
    pin = {"version": args.pin_version, "commit": args.pin_commit, "tree": args.pin_tree}
    wrapper: dict[str, Any] = {
        "schema": route.view_schema,
        "manifest_sha256": args.manifest_sha256,
        "closure_sha256": args.closure_sha256,
        "head": args.head,
        "pin": pin,
        "schema_sha256": schema_sha256,
        "source_unit_key_policy": schema["source_unit_key_policy"],
        "view": view,
    }
    if args.candidate_schema_id == CANDIDATE_SCHEMA_ID_V5:
        wrapper["candidate_schema_id"] = args.candidate_schema_id
        wrapper["candidate_schema_version"] = route.version
    raw = wire.canonical_json(wrapper)
    if len(raw) > wire.MAX_VIEW_BYTES:
        raise PreparationError("verified view exceeds its hard byte cap")
    wire.validate_verified_view(
        raw,
        expected_sha256=hashlib.sha256(raw).hexdigest(),
        expected_manifest_sha256=args.manifest_sha256,
        expected_closure_sha256=args.closure_sha256,
        expected_head=args.head,
        expected_pin=pin,
        expected_schema_sha256=schema_sha256,
        candidate_schema_id=args.candidate_schema_id,
    )
    write_exclusive(args.output, raw, wire.MAX_VIEW_BYTES)
    print(json.dumps({
        "status": "VerifiedViewPublished",
        "view_sha256": hashlib.sha256(raw).hexdigest(),
        "schema_sha256": schema_sha256,
        "members": len(view["members"]),
        "edges": len(view["edges"]),
    }, sort_keys=True, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (PreparationError, OSError, UnicodeError, ValueError) as exc:
        print(f"candidate tree preparation refused: {exc}", file=sys.stderr)
        raise SystemExit(2)
