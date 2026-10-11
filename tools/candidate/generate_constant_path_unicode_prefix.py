#!/usr/bin/env python3
"""Generate a Python Lu/Lt lookup module from pinned Crystal Unicode sources."""
from __future__ import annotations

import argparse
import hashlib
import re
from pathlib import Path

EXPECTED_UNICODE_VERSION = "17.0.0"
PINNED_CRYSTAL_COMMIT = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
PINNED_CRYSTAL_TREE = "730a7bb495489de56f9d9681e2f6fbcf86d64794"
EXPECTED_UNICODE_CR_SHA256 = "9fec8d7f4133318a99292f5ee9adf215d611a12532858754801111def2404606"
EXPECTED_UNICODE_DATA_CR_SHA256 = "240abca769cc02e085542ef77c50d4de83409fc161737dac34a6f4a799b4bd13"


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def read_source(path: Path) -> tuple[bytes, str]:
    raw = path.read_bytes()
    try:
        return raw, raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise SystemExit(f"source is not UTF-8: {path}: {exc}") from exc


def parse_unicode_version(unicode_source: str) -> str:
    match = re.search(r'^\s*VERSION\s*=\s*"([0-9]+\.[0-9]+\.[0-9]+)"\s*$', unicode_source, re.MULTILINE)
    if not match:
        raise SystemExit("could not find exact Unicode::VERSION assignment")
    version = match.group(1)
    if version != EXPECTED_UNICODE_VERSION:
        raise SystemExit(f"expected Unicode {EXPECTED_UNICODE_VERSION}, got {version}")
    for method, category in (("uppercase?", "Lu"), ("titlecase?", "Lt")):
        pattern = rf"def self\.{re.escape(method)}\(char : Char\) : Bool\s+in_category\?\(char\.ord, category_{category}\)"
        if not re.search(pattern, unicode_source):
            raise SystemExit(f"pinned unicode.cr does not bind {method} to category_{category}")
    if not re.search(
        r"private def self\.in_category\?\(needle, haystack\).*?"
        r"\(needle - value\[0\]\)\.divisible_by\?\(value\[2\]\)",
        unicode_source,
        re.DOTALL,
    ):
        raise SystemExit("pinned unicode.cr category lookup stride semantics changed")
    return version


def parse_category(data_source: str, category: str) -> tuple[tuple[int, int, int], ...]:
    header = re.search(
        rf"^\s*private class_getter category_{category}\s*:\s*"
        r"Array\(\{Int32,\s*Int32,\s*Int32\}\)\s*do\s*$",
        data_source,
        re.MULTILINE,
    )
    if not header:
        raise SystemExit(f"could not find category_{category} getter")
    block_end = data_source.find("\n  end", header.end())
    if block_end < 0:
        raise SystemExit(f"could not find end of category_{category} getter")
    body = data_source[header.end():block_end]
    count_match = re.search(r"Array\(\{Int32,\s*Int32,\s*Int32\}\)\.new\((\d+)\)", body)
    if not count_match:
        raise SystemExit(f"category_{category} has no recognized array count")
    expected_count = int(count_match.group(1))

    row_pattern = re.compile(r"^\s*put\(data,\s*(\d+),\s*(\d+)(?:,\s*(\d+))?\)\s*$")
    rows: list[tuple[int, int, int]] = []
    for line_no, line in enumerate(body.splitlines(), start=1):
        stripped = line.strip()
        if not stripped or stripped.startswith("#") or stripped == "data":
            continue
        if "Array({Int32, Int32, Int32}).new(" in stripped:
            continue
        match = row_pattern.match(line)
        if not match:
            raise SystemExit(f"unrecognized category_{category} source line {line_no}: {line!r}")
        first, last, stride = match.groups()
        row = (int(first), int(last), int(stride or 1))
        if not (0 <= row[0] <= row[1] <= 0x10FFFF and row[2] > 0):
            raise SystemExit(f"invalid category_{category} range: {row}")
        rows.append(row)
    if len(rows) != expected_count:
        raise SystemExit(f"category_{category}: declared {expected_count} entries, parsed {len(rows)}")
    if any(left[1] >= right[0] for left, right in zip(rows, rows[1:])):
        raise SystemExit(f"category_{category} ranges are not strictly ordered/non-overlapping")
    return tuple(rows)


def format_rows(rows: tuple[tuple[int, int, int], ...]) -> str:
    return "(\n" + "".join(f"    ({first}, {last}, {stride}),\n" for first, last, stride in rows) + ")"


def render_module(
    *, pin_commit: str, unicode_version: str, unicode_sha: str, data_sha: str,
    lu_rows: tuple[tuple[int, int, int], ...], lt_rows: tuple[tuple[int, int, int], ...],
) -> str:
    return f'''"""Unicode constant-prefix check derived from pinned Crystal category tables.

Derived and modified as Python from the pinned Crystal Unicode category tables.

Regenerate with tools/candidate/generate_constant_path_unicode_prefix.py; see docs/CONSTANT_PATH_UNICODE_PREFIX.md.
"""
# Copyright 2012-2026 Manas Technology Solutions.
# SPDX-License-Identifier: Apache-2.0 WITH Swift-exception. See tools/candidate/licenses/crystal/NOTICE.md, Apache-2.0.txt, and Swift-exception.txt.
from bisect import bisect_right

PINNED_CRYSTAL_COMMIT = {pin_commit!r}
PINNED_CRYSTAL_TREE = {PINNED_CRYSTAL_TREE!r}
UNICODE_VERSION = {unicode_version!r}
UNICODE_CR_SHA256 = {unicode_sha!r}
UNICODE_DATA_CR_SHA256 = {data_sha!r}

# Crystal's tuples encode inclusive endpoints and a membership stride.
_LU_RANGES = {format_rows(lu_rows)}
_LT_RANGES = {format_rows(lt_rows)}
_LU_STARTS = tuple(row[0] for row in _LU_RANGES)
_LT_STARTS = tuple(row[0] for row in _LT_RANGES)


def _contains(codepoint: int, ranges: tuple[tuple[int, int, int], ...], starts: tuple[int, ...]) -> bool:
    index = bisect_right(starts, codepoint) - 1
    if index < 0:
        return False
    first, last, stride = ranges[index]
    return codepoint <= last and (codepoint - first) % stride == 0


def valid_constant_prefix(codepoint: int) -> bool:
    """Return whether *codepoint* is Unicode General_Category Lu or Lt.

    This mirrors Crystal 1.21.1's Unicode.uppercase?/titlecase? category
    predicates, not host-Python `str.isupper()` or host unicodedata.
    """
    if isinstance(codepoint, bool) or not isinstance(codepoint, int):
        return False
    if not 0 <= codepoint <= 0x10FFFF:
        return False
    return _contains(codepoint, _LU_RANGES, _LU_STARTS) or _contains(codepoint, _LT_RANGES, _LT_STARTS)
'''


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--unicode-cr", type=Path, required=True)
    parser.add_argument("--data-cr", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--pin-commit", default=PINNED_CRYSTAL_COMMIT)
    args = parser.parse_args()
    if args.pin_commit != PINNED_CRYSTAL_COMMIT:
        raise SystemExit(f"pin commit mismatch: expected {PINNED_CRYSTAL_COMMIT}")
    unicode_bytes, unicode_source = read_source(args.unicode_cr)
    data_bytes, data_source = read_source(args.data_cr)
    unicode_sha = sha256(unicode_bytes)
    data_sha = sha256(data_bytes)
    if unicode_sha != EXPECTED_UNICODE_CR_SHA256:
        raise SystemExit(f"pinned unicode.cr hash mismatch: {unicode_sha}")
    if data_sha != EXPECTED_UNICODE_DATA_CR_SHA256:
        raise SystemExit(f"pinned data.cr hash mismatch: {data_sha}")
    version = parse_unicode_version(unicode_source)
    lu_rows = parse_category(data_source, "Lu")
    lt_rows = parse_category(data_source, "Lt")
    module = render_module(
        pin_commit=args.pin_commit,
        unicode_version=version,
        unicode_sha=unicode_sha,
        data_sha=data_sha,
        lu_rows=lu_rows,
        lt_rows=lt_rows,
    )
    args.output.write_text(module, encoding="utf-8", newline="\n")
    print(f"generated {args.output}")
    print(f"Unicode {version}; Lu rows {len(lu_rows)}; Lt rows {len(lt_rows)}")
    print(f"unicode.cr sha256 {unicode_sha}")
    print(f"data.cr sha256 {data_sha}")


if __name__ == "__main__":
    main()
