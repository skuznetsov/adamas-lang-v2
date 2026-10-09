#!/usr/bin/env python3
"""Falsifiers for the bounded full-file Pin capture root contract."""

from __future__ import annotations

import contextlib
import hashlib
import importlib.util
import io
from pathlib import Path
import sys
from typing import Any, Callable


ROOT = Path(__file__).resolve().parents[2]
CAPTURE_PATH = ROOT / "tools/candidate/capture_source_span_fixture.py"


class CheckError(ValueError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckError(message)


def load_capture() -> Any:
    name = "_source_span_full_ast_capture_contract"
    spec = importlib.util.spec_from_file_location(name, CAPTURE_PATH)
    if spec is None or spec.loader is None:
        raise CheckError("cannot load the bounded source-span capture")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


def pin_result(source: bytes, declared_root: str, ast_root: str) -> dict[str, Any]:
    return {
        "schema": 1,
        "profile": "source-span-full-file-pin-ast-v1",
        "source_sha256": hashlib.sha256(source).hexdigest(),
        "source_bytes": len(source),
        "root_kind": declared_root,
        "node_count": 1,
        "pin": {
            "commit": "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef",
            "tree": "730a7bb495489de56f9d9681e2f6fbcf86d64794",
            "parse_mode": "Normal",
            "eof_checked": True,
        },
        "ast": {"id": 0, "kind": ast_root, "fields": {}, "children": []},
    }


def expect_capture_error(capture: Any, label: str, action: Callable[[], Any]) -> None:
    try:
        action()
    except capture.CaptureError:
        return
    raise CheckError(f"{label}: expected CaptureError")


def main() -> int:
    capture = load_capture()
    source = b"class ParentSlot\nend\n"
    label = "source-span-full-file-pin-20261007-04"

    default_args = capture.parse_args(["--label", label])
    require(default_args.root_kind == "Crystal::Expressions", "default root choice must preserve historical Expressions behavior")
    require(default_args.pin_child_timeout_seconds == 120, "default Pin child timeout must preserve the historical 120-second cap")
    require(capture.pin_child_timeout_seconds(default_args) == 120, "default Pin child timeout was not selected")
    require(
        capture.capture_limits(default_args) == {
            "timeout_seconds": 120,
            "combined_output_bytes": capture.MAX_OUTPUT_BYTES,
            "source_bytes": capture.MAX_SOURCE_BYTES,
        },
        "default capture record/prechild limits changed",
    )
    require(
        capture.validate_pin_output(pin_result(source, "Crystal::Expressions", "Crystal::Expressions"), source, default_args.root_kind) == 1,
        "default complete Expressions result should validate",
    )

    timeout_args = capture.parse_args(["--label", label, "--pin-child-timeout-seconds", "90"])
    require(timeout_args.pin_child_timeout_seconds == 90, "explicit 90-second Pin child timeout was not parsed")
    require(capture.pin_child_timeout_seconds(timeout_args) == 90, "explicit Pin child timeout was not selected")
    require(capture.capture_limits(timeout_args)["timeout_seconds"] == 90, "explicit timeout did not reach recorded capture limits")

    class_args = capture.parse_args(["--label", label, "--root-kind", "Crystal::ClassDef"])
    require(class_args.root_kind == "Crystal::ClassDef", "explicit ClassDef root choice was not parsed")
    require(
        capture.validate_pin_output(pin_result(source, "Crystal::ClassDef", "Crystal::ClassDef"), source, class_args.root_kind) == 1,
        "explicit complete ClassDef result should validate",
    )

    expect_capture_error(
        capture,
        "declared root differs from selected root",
        lambda: capture.validate_pin_output(pin_result(source, "Crystal::Expressions", "Crystal::ClassDef"), source, "Crystal::ClassDef"),
    )
    expect_capture_error(
        capture,
        "AST root differs from selected root",
        lambda: capture.validate_pin_output(pin_result(source, "Crystal::ClassDef", "Crystal::Expressions"), source, "Crystal::ClassDef"),
    )

    for preserved_root in ("Crystal::ModuleDef", "Crystal::VisibilityModifier"):
        preserved_args = capture.parse_args(["--label", label, "--root-kind", preserved_root])
        require(
            preserved_args.root_kind == preserved_root,
            f"existing {preserved_root} root choice was removed",
        )

    error_output = io.StringIO()
    try:
        with contextlib.redirect_stderr(error_output):
            capture.parse_args(["--label", label, "--root-kind", "Crystal::Call"])
    except SystemExit as exc:
        require(exc.code == 2, "argparse must reject an unadmitted root kind with usage failure")
    else:
        raise CheckError("unadmitted root choice was accepted by argparse")
    require(
        "choose from 'Crystal::Expressions', 'Crystal::ClassDef', 'Crystal::ModuleDef', 'Crystal::VisibilityModifier'"
        in error_output.getvalue(),
        "argparse did not expose the exact four-root allowlist",
    )

    timeout_error_output = io.StringIO()
    try:
        with contextlib.redirect_stderr(timeout_error_output):
            capture.parse_args(["--label", label, "--pin-child-timeout-seconds", "91"])
    except SystemExit as exc:
        require(exc.code == 2, "argparse must reject a timeout outside the explicit cap allowlist")
    else:
        raise CheckError("unadmitted Pin child timeout was accepted by argparse")
    require("choose from 90, 120" in timeout_error_output.getvalue(), "argparse did not expose the exact timeout allowlist")

    print("source-span full-AST capture root/timeout contract passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
