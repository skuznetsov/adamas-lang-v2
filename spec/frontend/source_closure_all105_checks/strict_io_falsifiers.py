"""Exercise strict scalar, JSON, path, file-type and byte-cap guards."""

from __future__ import annotations

import os
from pathlib import Path
import tempfile
from typing import Callable

from tools.candidate.source_closure_ast_comparison import batch_rows, pin_capture
from tools.candidate.source_closure_candidate_tree import wire as candidate_wire


class StrictIoFalsifierError(AssertionError):
    """A strict offline input guard accepted an invalid primitive or path."""


def _must_reject(action: Callable[[], object], label: str) -> None:
    try:
        action()
    except (batch_rows.BatchError, pin_capture.PinCaptureError, ValueError, OSError):
        return
    raise StrictIoFalsifierError(f"production input guard accepted {label}")


def check_strict_offline_input_guards() -> int:
    """Require real parser and no-follow reader helpers to reject bad inputs."""

    _must_reject(
        lambda: batch_rows.SourceKey("src/example.cr", True, "0" * 64),
        "bool as an integer source-byte count",
    )
    _must_reject(
        lambda: pin_capture._int(True, "falsifier integer"),
        "bool as a Pin capture integer",
    )
    duplicate_json = b'{"key":1,"key":2}'
    _must_reject(
        lambda: pin_capture._parse_json(duplicate_json, cap=1024, label="duplicate-key falsifier"),
        "a duplicate JSON key in the Pin capture parser",
    )
    _must_reject(
        lambda: candidate_wire.parse_json(duplicate_json, cap=1024, label="duplicate-key falsifier"),
        "a duplicate JSON key in the candidate wire parser",
    )
    _must_reject(
        lambda: candidate_wire.parse_json(b"{} ", cap=2, label="candidate cap falsifier"),
        "candidate JSON over its caller-provided byte cap",
    )

    with tempfile.TemporaryDirectory(prefix="adamas-strict-input-") as temporary:
        root = Path(temporary)
        regular = root / "regular.json"
        regular.write_bytes(b"1234")
        _must_reject(
            lambda: pin_capture._read_beneath(root, "regular.json", 3, "reader cap falsifier"),
            "a regular file larger than the per-read cap",
        )
        _must_reject(
            lambda: pin_capture._read_beneath(root, "../regular.json", 16, "traversal falsifier"),
            "a parent-traversal relative path",
        )

        external = root / "outside"
        external.mkdir()
        (external / "value").write_bytes(b"safe")
        symlink = root / "linked"
        symlink.symlink_to(external, target_is_directory=True)
        _must_reject(
            lambda: pin_capture._read_beneath(root, "linked/value", 16, "symlink falsifier"),
            "a symlinked directory component",
        )

        fifo = root / "pipe"
        if not hasattr(os, "mkfifo"):
            raise StrictIoFalsifierError("platform cannot create the special-file discriminator")
        os.mkfifo(fifo)
        _must_reject(
            lambda: pin_capture._read_beneath(root, "pipe", 16, "special-file falsifier"),
            "a FIFO where a regular artifact is required",
        )

    return 9
