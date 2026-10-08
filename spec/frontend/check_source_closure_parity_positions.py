#!/usr/bin/env python3
"""Offline falsifier harness for the Pin-to-byte position translator."""

from __future__ import annotations

import argparse
import importlib.util
import json
from pathlib import Path
import sys
from typing import Callable


def load_module(path_value: str):
    path = Path(path_value)
    if not path.is_absolute() or path.is_symlink() or not path.is_file():
        raise RuntimeError("helper path must be an existing absolute regular non-symlink file")
    spec = importlib.util.spec_from_file_location("source_closure_parity_positions_under_test", path)
    if spec is None or spec.loader is None:
        raise RuntimeError("could not load the explicitly bound position helper")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def run(module) -> dict[str, object]:
    checks: list[str] = []

    def check(name: str, condition: bool) -> None:
        if not condition:
            raise AssertionError(name)
        checks.append(name)

    def rejects(name: str, code: str, action: Callable[[], object]) -> None:
        try:
            action()
        except module.PositionTranslationError as exc:
            check(name, exc.code == code)
        else:
            raise AssertionError(name)

    # A four-byte scalar distinguishes Pin's scalar columns from byte offsets.
    unicode_bytes = "🧪x".encode("utf-8")
    unicode_id = module.SourceIdentity.for_bytes("unicode.cr", unicode_bytes)
    unicode_map = module.SourcePositionMap(unicode_id, unicode_bytes)
    start_after_emoji = unicode_map.map_start_boundary(module.PinSourcePosition("unicode.cr", 1, 2))
    check("multibyte start maps by scalar column", start_after_emoji.byte_offset == 4)
    check("raw Pin start coordinates retained", (start_after_emoji.raw_filename, start_after_emoji.raw_line, start_after_emoji.raw_column) == ("unicode.cr", 1, 2))
    check("start operation is explicit", start_after_emoji.boundary_kind == "start_boundary")
    check("multibyte first inclusive end maps after scalar", unicode_map.map_inclusive_end(module.PinSourcePosition("unicode.cr", 1, 1)).byte_offset == 4)
    check("multibyte final inclusive end maps to EOF", unicode_map.map_inclusive_end(module.PinSourcePosition("unicode.cr", 1, 2)).byte_offset == 5)
    check("multibyte EOF start boundary", unicode_map.map_start_boundary(module.PinSourcePosition("unicode.cr", 1, 3)).byte_offset == 5)

    crlf_bytes = b"a\r\nb"
    crlf_map = module.SourcePositionMap(module.SourceIdentity.for_bytes("crlf.cr", crlf_bytes), crlf_bytes)
    check("CR remains a scalar before LF", crlf_map.map_inclusive_end(module.PinSourcePosition("crlf.cr", 1, 2)).byte_offset == 2)
    check("LF starts the next line after its byte", crlf_map.map_start_boundary(module.PinSourcePosition("crlf.cr", 2, 1)).byte_offset == 3)
    check("next-line inclusive end is byte exact", crlf_map.map_inclusive_end(module.PinSourcePosition("crlf.cr", 2, 1)).byte_offset == 4)
    check("CRLF line count follows LF", crlf_map.line_count == 2)

    ascii_bytes = b"abc"
    ascii_map = module.SourcePositionMap(module.SourceIdentity.for_bytes("ascii.cr", ascii_bytes), ascii_bytes)
    check("ASCII one-past-last start is EOF", ascii_map.map_start_boundary(module.PinSourcePosition("ascii.cr", 1, 4)).byte_offset == 3)
    check("ASCII inclusive last scalar ends at EOF", ascii_map.map_inclusive_end(module.PinSourcePosition("ascii.cr", 1, 3)).byte_offset == 3)

    empty_map = module.SourcePositionMap(module.SourceIdentity.for_bytes("empty.cr", b""), b"")
    check("empty source has one start boundary", empty_map.map_start_boundary(module.PinSourcePosition("empty.cr", 1, 1)).byte_offset == 0)
    rejects("empty source has no inclusive end", "column_out_of_range", lambda: empty_map.map_inclusive_end(module.PinSourcePosition("empty.cr", 1, 1)))
    trailing_lf = b"a\n"
    trailing_map = module.SourcePositionMap(module.SourceIdentity.for_bytes("trailing.cr", trailing_lf), trailing_lf)
    check("trailing LF exposes empty final-line start at EOF", trailing_map.map_start_boundary(module.PinSourcePosition("trailing.cr", 2, 1)).byte_offset == 2)
    rejects("empty final line has no inclusive end", "column_out_of_range", lambda: trailing_map.map_inclusive_end(module.PinSourcePosition("trailing.cr", 2, 1)))

    lf_bytes = b"a\nb"
    lf_map = module.SourcePositionMap(module.SourceIdentity.for_bytes("lf.cr", lf_bytes), lf_bytes)
    check("line one column two is the boundary immediately before LF", lf_map.map_start_boundary(module.PinSourcePosition("lf.cr", 1, 2)).byte_offset == 1)
    rejects("LF is not admitted as an inclusive scalar endpoint", "column_out_of_range", lambda: lf_map.map_inclusive_end(module.PinSourcePosition("lf.cr", 1, 2)))
    check("line two begins after the LF byte", lf_map.map_start_boundary(module.PinSourcePosition("lf.cr", 2, 1)).byte_offset == 2)

    rejects("zero line refused", "invalid_coordinate", lambda: ascii_map.map_start_boundary(module.PinSourcePosition("ascii.cr", 0, 1)))
    rejects("negative line refused", "invalid_coordinate", lambda: ascii_map.map_start_boundary(module.PinSourcePosition("ascii.cr", -1, 1)))
    rejects("boolean line refused", "invalid_coordinate", lambda: ascii_map.map_start_boundary(module.PinSourcePosition("ascii.cr", True, 1)))
    rejects("line beyond source refused", "line_out_of_range", lambda: ascii_map.map_start_boundary(module.PinSourcePosition("ascii.cr", 2, 1)))
    rejects("zero column refused", "invalid_coordinate", lambda: ascii_map.map_start_boundary(module.PinSourcePosition("ascii.cr", 1, 0)))
    rejects("negative column refused", "invalid_coordinate", lambda: ascii_map.map_start_boundary(module.PinSourcePosition("ascii.cr", 1, -1)))
    rejects("boolean column refused", "invalid_coordinate", lambda: ascii_map.map_start_boundary(module.PinSourcePosition("ascii.cr", 1, True)))
    rejects("start column beyond EOF refused", "column_out_of_range", lambda: ascii_map.map_start_boundary(module.PinSourcePosition("ascii.cr", 1, 5)))
    rejects("inclusive-end column beyond scalars refused", "column_out_of_range", lambda: ascii_map.map_inclusive_end(module.PinSourcePosition("ascii.cr", 1, 4)))

    malformed = b"\xc0\xaf"
    malformed_id = module.SourceIdentity.for_bytes("malformed.cr", malformed)
    rejects("malformed UTF-8 refused", "invalid_utf8", lambda: module.SourcePositionMap(malformed_id, malformed))
    bound = module.SourceIdentity.for_bytes("bound.cr", b"abc")
    rejects("changed source length refused", "source_identity_mismatch", lambda: module.SourcePositionMap(bound, b"ab"))
    rejects("changed source bytes refused", "source_identity_mismatch", lambda: module.SourcePositionMap(bound, b"abd"))
    bound_map = module.SourcePositionMap(bound, b"abc")
    rejects("foreign Pin filename refused", "source_identity_mismatch", lambda: bound_map.map_start_boundary(module.PinSourcePosition("other.cr", 1, 1)))
    rejects("missing Pin filename refused", "source_identity_mismatch", lambda: bound_map.map_start_boundary(module.PinSourcePosition(None, 1, 1)))
    rejects("mutable source input refused", "invalid_source_bytes", lambda: module.SourcePositionMap(bound, bytearray(b"abc")))
    rejects("malformed source digest refused", "invalid_source_identity", lambda: module.SourceIdentity("bound.cr", 3, "not-a-digest"))
    rejects("lone-surrogate logical path refused", "invalid_source_identity", lambda: module.SourceIdentity("bad\ud800.cr", 0, "0" * 64))

    return {"schema": 1, "status": "pass", "assertions": len(checks), "checks": checks}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--module", required=True)
    args = parser.parse_args()
    try:
        result = run(load_module(args.module))
    except BaseException as exc:
        print(json.dumps({"schema": 1, "status": "fail", "error_type": type(exc).__name__, "error": str(exc)}, sort_keys=True))
        return 1
    print(json.dumps(result, sort_keys=True, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
