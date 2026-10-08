"""Source-bound coordinate helpers for candidate-to-Pin AST projection.

The current admitted geometry is deliberately narrow: ASCII bytes, LF line
breaks, no tabs, and no backslash-LF continuation. Other source geometry must
be admitted by a separate measured rule before a Pin coordinate is produced.
"""

from __future__ import annotations

from bisect import bisect_right
from dataclasses import dataclass


class SourceGeometryError(ValueError):
    """Source bytes do not satisfy the currently admitted coordinate rule."""

    def __init__(self, code: str, path: str, reason: str) -> None:
        super().__init__(reason)
        self.code = code
        self.path = path
        self.reason = reason


@dataclass(frozen=True)
class SourceLocation:
    """One-based physical source line and column at a byte boundary."""

    line: int
    column: int


class SourceIndex:
    """Map candidate byte boundaries under the bounded ASCII/LF rule."""

    def __init__(self, source_bytes: bytes) -> None:
        if type(source_bytes) is not bytes:
            raise SourceGeometryError(
                "InvalidSourceBytes", "$source", "source bytes must be immutable bytes"
            )
        try:
            source_bytes.decode("utf-8", "strict")
        except UnicodeDecodeError as exc:
            raise SourceGeometryError(
                "UnknownSourceGeometry", "$source", "source is not strict UTF-8"
            ) from exc
        if any(byte >= 0x80 for byte in source_bytes):
            raise SourceGeometryError(
                "UnknownSourceGeometry", "$source", "non-ASCII source coordinates are not admitted"
            )
        if b"\r" in source_bytes:
            raise SourceGeometryError(
                "UnknownSourceGeometry", "$source", "CR or CRLF line endings are not admitted"
            )
        if b"\t" in source_bytes:
            raise SourceGeometryError(
                "UnknownSourceGeometry", "$source", "tab-expanded source coordinates are not admitted"
            )
        if b"\\\n" in source_bytes:
            raise SourceGeometryError(
                "UnknownSourceGeometry", "$source", "backslash-LF continuation is not admitted"
            )

        self.source_bytes = source_bytes
        self._line_starts = [0]
        self._line_starts.extend(
            index + 1 for index, byte in enumerate(source_bytes) if byte == 0x0A
        )

    def at_boundary(self, byte_offset: int) -> SourceLocation:
        """Return a Pin-style one-based line/column at a source byte boundary."""
        if type(byte_offset) is not int or not 0 <= byte_offset <= len(self.source_bytes):
            raise SourceGeometryError(
                "InvalidSourcePosition",
                "$source.byte_offset",
                "byte offset is outside the authenticated source",
            )
        line_index = bisect_right(self._line_starts, byte_offset) - 1
        return SourceLocation(
            line=line_index + 1,
            column=byte_offset - self._line_starts[line_index] + 1,
        )

