"""Strict bounded JSON and no-follow filesystem primitives."""
from __future__ import annotations
import hashlib
import json
import os
from pathlib import Path
import stat
from typing import Any
from _adamas_source_closure_manifest_types import (
    MAX_JSON_DEPTH, MAX_MANIFEST_BYTES, MAX_SOURCE_BYTES_TOTAL, ManifestError,
    _HEX_40, _HEX_64, _InputFingerprint,
)

def _sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()

def _canonical_json(value: Any) -> bytes:
    try:
        return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    except (TypeError, ValueError, UnicodeEncodeError) as exc:
        raise ManifestError(f"value is not canonical JSON: {exc}") from exc

def _scan_json_depth(raw: bytes) -> None:
    depth = 0
    in_string = False
    escaped = False
    for byte in raw:
        if in_string:
            if escaped:
                escaped = False
            elif byte == 0x5C:
                escaped = True
            elif byte == 0x22:
                in_string = False
            continue
        if byte == 0x22:
            in_string = True
        elif byte in (0x7B, 0x5B):
            depth += 1
            if depth > MAX_JSON_DEPTH:
                raise ManifestError(f"JSON nesting exceeds {MAX_JSON_DEPTH} levels")
        elif byte in (0x7D, 0x5D):
            depth -= 1
            if depth < 0:
                raise ManifestError("JSON container delimiters are unbalanced")
    if in_string or depth != 0:
        raise ManifestError("JSON string or container is incomplete")

def _reject_duplicate_keys(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise ManifestError(f"duplicate JSON object key: {key}")
        result[key] = value
    return result

def _reject_constant(value: str) -> None:
    raise ManifestError(f"non-standard JSON numeric constant is forbidden: {value}")

def _parse_json(raw: bytes, *, cap: int, label: str) -> Any:
    if not isinstance(raw, bytes):
        raise ManifestError(f"{label} must be supplied as immutable bytes")
    if len(raw) > cap:
        raise ManifestError(f"{label} exceeds {cap} byte cap")
    _scan_json_depth(raw)
    try:
        text = raw.decode("utf-8", "strict")
        return json.loads(
            text,
            object_pairs_hook=_reject_duplicate_keys,
            parse_constant=_reject_constant,
        )
    except ManifestError:
        raise
    except (UnicodeDecodeError, json.JSONDecodeError, ValueError, RecursionError) as exc:
        raise ManifestError(f"{label} is not strict UTF-8 JSON: {exc}") from exc

def _object(value: Any, keys: set[str], label: str) -> dict[str, Any]:
    if type(value) is not dict or set(value) != keys:
        raise ManifestError(f"{label} has missing, unknown, or non-object fields")
    return value

def _string(value: Any, label: str, *, nonempty: bool = True) -> str:
    if type(value) is not str or (nonempty and not value):
        raise ManifestError(f"{label} must be a {'non-empty ' if nonempty else ''}string")
    try:
        value.encode("utf-8", "strict")
    except UnicodeEncodeError as exc:
        raise ManifestError(f"{label} contains an invalid Unicode scalar") from exc
    return value

def _integer(value: Any, label: str, *, minimum: int = 0, maximum: int | None = None) -> int:
    if type(value) is not int or value < minimum or (maximum is not None and value > maximum):
        cap = f" and at most {maximum}" if maximum is not None else ""
        raise ManifestError(f"{label} must be an integer between {minimum}{cap}")
    return value

def _boolean(value: Any, label: str) -> bool:
    if type(value) is not bool:
        raise ManifestError(f"{label} must be a boolean")
    return value

def _digest(value: Any, label: str, *, length: int = 64) -> str:
    regex = _HEX_40 if length == 40 else _HEX_64
    if type(value) is not str or regex.fullmatch(value) is None:
        raise ManifestError(f"{label} must be a lowercase SHA-256/commit digest")
    return value

def _safe_relative_path(value: Any, label: str) -> str:
    text = _string(value, label)
    if (
        text.startswith("/")
        or "\\" in text
        or "\x00" in text
        or any(part in ("", ".", "..") for part in text.split("/"))
    ):
        raise ManifestError(f"{label} is not a normalized relative POSIX path")
    return text

def _open_absolute_directory(path: Path) -> int:
    if not path.is_absolute():
        raise ManifestError("filesystem root must be absolute")
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    directory = getattr(os, "O_DIRECTORY", 0)
    if not nofollow or not directory:
        raise ManifestError("platform lacks no-follow directory open support")
    try:
        fd = os.open("/", os.O_RDONLY | directory | nofollow)
        for component in path.parts[1:]:
            if component in ("", ".", ".."):
                raise ManifestError("filesystem root path is not canonical")
            child = os.open(component, os.O_RDONLY | directory | nofollow, dir_fd=fd)
            os.close(fd)
            fd = child
        return fd
    except ManifestError:
        try:
            os.close(fd)
        except (OSError, UnboundLocalError):
            pass
        raise
    except OSError as exc:
        try:
            os.close(fd)
        except (OSError, UnboundLocalError):
            pass
        raise ManifestError(f"cannot open nonsymlink directory {path}: {exc}") from exc

def _read_file_at(parent_fd: int, name: str, cap: int, label: str) -> bytes:
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    if not nofollow:
        raise ManifestError("platform lacks no-follow file open support")
    fd = -1
    try:
        nonblocking = getattr(os, "O_NONBLOCK", 0)
        if not nonblocking:
            raise ManifestError("platform lacks nonblocking file open support")
        fd = os.open(
            name,
            os.O_RDONLY | nofollow | nonblocking | getattr(os, "O_CLOEXEC", 0),
            dir_fd=parent_fd,
        )
        before = os.fstat(fd)
        if not stat.S_ISREG(before.st_mode):
            raise ManifestError(f"{label} is not a regular file")
        if before.st_size < 0 or before.st_size > cap:
            raise ManifestError(f"{label} exceeds {cap} byte cap")
        chunks: list[bytes] = []
        total = 0
        while True:
            chunk = os.read(fd, min(65536, cap + 1 - total))
            if not chunk:
                break
            total += len(chunk)
            if total > cap:
                raise ManifestError(f"{label} exceeds {cap} byte cap while being read")
            chunks.append(chunk)
        after = os.fstat(fd)
        identity_before = (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns, before.st_ctime_ns)
        identity_after = (after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns, after.st_ctime_ns)
        if identity_before != identity_after or total != before.st_size:
            raise ManifestError(f"{label} changed while being read")
        return b"".join(chunks)
    except ManifestError:
        raise
    except OSError as exc:
        raise ManifestError(f"cannot read {label} as a regular nonsymlink file: {exc}") from exc
    finally:
        if fd >= 0:
            os.close(fd)

def read_regular_beneath(root: Path, relative_path: str, max_bytes: int) -> bytes:
    """Read one regular nonsymlink file beneath root, enforcing caps before allocation."""
    if type(max_bytes) is not int or max_bytes < 0 or max_bytes > MAX_MANIFEST_BYTES:
        raise ManifestError(f"file byte cap must be an integer between 0 and {MAX_MANIFEST_BYTES}")
    relative = _safe_relative_path(relative_path, "relative path")
    if not isinstance(root, Path):
        root = Path(root)
    if not root.is_absolute():
        raise ManifestError("root path must be absolute")
    parts = relative.split("/")
    parent = _open_absolute_directory(root)
    try:
        for component in parts[:-1]:
            child = os.open(
                component,
                os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0),
                dir_fd=parent,
            )
            os.close(parent)
            parent = child
        return _read_file_at(parent, parts[-1], max_bytes, relative)
    except ManifestError:
        raise
    except OSError as exc:
        raise ManifestError(f"cannot traverse nonsymlink path {relative}: {exc}") from exc
    finally:
        os.close(parent)

def _read_absolute_regular(path: Path, cap: int, label: str) -> bytes:
    if not isinstance(path, Path):
        path = Path(path)
    if not path.is_absolute() or len(path.parts) < 2:
        raise ManifestError(f"{label} path must be absolute")
    parent = _open_absolute_directory(path.parent)
    try:
        return _read_file_at(parent, path.name, cap, label)
    finally:
        os.close(parent)

def _fingerprint(relative_path: str, data: bytes, cap: int) -> _InputFingerprint:
    return _InputFingerprint(relative_path, len(data), _sha256(data), cap)

def _verify_snapshot_inputs(root: Path, pin_prefix: str, fingerprints: list[_InputFingerprint]) -> None:
    total_sources = 0
    for item in fingerprints:
        data = read_regular_beneath(root, item.relative_path, item.maximum)
        if len(data) != item.byte_count or _sha256(data) != item.sha256:
            raise ManifestError(f"input drifted during validation: {item.relative_path}")
        if item.relative_path.startswith(pin_prefix + "/"):
            continue
        if item.relative_path.startswith("src/"):
            total_sources += len(data)
            if total_sources > MAX_SOURCE_BYTES_TOTAL:
                raise ManifestError("source closure exceeds total source byte cap during revalidation")
