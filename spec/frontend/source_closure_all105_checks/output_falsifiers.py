"""No-clobber output-directory guard used by the thin all-105 CLI."""

from __future__ import annotations

import os
from pathlib import Path
import stat
import tempfile


class OutputPathError(ValueError):
    """The requested matrix destination is not a fresh safe directory."""


def claim_absent_output_directory(path: Path) -> Path:
    """Create exactly one absent directory without following path symlinks."""

    if not isinstance(path, Path) or not path.is_absolute() or Path(os.path.normpath(str(path))) != path:
        raise OutputPathError("output directory must be a canonical absolute path")
    if path == Path(path.anchor):
        raise OutputPathError("filesystem root cannot be used as matrix output")

    cursor = Path(path.anchor)
    for component in path.parts[1:-1]:
        cursor = cursor / component
        try:
            info = cursor.lstat()
        except OSError as exc:
            raise OutputPathError(f"output parent component is unavailable: {cursor}") from exc
        if stat.S_ISLNK(info.st_mode) or not stat.S_ISDIR(info.st_mode):
            raise OutputPathError(f"output parent component is not a real directory: {cursor}")

    try:
        os.mkdir(path, 0o700)
    except FileExistsError as exc:
        raise OutputPathError("matrix output directory already exists") from exc
    except OSError as exc:
        raise OutputPathError(f"cannot claim matrix output directory: {exc}") from exc
    return path


def check_occupied_output_is_preserved() -> int:
    """Reject an occupied destination while preserving its existing content."""

    with tempfile.TemporaryDirectory(prefix="adamas-all105-output-") as temporary:
        root = Path(temporary)
        occupied = root / "occupied"
        occupied.mkdir()
        sentinel = occupied / "sentinel"
        sentinel.write_bytes(b"keep")
        try:
            claim_absent_output_directory(occupied)
        except OutputPathError as exc:
            if "already exists" not in str(exc):
                raise AssertionError(f"occupied output failed at an unexpected guard: {exc}") from exc
        else:
            raise AssertionError("occupied matrix output path was accepted")
        if sentinel.read_bytes() != b"keep" or sorted(p.name for p in occupied.iterdir()) != ["sentinel"]:
            raise AssertionError("occupied output path was modified")

        fresh = root / "fresh"
        if claim_absent_output_directory(fresh) != fresh or not fresh.is_dir():
            raise AssertionError("fresh output path was not exclusively claimed")

        linked = root / "linked"
        linked.symlink_to(occupied, target_is_directory=True)
        try:
            claim_absent_output_directory(linked / "child")
        except OutputPathError as exc:
            if "real directory" not in str(exc):
                raise AssertionError(f"symlinked output parent failed at an unexpected guard: {exc}") from exc
        else:
            raise AssertionError("symlinked output parent was followed")

    return 3
