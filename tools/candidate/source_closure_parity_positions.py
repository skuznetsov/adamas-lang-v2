"""Translate explicitly classified Pin positions into bound UTF-8 boundaries.

Pin's ordinary lexer path counts Unicode ``Char`` values while candidate
``SourceSpan`` uses half-open byte offsets. This module maps a caller-selected
start boundary or inclusive scalar end; it does not establish how an AST
getter obtained its coordinates. Callers must prove that a location uses the
ordinary physical-source coordinate path. In particular, escaped newlines,
newline-skipping paths, macro/pragma locations, and other synthetic contexts
are outside this translator's claim.

Lines are separated at LF. CR in CRLF remains a scalar on the preceding line.
The LF scalar itself is not represented as a line-column scalar: for ``b"a\\nb"`,
line 1 column 2 is the byte boundary immediately before LF when requested as
a start boundary, while that same column is refused as an inclusive end. It
must not be interpreted as an LF scalar endpoint.
"""

from __future__ import annotations

from dataclasses import dataclass, field
import hashlib
import re
from typing import Any, Literal


BoundaryKind = Literal["start_boundary", "inclusive_end"]
_SHA256 = re.compile(r"[0-9a-f]{64}\Z")


class PositionTranslationError(ValueError):
    """A fail-closed refusal to map a Pin position to candidate source bytes."""

    def __init__(self, code: str, detail: str) -> None:
        self.code = code
        self.detail = detail
        super().__init__(f"{code}: {detail}")


@dataclass(frozen=True, slots=True)
class SourceIdentity:
    """Caller-bound logical filename and exact source byte identity."""

    logical_path: str
    byte_length: int
    sha256: str

    def __post_init__(self) -> None:
        if not isinstance(self.logical_path, str) or not self.logical_path or "\x00" in self.logical_path:
            raise PositionTranslationError("invalid_source_identity", "logical path must be a non-empty string")
        try:
            self.logical_path.encode("utf-8", errors="strict")
        except UnicodeEncodeError as exc:
            raise PositionTranslationError("invalid_source_identity", "logical path must be valid UTF-8 text") from exc
        if type(self.byte_length) is not int or self.byte_length < 0:
            raise PositionTranslationError("invalid_source_identity", "byte length must be a non-negative integer")
        if not isinstance(self.sha256, str) or _SHA256.fullmatch(self.sha256) is None:
            raise PositionTranslationError("invalid_source_identity", "SHA-256 must be lowercase hexadecimal")

    @classmethod
    def for_bytes(cls, logical_path: str, source_bytes: bytes) -> SourceIdentity:
        if type(source_bytes) is not bytes:
            raise PositionTranslationError("invalid_source_bytes", "source input must be immutable bytes")
        return cls(logical_path, len(source_bytes), hashlib.sha256(source_bytes).hexdigest())


@dataclass(frozen=True, slots=True)
class PinSourcePosition:
    """Raw Pin fields are retained verbatim; validation occurs during mapping."""

    filename: Any
    line: Any
    column: Any


@dataclass(frozen=True, slots=True)
class TranslatedBytePosition:
    """A translated byte boundary retaining its exact Pin source fields."""

    source: SourceIdentity
    raw_filename: Any
    raw_line: Any
    raw_column: Any
    byte_offset: int
    boundary_kind: BoundaryKind


@dataclass(frozen=True, slots=True, init=False)
class SourcePositionMap:
    """Validated LF-delimited scalar-column map for one bound source.

    This is a physical-text mapping primitive, not an AST-location validator.
    It cannot detect whether Pin produced a coordinate through a special lexer
    path that changes/reset columns; that semantic qualification belongs to
    the caller.
    """

    source: SourceIdentity
    _line_boundaries: tuple[tuple[int, ...], ...] = field(repr=False)

    def __init__(self, source: SourceIdentity, source_bytes: bytes) -> None:
        if not isinstance(source, SourceIdentity):
            raise PositionTranslationError("invalid_source_identity", "expected a SourceIdentity")
        if type(source_bytes) is not bytes:
            raise PositionTranslationError("invalid_source_bytes", "source input must be immutable bytes")
        if len(source_bytes) != source.byte_length:
            raise PositionTranslationError("source_identity_mismatch", "source byte length differs from its binding")
        if hashlib.sha256(source_bytes).hexdigest() != source.sha256:
            raise PositionTranslationError("source_identity_mismatch", "source bytes differ from their SHA-256 binding")
        try:
            text = source_bytes.decode("utf-8", errors="strict")
        except UnicodeDecodeError as exc:
            raise PositionTranslationError("invalid_utf8", "bound source bytes are not valid UTF-8") from exc

        lines: list[tuple[int, ...]] = []
        boundaries = [0]
        byte_offset = 0
        for scalar in text:
            byte_offset += len(scalar.encode("utf-8"))
            if scalar == "\n":
                # This physical-line model splits at LF; CR remains a scalar
                # on the preceding line. It does not model special lexer paths.
                lines.append(tuple(boundaries))
                boundaries = [byte_offset]
            else:
                boundaries.append(byte_offset)
        lines.append(tuple(boundaries))

        object.__setattr__(self, "source", source)
        object.__setattr__(self, "_line_boundaries", tuple(lines))

    @property
    def line_count(self) -> int:
        return len(self._line_boundaries)

    def map_start_boundary(self, position: PinSourcePosition) -> TranslatedBytePosition:
        """Map a 1-based scalar boundary to its UTF-8 byte offset.

        Column ``scalar_count + 1`` is the boundary after the final scalar.
        On an LF-terminated line this is immediately before LF; it is not a
        mapping of LF as a scalar. On the final line it is EOF. An empty line
        has its one boundary at its start.
        """

        line_index, column = self._validate_position(position)
        boundaries = self._line_boundaries[line_index]
        if column > len(boundaries):
            raise PositionTranslationError("column_out_of_range", "start column exceeds this line's scalar boundaries")
        return TranslatedBytePosition(
            self.source, position.filename, position.line, position.column,
            boundaries[column - 1], "start_boundary",
        )

    def map_inclusive_end(self, position: PinSourcePosition) -> TranslatedBytePosition:
        """Map an ordinary scalar's 1-based column to the boundary after it.

        LF is not present in the line's scalar columns. Thus an LF endpoint
        cannot be represented by this operation and is refused when its
        column is one past the preceding line's final scalar.
        """

        line_index, column = self._validate_position(position)
        boundaries = self._line_boundaries[line_index]
        scalar_count = len(boundaries) - 1
        if column > scalar_count:
            reason = "empty line has no inclusive end scalar" if scalar_count == 0 else "end column exceeds this line's scalars"
            raise PositionTranslationError("column_out_of_range", reason)
        return TranslatedBytePosition(
            self.source, position.filename, position.line, position.column,
            boundaries[column], "inclusive_end",
        )

    def _validate_position(self, position: PinSourcePosition) -> tuple[int, int]:
        if not isinstance(position, PinSourcePosition):
            raise PositionTranslationError("invalid_position", "expected a PinSourcePosition")
        if type(position.line) is not int or type(position.column) is not int:
            raise PositionTranslationError("invalid_coordinate", "line and column must be integers, not booleans or other values")
        if position.line <= 0 or position.column <= 0:
            raise PositionTranslationError("invalid_coordinate", "Pin line and column are 1-based positive integers")
        if not isinstance(position.filename, str) or position.filename != self.source.logical_path:
            raise PositionTranslationError("source_identity_mismatch", "Pin filename does not exactly match the bound logical path")
        if position.line > len(self._line_boundaries):
            raise PositionTranslationError("line_out_of_range", "Pin line exceeds the bound source")
        return position.line - 1, position.column


__all__ = [
    "PinSourcePosition",
    "PositionTranslationError",
    "SourceIdentity",
    "SourcePositionMap",
    "TranslatedBytePosition",
]
