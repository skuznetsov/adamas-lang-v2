"""Narrow selector and source checks for the raw CharLiteral AST leaf."""

from __future__ import annotations


RAW_CHAR_LITERAL_SCHEMA = "raw-char-literal-v1"


class RawCharLiteralProjectionError(ValueError):
    pass


def validate_profile_tuple(
    *,
    profile: str,
    raw_char_literal_schema: str | None,
    def_field_schema: str,
    ast_field_schema: str,
    projection_profile: str | None = None,
    other_selectors: dict[str, object] | None = None,
) -> bool:
    """Require the single reviewed full-AST tuple when Char projection is used."""
    if raw_char_literal_schema is None:
        return False
    if raw_char_literal_schema != RAW_CHAR_LITERAL_SCHEMA:
        raise RawCharLiteralProjectionError(
            f"unknown raw CharLiteral projection schema: {raw_char_literal_schema}"
        )
    if (
        profile != "source-span"
        or def_field_schema != "call-block-full-ast-v1"
        or ast_field_schema != "generic-types-v2"
        or projection_profile is not None
    ):
        raise RawCharLiteralProjectionError(
            "raw-char-literal-v1 requires source-span, call-block-full-ast-v1 Def, "
            "generic-types-v2 AST, and no comparison-only profile"
        )
    if other_selectors and any(value is not None for value in other_selectors.values()):
        selected = sorted(name for name, value in other_selectors.items() if value is not None)
        raise RawCharLiteralProjectionError(
            f"raw-char-literal-v1 does not compose with other selectors: {selected}"
        )
    return True


def codepoint_for_raw_source(source: bytes, span: tuple[int, int], value: str) -> int:
    """Bind one decoded scalar to exactly one unescaped quote-delimited source leaf."""
    if type(source) is not bytes:
        raise RawCharLiteralProjectionError("raw CharLiteral projection requires exact source bytes")
    if type(span) is not tuple or len(span) != 2:
        raise RawCharLiteralProjectionError("raw CharLiteral projection requires a two-bound source span")
    start, end = span
    if type(start) is not int or type(end) is not int:
        raise RawCharLiteralProjectionError("raw CharLiteral source span bounds must be exact integers")
    if (
        type(value) is not str
        or len(value) != 1
        or value in {"\0", "'", "\\", "\n", "\r"}
    ):
        raise RawCharLiteralProjectionError(
            "raw-char-literal-v1 source-span projection requires one unescaped non-NUL scalar without a quote or line break"
        )
    try:
        scalar_bytes = value.encode("utf-8", "strict")
    except UnicodeEncodeError as error:
        raise RawCharLiteralProjectionError(
            "raw CharLiteral projection refuses a value that is not a Unicode scalar"
        ) from error
    if not 0 <= start < end <= len(source) or source[start:end] != b"'" + scalar_bytes + b"'":
        raise RawCharLiteralProjectionError(
            "raw CharLiteral value does not match its exact quote-inclusive source span"
        )
    return ord(value)
